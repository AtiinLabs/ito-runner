import Foundation

/// Thread-safe, irreversible cancellation of bounded JavaScript evaluations.
/// Cancelling synchronously signals every bound outer VM; no polling task is used.
public final class ScriptCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var observers: [UUID: @Sendable () -> Void] = [:]

    /// Creates an uncancelled operation token.
    public init() {}

    /// Whether cancellation has been requested. Once true, it never resets.
    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Immediately marks the token cancelled and signals its active evaluations.
    /// Safe to call from any thread, including before an evaluation binds to it.
    public func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        let callbacks = observers
        observers = [:]
        lock.unlock()
        for callback in callbacks.values { callback() }
    }

    // Registration and the already-cancelled check are one atomic operation.
    // Callbacks always run outside the token lock to avoid lock-order inversion.
    func register(_ callback: @escaping @Sendable () -> Void) -> UUID? {
        lock.lock()
        if cancelled {
            lock.unlock()
            callback()
            return nil
        }
        let identifier = UUID()
        observers[identifier] = callback
        lock.unlock()
        return identifier
    }

    @discardableResult
    func unregister(_ identifier: UUID?) -> Bool {
        lock.lock()
        if let identifier { observers.removeValue(forKey: identifier) }
        let cancelled = cancelled
        lock.unlock()
        return cancelled
    }
}
