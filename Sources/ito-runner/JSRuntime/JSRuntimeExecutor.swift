import CTxiki
import Foundation

/// Stable, sanitized failures of a `js_runtime_v1` evaluation. Codes only: no script text, exception
/// message, URL or response content ever appears in one.
public enum JSRuntimeFailure: String, Error, Sendable {
    case invalidRequest = "invalid_request"
    case unavailable = "capability_unavailable"
    /// Too many earlier evaluations are still stuck in uninterruptible work.
    case capacityExceeded = "capacity_exceeded"
    case syntax
    case exception
    case timedOut = "deadline_exceeded"
    case cpuLimit = "cpu_limit"
    case cancelled
    case heapLimit = "heap_limit"
    case stackLimit = "stack_limit"
    case outputLimit = "output_limit"
    case nonString = "invalid_result"
    case unsettled
    case moduleLoadFailed = "module_load_failed"
    case requestLimit = "request_limit"
    case networkRefused = "network_refused"
}

public enum JSScriptKind: String, Sendable {
    /// A classic script with top-level `await`; its completion value is the result.
    case script
    /// An ES module; its awaited `default` export is the result.
    case module
}

/// Resource bounds of one evaluation. Bounds outside the stated ranges are rejected, never clamped.
public struct JSRuntimeLimits: Sendable, Equatable {
    public static let wallRange: ClosedRange<UInt32> = 1...60_000
    public static let cpuRange: ClosedRange<UInt32> = 1...15_000
    /// The runtime's own bootstrap heap counts against the limit.
    public static let heapRange: ClosedRange<UInt64> = (4 << 20)...(64 << 20)
    public static let outputRange: ClosedRange<UInt32> = 1...65_536
    public static let requestRange: ClosedRange<UInt32> = 1...64

    public var wallMilliseconds: UInt32
    public var cpuMilliseconds: UInt32
    public var heapBytes: UInt64
    public var maxOutputBytes: UInt32

    public init(
        wallMilliseconds: UInt32 = 10_000, cpuMilliseconds: UInt32 = 5_000,
        heapBytes: UInt64 = 32 << 20, maxOutputBytes: UInt32 = 65_536
    ) {
        self.wallMilliseconds = wallMilliseconds
        self.cpuMilliseconds = cpuMilliseconds
        self.heapBytes = heapBytes
        self.maxOutputBytes = maxOutputBytes
    }

    var isValid: Bool {
        Self.wallRange.contains(wallMilliseconds) && Self.cpuRange.contains(cpuMilliseconds)
            && Self.heapRange.contains(heapBytes) && Self.outputRange.contains(maxOutputBytes)
    }
}

/// Network access for one evaluation. Absent means every request is refused.
public struct JSRuntimeNetwork: Sendable {
    public let maxRequests: UInt32
    public let transport: any JSNetworkTransport

    public init(maxRequests: UInt32, transport: any JSNetworkTransport) {
        self.maxRequests = maxRequests
        self.transport = transport
    }
}

public struct JSRuntimeRequest: Sendable {
    public var kind: JSScriptKind
    public var source: String
    /// An http(s) URL that becomes `location` and the base of relative request URLs.
    public var origin: String?
    public var limits: JSRuntimeLimits
    /// In-memory modules, importable by exact name from a module or from `import()`.
    public var modules: [String: String]
    public var network: JSRuntimeNetwork?
    /// The private directory the `tjs` filesystem API is confined to. Absent means no filesystem.
    public var filesystemRoot: URL?
    /// Cap on that directory's total size, what the script writes included. Writes past it fail with ENOSPC.
    public var filesystemQuotaBytes: UInt64
    /// Who the evaluation runs for (the plugin's source id). Evaluations the watchdog gave up on are counted per
    /// owner, so one plugin cannot take the runtime away from the others.
    public var owner: String = ""

    public static let defaultFilesystemQuotaBytes: UInt64 = 16 << 20

    public init(
        kind: JSScriptKind, source: String, origin: String? = nil, limits: JSRuntimeLimits = JSRuntimeLimits(),
        modules: [String: String] = [:], network: JSRuntimeNetwork? = nil, filesystemRoot: URL? = nil,
        filesystemQuotaBytes: UInt64 = JSRuntimeRequest.defaultFilesystemQuotaBytes
    ) {
        self.filesystemQuotaBytes = filesystemQuotaBytes
        self.kind = kind
        self.source = source
        self.origin = origin
        self.limits = limits
        self.modules = modules
        self.network = network
        self.filesystemRoot = filesystemRoot
    }
}

