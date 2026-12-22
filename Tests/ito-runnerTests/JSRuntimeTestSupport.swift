import Foundation
@testable import ito_runner

/// A transport that never touches the network: it answers from a closure and records what it saw.
final class FakeJSTransport: JSNetworkTransport, @unchecked Sendable {
    typealias Handler = @Sendable (JSHTTPRequest) async throws -> JSHTTPResponse

    private let lock = NSLock()
    private var seen: [JSHTTPRequest] = []
    private var cancelledIDs: [UInt64] = []
    private let handler: Handler
    /// Signalled when a request reaches the transport.
    let started = DispatchSemaphore(value: 0)
    /// Signalled when a request observed its own cancellation.
    let cancelledSignal = DispatchSemaphore(value: 0)

    init(_ handler: @escaping Handler) { self.handler = handler }

    var requests: [JSHTTPRequest] { lock.withLock { seen } }
    var cancelled: [UInt64] { lock.withLock { cancelledIDs } }

    func perform(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        lock.withLock { seen.append(request) }
        started.signal()
        do {
            return try await handler(request)
        } catch {
            if Task.isCancelled || error is CancellationError {
                lock.withLock { cancelledIDs.append(request.id) }
                cancelledSignal.signal()
            }
            throw error
        }
    }

    static func ok(_ body: String, status: Int = 200, headers: [(name: String, value: String)] = []) -> Handler {
        { request in
            JSHTTPResponse(status: status, finalURL: request.url, headers: headers, body: Data(body.utf8))
        }
    }

    /// Never answers; only cancellation ends it.
    static let hang: Handler = { _ in
        try await Task.sleep(for: .seconds(120))
        throw JSHTTPFailure.network
    }
}

func runJS(
    _ source: String, kind: JSScriptKind = .script, limits: JSRuntimeLimits = JSRuntimeLimits(),
    origin: String? = nil, modules: [String: String] = [:], transport: (any JSNetworkTransport)? = nil,
    maxRequests: UInt32 = 8, root: URL? = nil, cancellation: ScriptCancellation = ScriptCancellation()
) throws -> String {
    var request = JSRuntimeRequest(
        kind: kind, source: source, origin: origin, limits: limits, modules: modules,
        network: transport.map { JSRuntimeNetwork(maxRequests: maxRequests, transport: $0) }, filesystemRoot: root)
    request.limits = limits
    return try JSRuntimeExecutor.run(request, cancellation: cancellation).text
}

func jsFailure(_ body: () throws -> String) -> JSRuntimeFailure? {
    do { _ = try body(); return nil } catch let failure as JSRuntimeFailure { return failure } catch { return nil }
}

func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ito-js-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Runs blocking work on a dispatch queue so a test never holds a cooperative-pool thread: the runtime's
/// transport bridge needs that pool to make progress while the evaluation thread waits on it.
func offCooperativePool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(with: Result { try work() }) }
    }
}

/// Waits for a semaphore without holding a cooperative-pool thread.
func waitSignal(_ semaphore: DispatchSemaphore) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            semaphore.wait()
            continuation.resume()
        }
    }
}

/// Work started on a dispatch queue whose result can be awaited later.
final class OffPool<T: Sendable>: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var result: Result<T, any Error>?

    init(_ work: @escaping @Sendable () throws -> T) {
        DispatchQueue.global().async {
            self.result = Result { try work() }
            self.done.signal()
        }
    }

    func value() async throws -> T {
        await waitSignal(done)
        return try result!.get()
    }
}
