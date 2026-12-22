import Foundation

/// How long a plugin call may wait on host work before the runner gives up on it. These are
/// watchdogs against hung host work, not network timeouts: the app's own timeouts (request,
/// resource, Cloudflare challenge) should always fire first.
public struct HostCallTimeouts: Sendable, Equatable {
    /// A network request, including any challenge the host solves on the plugin's behalf.
    public var net: TimeInterval
    /// Loading a page or running a script in the host's web view.
    public var webview: TimeInterval
    /// Verification follower/solver watchdog; reported as web-view work.
    public var verification: TimeInterval
    /// Protected-source acquisition watchdog, independent of configurable network and web-view limits.
    public var protectedSource: TimeInterval { 125 }

    public init(net: TimeInterval = 120, webview: TimeInterval = 60, verification: TimeInterval = 330) {
        self.net = net
        self.webview = webview
        self.verification = verification
    }
}

/// Which kind of host work a plugin call was waiting on.
public enum HostCallKind: Sendable, Equatable {
    /// A network request, including any challenge the host solves on the plugin's behalf.
    case net
    /// Loading a page or running a script in the host's web view.
    case webview
    /// A protected-source acquisition or cache operation.
    case protectedSource
}

/// What decides a job's outcome ahead of the plugin's own result. The first one recorded wins:
/// a policy refusal, a cancellation or a host-call watchdog timeout recorded later never replaces
/// it.
enum CallTerminalOutcome: Equatable {
    case policy(HostNetworkPolicyOutcome)
    case cancelled
    case hostCallTimedOut(HostCallKind)
    case exportTimedOut(String)

    /// The error the job reports.
    var error: any Error {
        switch self {
        case .policy(let outcome): return ItoError.networkPolicy(outcome)
        case .cancelled: return CancellationError()
        case .hostCallTimedOut(let kind): return ItoError.hostCallTimedOut(kind)
        case .exportTimedOut(let name): return ItoError.exportTimedOut(function: name)
        }
    }
}

/// Cancellation of one runner job. The caller's task cancels it; host work the job is waiting on
/// registers what to do when that happens. It also carries the job's immutable host context and
/// its terminal outcome: of a policy refusal, a cancellation and a host-call timeout, whichever
/// is recorded first decides the outer result.
final class CallToken: @unchecked Sendable {
    let context: NetworkOperationContext
    private var terminal: CallTerminalOutcome?

    init(context: NetworkOperationContext) { self.context = context }

    /// The first policy refusal, cancellation or host-call timeout recorded for the job.
    var terminalOutcome: CallTerminalOutcome? {
        lock.withLock { terminal }
    }

    /// The policy refusal that decides the job's outcome, if one was recorded first.
    var policyOutcome: HostNetworkPolicyOutcome? {
        guard case .policy(let outcome)? = terminalOutcome else { return nil }
        return outcome
    }

    func recordPolicyOutcome(_ outcome: HostNetworkPolicyOutcome) {
        claim(.policy(outcome))
    }

    /// Records host-reported cancellation without discarding the host's completed usage report.
    func recordCancellationOutcome() {
        claim(.cancelled)
    }

    /// Records that host work outlived its watchdog deadline. Call only when the timeout itself
    /// settled the host call, never when the work's own result won the race.
    func recordHostCallTimeout(_ kind: HostCallKind) {
        claim(.hostCallTimedOut(kind))
    }

    private func claim(_ outcome: CallTerminalOutcome) {
        prepareClaim(outcome).forEach { $0() }
    }

    /// Reserves the terminal outcome while the host cell holds its settlement lock. The returned
    /// observers must run after that lock is released: revocation can synchronously call host code.
    fileprivate func prepareClaim(_ outcome: CallTerminalOutcome) -> [@Sendable () -> Void] {
        lock.withLock {
            guard terminal == nil else { return [] }
            terminal = outcome
            let actions = Array(cancellationObservers.values)
            cancellationObservers.removeAll()
            return actions
        }
    }

    private let lock = NSLock()
    private var cancelled = false
    private var cancelAction: (@Sendable () -> Void)?
    private var cancellationObservers: [UUID: @Sendable () -> Void] = [:]