public struct JSRuntimeOutput: Sendable, Equatable {
    public let text: String
    public let wallMilliseconds: UInt32
    public let cpuMilliseconds: UInt32
    public let requests: UInt32
}

/// Runs plugin JavaScript on the native txiki.js runtime (`js_runtime_v1`).
///
/// Every call builds a fresh runtime on a dedicated 8 MiB-stack thread, runs one script or module to
/// settlement, and tears the runtime down: no global, module, timer or storage survives. The
/// calling thread blocks. Limits: wall clock and JS-thread CPU time (both enforced by the engine's interrupt
/// poll, so a busy loop is stopped; wall also wakes an idle loop), heap, output size and request count,
/// plus cancellation through ``ScriptCancellation``. Work the engine does not poll (one huge `JSON.parse`,
/// a threadpool digest) is covered by a watchdog: if the thread has not returned two seconds after the wall
/// deadline, the call reports `deadline_exceeded` and the thread is abandoned; it releases its own
/// resources if it ever returns.
/// Counts evaluation threads the watchdog gave up on. Such a thread is stuck in work the engine cannot
/// interrupt and holds its heap until that work ends. Counted per owner (a plugin): while `maxAlive` of an
/// owner's are still stuck its new evaluations are refused, and after `maxTotal` abandonments in one process
/// lifetime that owner's runtime is unavailable until relaunch. Every other plugin keeps running. Across all
/// owners at most `maxAliveAnywhere` may be stuck at once, which bounds the memory they hold.
final class JSRuntimeAbandonment: @unchecked Sendable {
    static let shared = JSRuntimeAbandonment(maxAlive: 2, maxTotal: 3, maxAliveAnywhere: 4)

    enum Admission: Equatable { case allowed, disabled, saturated }

    let maxAlive: Int
    let maxTotal: Int
    let maxAliveAnywhere: Int
    private struct Counts { var alive = 0, total = 0 }
    private let lock = NSLock()
    private var owners: [String: Counts] = [:]
    private var aliveEverywhere = 0

    init(maxAlive: Int, maxTotal: Int, maxAliveAnywhere: Int? = nil) {
        self.maxAlive = maxAlive
        self.maxTotal = maxTotal
        self.maxAliveAnywhere = maxAliveAnywhere ?? Int.max
    }

    func admission(owner: String = "") -> Admission {
        lock.withLock {
            let counts = owners[owner] ?? Counts()
            if counts.total >= maxTotal { return .disabled }
            if counts.alive >= maxAlive || aliveEverywhere >= maxAliveAnywhere { return .saturated }
            return .allowed
        }
    }

    func alive(owner: String = "") -> Int { lock.withLock { owners[owner]?.alive ?? 0 } }
    func total(owner: String = "") -> Int { lock.withLock { owners[owner]?.total ?? 0 } }
    func isDisabled(owner: String = "") -> Bool { admission(owner: owner) == .disabled }
    var aliveAnywhere: Int { lock.withLock { aliveEverywhere } }

    func abandoned(owner: String = "") {
        lock.withLock {
            owners[owner, default: Counts()].alive += 1
            owners[owner, default: Counts()].total += 1
            aliveEverywhere += 1
        }
    }

    func returned(owner: String = "") {
        lock.withLock {
            owners[owner, default: Counts()].alive -= 1
            aliveEverywhere -= 1
        }
    }
}

public enum JSRuntimeExecutor {
    /// How long past the wall deadline the caller waits for the evaluation thread before abandoning it.
    static let watchdogGraceMilliseconds = 2_000
    static let threadStackBytes = 8 * 1024 * 1024
    static let engineStackBytes: UInt64 = 6 * 1024 * 1024

    public static var isAvailable: Bool { ito_js_initialize() == 1 }

    /// The upstream runtime's version string.
    public static var runtimeVersion: String { String(cString: ito_js_runtime_version()) }

    private final class RunState: @unchecked Sendable {
        let lock = NSLock()
        var job: OpaquePointer?
        var finished = false
        var abandoned = false
        var result: ito_js_result?

