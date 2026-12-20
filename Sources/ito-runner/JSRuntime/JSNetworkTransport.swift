import CTxiki
import Foundation

// MARK: - Transport seam

/// What a script's `fetch`, `XMLHttpRequest` or `import 'https://…'` is. The runtime has no network
/// stack of its own: every request is handed to a ``JSNetworkTransport``.
public struct JSHTTPRequest: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case xhr, script }
    public enum Redirect: Sendable, Equatable {
        /// The transport follows redirects under its own policy.
        case follow
        /// The script receives the 3xx response itself (`redirect: 'manual'`, or `'error'`, which the
        /// script's shim turns into a failure).
        case manual
    }

    public let id: UInt64
    public let kind: Kind
    public let method: String
    public let url: String
    public let headers: [(name: String, value: String)]
    public let body: Data?
    public let redirect: Redirect
    /// Zero means the transport's default.
    public let timeoutMilliseconds: UInt32

    public init(
        id: UInt64, kind: Kind, method: String, url: String, headers: [(name: String, value: String)],
        body: Data?, redirect: Redirect, timeoutMilliseconds: UInt32
    ) {
        self.id = id
        self.kind = kind
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.redirect = redirect
        self.timeoutMilliseconds = timeoutMilliseconds
    }

    public static func == (lhs: JSHTTPRequest, rhs: JSHTTPRequest) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.method == rhs.method && lhs.url == rhs.url
            && lhs.body == rhs.body && lhs.redirect == rhs.redirect
            && lhs.timeoutMilliseconds == rhs.timeoutMilliseconds
            && lhs.headers.elementsEqual(rhs.headers) { $0.name == $1.name && $0.value == $1.value }
    }
}

public struct JSHTTPResponse: Sendable {
    public let status: Int
    /// The URL of the last response, as the transport observed it.
    public let finalURL: String
    public let headers: [(name: String, value: String)]
    public let body: Data

    public init(status: Int, finalURL: String, headers: [(name: String, value: String)], body: Data) {
        self.status = status
        self.finalURL = finalURL
        self.headers = headers
        self.body = body
    }
}

public enum JSHTTPFailure: Error, Sendable, Equatable {
    case network
    case timedOut
    case cancelled
    /// Host policy refused the request (admission, foreground, pacing, budget). Surfaces as `network_refused`.
    case refused
    case tooLarge
}

/// The injection point for how plugin HTTP leaves the runtime. The runner's production transport routes
/// through its profiled fetch path, so admission, cookies, pacing and redirect policy apply; tests inject
/// a fake. `perform` must honour task cancellation: the executor cancels every in-flight request when the
/// evaluation ends, is cancelled, or times out, and waits only a fraction of a second for them to finish
/// (`JSHTTPBridge.joinSeconds`): a transport that is slow to cancel must not make the evaluation overrun its
/// watchdog. Cancellation observers a transport reaches (a call token's) must not block either; see
/// `CallToken.addCancellationObserver`.
public protocol JSNetworkTransport: Sendable {
    func perform(_ request: JSHTTPRequest) async throws -> JSHTTPResponse

    /// Called once, on every path, after the last request of the evaluation finished or was cancelled and
    /// before the evaluation's caller returns. A transport that touches state that outlives the evaluation
    /// (a plugin call's token, say) must stop doing so here; it may be called while the evaluation thread
    /// is still unwinding after a watchdog abandonment.
    func evaluationDidEnd()
}

public extension JSNetworkTransport {
    func evaluationDidEnd() {}
}

// MARK: - C bridge

/// Connects the runtime's C host hooks to a ``JSNetworkTransport`` for one evaluation.
final class JSHTTPBridge: @unchecked Sendable {
    /// How long an evaluation waits for cancelled requests to finish. Well under the caller's watchdog grace
    /// (2 s): a transport that is slow to cancel must not turn a timeout into an abandoned thread.
    static let joinSeconds: TimeInterval = 0.4

    private let transport: any JSNetworkTransport
    private let condition = NSCondition()
    private var job: OpaquePointer?
    private var closed = false
    private var tasks: [UInt64: Task<Void, Never>] = [:]

    init(transport: any JSNetworkTransport) { self.transport = transport }

    func attach(job: OpaquePointer) { condition.withLock { self.job = job } }