    /// Whether the caller cancelled the job, independent of its winning terminal outcome.
    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        let actions: [@Sendable () -> Void] = lock.withLock {
            guard !cancelled else { return [] }
            cancelled = true
            if terminal == nil { terminal = .cancelled }
            let actions = Array(cancellationObservers.values) + (cancelAction.map { [$0] } ?? [])
            cancellationObservers.removeAll()
            cancelAction = nil
            return actions
        }
        actions.forEach { $0() }
    }

    /// Registers a synchronous cancellation action without replacing host-wait cancellation.
    ///
    /// The action runs on whatever thread cancels or records a terminal outcome on the token, possibly while a
    /// lock of the caller is held (the script runtime's transport records outcomes under its own lock). It must
    /// return promptly and never wait on another thread, a lock another observer or a transport may hold, or a
    /// task: cancel, signal and return.
    @discardableResult
    func addCancellationObserver(_ action: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        let runNow = lock.withLock {
            guard !cancelled, terminal == nil else { return true }
            cancellationObservers[id] = action
            return false
        }
        if runNow { action() }
        return id
    }

    func removeCancellationObserver(_ id: UUID) {
        lock.withLock { cancellationObservers[id] = nil }
    }

    /// Runs the host wait's cancellation action when cancelled, or immediately if already cancelled.
    func setCancelAction(_ action: (@Sendable () -> Void)?) {
        let runNow = lock.withLock {
            guard !cancelled else { return true }
            cancelAction = action
            return false
        }
        if runNow { action?() }
    }
}

/// One export's monotonic wall-clock watchdog. Expiry claims the terminal outcome before waking
/// host work. Completion and interruption share the lock, so an old observer cannot advance the
/// engine epoch after the next invocation has armed its deadline.
final class ExportWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var timer: DispatchWorkItem?
    private let token: CallToken
    private let name: String
    private let advanceEpoch: @Sendable () -> Void

    init(token: CallToken, name: String, seconds: TimeInterval, interrupt: @escaping @Sendable () -> Void) {
        self.token = token
        self.name = name
        self.advanceEpoch = interrupt
        let timer = DispatchWorkItem { [weak self] in self?.expire() }
        self.timer = timer
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: timer)
    }

    func interrupt() {
        lock.withLock {
            guard active else { return }
            advanceEpoch()
        }
    }

    func expire() {
        let actions: [@Sendable () -> Void]? = lock.withLock {
            guard active else { return nil }
            return token.prepareClaim(.exportTimedOut(name))
        }
        guard let actions else { return }
        actions.forEach { $0() }
        token.cancel()
    }

    func finish() {
        lock.withLock {
            active = false
            timer?.cancel()
            timer = nil
        }
    }
}

/// How waiting on host work ended.
enum HostCallOutcome<Value> {
    case completed(Value)
    case failed(any Error)
    case cancelled
    case timedOut

    var isCompleted: Bool {
        if case .completed = self { return true }
        return false
    }
}

extension HostCallOutcome: Sendable where Value: Sendable {}

/// Where the host work's outcome is published once. The first outcome wins and wakes the
/// waiting thread; later ones (a result arriving after a timeout) are dropped.
final class HostCallCell<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var outcome: HostCallOutcome<Value>?
    private let timeout: (token: CallToken, kind: HostCallKind)?

    init(timeout: (token: CallToken, kind: HostCallKind)? = nil) { self.timeout = timeout }

    /// Policy callbacks and watchdog settlement share this lock. A callback after settlement has
    /// no authority; one admitted before settlement reserves its terminal outcome before unlocking.
    @discardableResult
    func recordPolicyIfPending(_ policy: HostNetworkPolicyOutcome, token: CallToken) -> Bool {
        let actions: [@Sendable () -> Void]? = lock.withLock {
            guard outcome == nil else { return nil }
            return token.prepareClaim(.policy(policy))
        }
        guard let actions else { return false }
        actions.forEach { $0() }
        return true
    }

    func finish(_ outcome: HostCallOutcome<Value>) {
        let actions: [@Sendable () -> Void]? = lock.withLock {
            guard self.outcome == nil else { return nil }
            self.outcome = outcome
            if case .timedOut = outcome, let timeout {
                return timeout.token.prepareClaim(.hostCallTimedOut(timeout.kind))
            }
            return []
        }
        guard let actions else { return }
        actions.forEach { $0() }
        semaphore.signal()
    }

    /// Blocks until an outcome is published or `deadline` passes.
    func wait(until deadline: DispatchTime) -> HostCallOutcome<Value> {
        if semaphore.wait(timeout: deadline) == .timedOut {
            finish(.timedOut)
        }
        return lock.withLock { outcome ?? .timedOut }
    }
}

extension WasmBridge {
    /// Runs async host work for the current plugin call and blocks the runner's queue until the
    /// work finishes, the call is cancelled, or `timeout` passes. On cancellation or timeout the
    /// work is cancelled and its late result is dropped.
    func waitForHostWork<Value: Sendable>(
        token: CallToken,
        timeout: TimeInterval,
        cell: HostCallCell<Value> = HostCallCell(),
        _ work: @escaping @Sendable () async throws -> Value
    ) -> HostCallOutcome<Value> {
        if token.isCancelled { return .cancelled }

        let task = Task {
            do {
                cell.finish(.completed(try await work()))
            } catch {
                cell.finish(.failed(error))
            }
        }
        token.setCancelAction {
            cell.finish(.cancelled)
            task.cancel()
        }
        let outcome = cell.wait(until: .now() + timeout)
        token.setCancelAction(nil)
        if case .completed = outcome {} else { task.cancel() }
        return outcome
    }
}