        func interrupt(_ reason: ito_js_interrupt_reason) {
            lock.withLock { if let job { ito_js_job_interrupt(job, Int32(reason.rawValue)) } }
        }
    }

    public static func run(_ request: JSRuntimeRequest, cancellation: ScriptCancellation) throws -> JSRuntimeOutput {
        try run(request, cancellation: cancellation, watchdogGraceMilliseconds: watchdogGraceMilliseconds, ledger: .shared)
    }

    static func run(
        _ request: JSRuntimeRequest, cancellation: ScriptCancellation, watchdogGraceMilliseconds: Int,
        ledger: JSRuntimeAbandonment
    ) throws -> JSRuntimeOutput {
        guard ito_js_initialize() == 1 else { throw JSRuntimeFailure.unavailable }
        switch ledger.admission(owner: request.owner) {
        case .allowed: break
        case .disabled: throw JSRuntimeFailure.unavailable
        case .saturated: throw JSRuntimeFailure.capacityExceeded
        }
        guard request.source.utf8.count <= ProtectedSourceWire.maximumSourceBytes, request.limits.isValid,
              request.network.map({ JSRuntimeLimits.requestRange.contains($0.maxRequests) }) ?? true,
              request.modules.allSatisfy({ !$0.key.isEmpty && !$0.key.utf8.contains(0) && !$0.value.utf8.contains(0) }),
              !request.source.utf8.contains(0), request.origin.map(Self.validOrigin) ?? true
        else { throw JSRuntimeFailure.invalidRequest }
        guard !cancellation.isCancelled else { throw JSRuntimeFailure.cancelled }

        let bridge = request.network.map { JSHTTPBridge(transport: $0.transport) }
        // Whatever path leaves this function, the bridge stops and the transport is told the evaluation is over.
        func endNetwork() {
            bridge?.shutdown()
            request.network?.transport.evaluationDidEnd()
        }
        let state = RunState()
        let finished = DispatchSemaphore(value: 0)

        guard let job = makeJob(request, bridge: bridge) else {
            endNetwork()
            throw JSRuntimeFailure.invalidRequest
        }
        bridge?.attach(job: job)
        state.job = job

        // The job is owned by this evaluation: only the thread below runs and destroys it.
        nonisolated(unsafe) let owned = job
        let thread = Thread {
            var result = ito_js_result()
            ito_js_job_run(owned, &result)
            bridge?.shutdown()
            let abandoned = state.lock.withLock { () -> Bool in
                state.job = nil
                if !state.abandoned {
                    state.result = result
                    state.finished = true
                }
                return state.abandoned
            }
            ito_js_job_destroy(owned)
            if abandoned {
                ito_js_result_dispose(&result)
                ledger.returned(owner: request.owner)
            } else {
                finished.signal()
            }
        }
        thread.stackSize = threadStackBytes
        thread.qualityOfService = .userInitiated
        thread.name = "ito.js-runtime"

        let observer = cancellation.register { state.interrupt(ITO_JS_INTERRUPT_CANCEL) }
        defer { cancellation.unregister(observer) }
        thread.start()

        let wait = Int(request.limits.wallMilliseconds) + watchdogGraceMilliseconds
        if finished.wait(timeout: .now() + .milliseconds(wait)) == .timedOut {
            let completed = state.lock.withLock { () -> Bool in
                if state.finished { return true }
                state.abandoned = true
                // Counted under the same lock the thread reads `abandoned` under, so its `returned()` follows this.
                ledger.abandoned(owner: request.owner)
                return false
            }
            if !completed {
                state.interrupt(ITO_JS_INTERRUPT_WALL)
                bridge?.shutdown(joinSeconds: 0.5)
                request.network?.transport.evaluationDidEnd()
                throw JSRuntimeFailure.timedOut
            }
        }

        // The thread has shut the bridge down and destroyed its job; nothing of the evaluation is still running.
        endNetwork()
        var result = state.lock.withLock { state.result }!
        defer { ito_js_result_dispose(&result) }
        return try output(result)
    }