    /// Refuses new requests, cancels every in-flight one and waits (at most `joinSeconds`) until each has
    /// finished, so no transport call is running once the evaluation's caller returns. Idempotent. After it
    /// returns no completion reaches the job. Returns false if a transport ignored cancellation for that long.
    @discardableResult
    func shutdown(joinSeconds: TimeInterval = JSHTTPBridge.joinSeconds) -> Bool {
        condition.lock()
        closed = true
        job = nil
        let live = Array(tasks.values)
        condition.unlock()
        live.forEach { $0.cancel() }

        let deadline = Date().addingTimeInterval(joinSeconds)
        condition.lock()
        defer { condition.unlock() }
        while !tasks.isEmpty {
            if !condition.wait(until: deadline) { return tasks.isEmpty }
        }
        return true
    }

    var host: ito_js_http_host {
        ito_js_http_host(
            context: Unmanaged.passUnretained(self).toOpaque(),
            start: { context, request in
                guard let context, let request else { return }
                Unmanaged<JSHTTPBridge>.fromOpaque(context).takeUnretainedValue().start(request.pointee)
            },
            cancel: { context, id in
                guard let context else { return }
                Unmanaged<JSHTTPBridge>.fromOpaque(context).takeUnretainedValue().cancel(id)
            })
    }

    private func start(_ c: ito_js_http_request) {
        var headers: [(name: String, value: String)] = []
        if let pairs = c.headers {
            for index in 0..<c.header_count {
                guard let name = pairs[2 * index], let value = pairs[2 * index + 1] else { continue }
                headers.append((String(cString: name), String(cString: value)))
            }
        }
        let request = JSHTTPRequest(
            id: c.id, kind: c.kind == Int32(ITO_JS_HTTP_SCRIPT.rawValue) ? .script : .xhr,
            method: String(cString: c.method), url: String(cString: c.url), headers: headers,
            body: c.body.map { Data(bytes: $0, count: c.body_len) },
            redirect: c.redirect == Int32(ITO_JS_HTTP_FOLLOW.rawValue) ? .follow : .manual,
            timeoutMilliseconds: c.timeout_ms)
        condition.withLock {
            // A closed bridge starts nothing: the evaluation is over, whatever the script still asks for.
            guard !closed else { return }
            // The task body takes the lock to finish, so it cannot complete before it is registered.
            tasks[request.id] = Task.detached { [transport] in
                let result: Result<JSHTTPResponse, JSHTTPFailure>
                do { result = .success(try await transport.perform(request)) }
                catch let failure as JSHTTPFailure { result = .failure(failure) }
                catch is CancellationError { result = .failure(.cancelled) }
                catch { result = .failure(.network) }
                self.complete(request.id, result)
            }
        }
    }

    private func cancel(_ id: UInt64) {
        let task = condition.withLock { tasks[id] }
        task?.cancel()
    }

    private func complete(_ id: UInt64, _ result: Result<JSHTTPResponse, JSHTTPFailure>) {
        condition.lock()
        defer {
            tasks.removeValue(forKey: id)
            condition.broadcast()
            condition.unlock()
        }
        guard let job else { return }
        switch result {
        case .failure(let failure):
            var response = ito_js_http_response()
            switch failure {
            case .network: response.failure = Int32(ITO_JS_HTTP_NETWORK.rawValue)
            case .timedOut: response.failure = Int32(ITO_JS_HTTP_TIMED_OUT.rawValue)
            case .cancelled: response.failure = Int32(ITO_JS_HTTP_CANCELLED.rawValue)
            case .refused: response.failure = Int32(ITO_JS_HTTP_REFUSED.rawValue)
            case .tooLarge: response.failure = Int32(ITO_JS_HTTP_TOO_LARGE.rawValue)
            }
            ito_js_job_http_complete(job, id, &response)
        case .success(let value):
            var pointers: [UnsafeMutablePointer<CChar>?] = []
            defer { pointers.forEach { free($0) } }
            for header in value.headers {
                pointers.append(strdup(header.name))
                pointers.append(strdup(header.value))
            }
            let finalURL = strdup(value.finalURL)
            defer { free(finalURL) }
            value.body.withUnsafeBytes { raw in
                pointers.withUnsafeBufferPointer { buffer in
                    buffer.withMemoryRebound(to: UnsafePointer<CChar>?.self) { headerPointers in
                        var response = ito_js_http_response(
                            failure: Int32(ITO_JS_HTTP_OK.rawValue), status: Int32(clamping: value.status),
                            final_url: finalURL, headers: headerPointers.baseAddress,
                            header_count: value.headers.count,
                            body: raw.bindMemory(to: UInt8.self).baseAddress, body_len: value.body.count)
                        ito_js_job_http_complete(job, id, &response)
                    }
                }
            }
        }
    }
}