    private static func output(_ result: ito_js_result) throws -> JSRuntimeOutput {
        switch Int32(result.status) {
        case Int32(ITO_JS_OK.rawValue):
            let text = result.text.map { String(decoding: UnsafeBufferPointer(start: UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self), count: result.text_len), as: UTF8.self) } ?? ""
            return JSRuntimeOutput(
                text: text, wallMilliseconds: result.wall_ms, cpuMilliseconds: result.cpu_ms, requests: result.requests)
        case Int32(ITO_JS_SYNTAX.rawValue): throw JSRuntimeFailure.syntax
        case Int32(ITO_JS_TIMED_OUT.rawValue): throw JSRuntimeFailure.timedOut
        case Int32(ITO_JS_CPU_LIMIT.rawValue): throw JSRuntimeFailure.cpuLimit
        case Int32(ITO_JS_CANCELLED.rawValue): throw JSRuntimeFailure.cancelled
        case Int32(ITO_JS_HEAP_LIMIT.rawValue): throw JSRuntimeFailure.heapLimit
        case Int32(ITO_JS_STACK_LIMIT.rawValue): throw JSRuntimeFailure.stackLimit
        case Int32(ITO_JS_OUTPUT_LIMIT.rawValue): throw JSRuntimeFailure.outputLimit
        case Int32(ITO_JS_NON_STRING.rawValue): throw JSRuntimeFailure.nonString
        case Int32(ITO_JS_UNSETTLED.rawValue): throw JSRuntimeFailure.unsettled
        case Int32(ITO_JS_MODULE_LOAD.rawValue): throw JSRuntimeFailure.moduleLoadFailed
        case Int32(ITO_JS_REQUEST_LIMIT.rawValue): throw JSRuntimeFailure.requestLimit
        case Int32(ITO_JS_NETWORK_REFUSED.rawValue): throw JSRuntimeFailure.networkRefused
        case Int32(ITO_JS_INVALID.rawValue): throw JSRuntimeFailure.invalidRequest
        case Int32(ITO_JS_BOOTSTRAP.rawValue): throw JSRuntimeFailure.unavailable
        // Too many entries in the private directory to account for: the same refusal as too many stuck threads.
        case Int32(ITO_JS_FS_LIMIT.rawValue): throw JSRuntimeFailure.capacityExceeded
        default: throw JSRuntimeFailure.exception
        }
    }

    private static func validOrigin(_ origin: String) -> Bool {
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil,
              url.user == nil, url.password == nil else { return false }
        return true
    }

    /// Builds the C job. Strings are copied by the C side, so temporary C strings suffice.
    private static func makeJob(_ request: JSRuntimeRequest, bridge: JSHTTPBridge?) -> OpaquePointer? {
        var owned: [UnsafeMutablePointer<CChar>] = []
        defer { owned.forEach { free($0) } }
        func copy(_ string: String) -> UnsafeMutablePointer<CChar>? {
            guard let pointer = strdup(string) else { return nil }
            owned.append(pointer)
            return pointer
        }

        var modules: [ito_js_module] = []
        for (name, source) in request.modules.sorted(by: { $0.key < $1.key }) {
            guard let n = copy(name), let s = copy(source) else { return nil }
            modules.append(ito_js_module(name: n, source: s, source_len: source.utf8.count))
        }
        guard let source = copy(request.source) else { return nil }
        let origin = request.origin.flatMap(copy)
        let root = request.filesystemRoot.flatMap { copy($0.standardizedFileURL.path) }

        var config = ito_js_config()
        config.kind = Int32(request.kind == .module ? ITO_JS_KIND_MODULE.rawValue : ITO_JS_KIND_SCRIPT.rawValue)
        config.source = UnsafePointer(source)
        config.source_len = request.source.utf8.count
        config.wall_ms = request.limits.wallMilliseconds
        config.cpu_ms = request.limits.cpuMilliseconds
        config.heap_bytes = request.limits.heapBytes
        config.stack_bytes = engineStackBytes
        config.max_output_bytes = request.limits.maxOutputBytes
        config.origin = origin.map { UnsafePointer($0) }
        config.fs_root = root.map { UnsafePointer($0) }
        config.fs_quota_bytes = request.filesystemQuotaBytes
        if let network = request.network, let bridge {
            config.network = Int32(ITO_JS_NETWORK_HOST.rawValue)
            config.max_requests = network.maxRequests
            config.http = bridge.host
        }
        return modules.withUnsafeBufferPointer { buffer in
            config.modules = buffer.baseAddress
            config.module_count = buffer.count
            return ito_js_job_create(&config)
        }
    }
}
