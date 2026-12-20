import Foundation

extension WasmBridge {
    /// Answers one `ito:core/script.eval_v1` request. A `"v": 2` request runs on the native runtime; every other
    /// one on the bounded engine. The envelope of a failure always matches the request's version.
    ///
    /// Runs on the runner queue. Nothing here, and nothing the evaluation thread is given, reads the bridge or
    /// the call token again after this returns: the runtime's host is built from values captured now.
    func evaluateScript(_ input: [UInt8], token: CallToken?) throws -> [UInt8] {
        let version = ProtectedScriptBridge.isRuntimeRequest(input) ? 2 : 1
        func failure(_ code: ProtectedSourceErrorCode) throws -> [UInt8] {
            try ProtectedSourceWire.encodeFailure(ProtectedSourceError(code: code), version: version)
        }
        guard version == 2 ? jsRuntimeAvailable() : scriptEvaluationAvailable() else {
            return try failure(.capabilityUnavailable)
        }
        guard let token else { return try failure(.missingContext) }
        let cancellation = ScriptCancellation()
        let v1Gate = scriptGate
        let v2Gate = jsRuntimeGate
        // A request queued behind another waits on its own gate, so cancelling the call must wake both.
        let observer = token.addCancellationObserver {
            cancellation.cancel()
            v1Gate.wakeWaiters()
            v2Gate.wakeWaiters()
        }
        defer { token.removeCancellationObserver(observer) }
        do {
            return try ProtectedScriptBridge.evaluate(
                input, cancellation: cancellation, gate: v1Gate, jsRuntime: jsRuntimeHost(token: token))
        } catch let error as ProtectedSourceError {
            return try ProtectedSourceWire.encodeFailure(error, version: version)
        } catch {
            return try failure(.invalidResult)
        }
    }

    /// The `"v": 2` host: availability, filesystem directory and a transport over the plugin's profiled fetch.
    func jsRuntimeHost(token: CallToken) -> JSRuntimeHost {
        var host = JSRuntimeHost()
        host.isAvailable = jsRuntimeAvailable
        host.filesystemRoot = jsRuntimeFilesystemRoot
        host.gate = jsRuntimeGate
        host.owner = token.context.sourceID
        if let execute = jsRuntimeExecuteOverride { host.execute = execute }
        let override = jsRuntimeTransportOverride
        let module = profiledNetModule
        let capabilities = module as? any ProfiledNetCapabilities
        let supportsPacing = capabilities?.supportsPacing == true
        let supportsProfiles = capabilities?.supportsRequestProfiles == true
        let netTimeout = timeouts.net
        host.transport = { policy in
            if let override { return override(policy) }
            guard let module else { return nil }
            return ProfiledJSNetworkTransport(
                module: module, token: token, timeout: netTimeout, supportsPacing: supportsPacing,
                supportsRequestProfiles: supportsProfiles, policy: policy)
        }
        return host
    }
}

/// Routes script HTTP through the runner's profiled fetch (`net_v3`) of the calling plugin's call, so
/// admission, per-source cookies, pacing, redirect policy and allowance accounting all apply, and a
/// policy refusal is recorded on the call token.
///
/// Each request awaits `module.fetch` directly, so it is an ordinary cancellable task: cancelling the call
/// token (which cancels the evaluation), a timeout, an `AbortController` or the evaluation ending cancels
/// it. It reads only values captured when the export called `eval_v1`, and it writes to the token only while
/// the evaluation is live; `evaluationDidEnd` closes that window before the export's `eval_v1` returns, so a
/// late answer can neither decide the export's outcome nor touch the next call's state.
final class ProfiledJSNetworkTransport: JSNetworkTransport, @unchecked Sendable {
    private let module: any ProfiledNetModule
    private let token: CallToken
    private let timeout: TimeInterval
    private let supportsPacing: Bool
    private let supportsProfiles: Bool
    private let policy: JSRuntimeNetworkPolicy
    private let lock = NSLock()
    private var live = true

    /// What a script may not set (Fetch's forbidden request headers, plus the ones the host's request
    /// profile and cookie jar own). Compared case-insensitively.
    static let forbiddenRequestHeaders: Set<String> = [
        "accept-charset", "accept-encoding", "access-control-request-headers", "access-control-request-method",
        "connection", "content-length", "cookie", "cookie2", "date", "dnt", "expect", "host", "keep-alive",
        "origin", "referer", "set-cookie", "te", "trailer", "transfer-encoding", "upgrade", "user-agent", "via"
    ]

    init(
        module: any ProfiledNetModule, token: CallToken, timeout: TimeInterval, supportsPacing: Bool,
        supportsRequestProfiles: Bool, policy: JSRuntimeNetworkPolicy
    ) {
        self.module = module
        self.token = token
        self.timeout = timeout
        self.supportsPacing = supportsPacing
        self.supportsProfiles = supportsRequestProfiles
        self.policy = policy
    }

    func evaluationDidEnd() { lock.withLock { live = false } }

    /// Runs `body` only while the evaluation is live, holding the lock so `evaluationDidEnd` waits for it.
    private func whileLive<T>(_ body: () -> T) -> T? {
        lock.lock()
        defer { lock.unlock() }
        return live ? body() : nil
    }

    static func requestHeaders(_ headers: [(name: String, value: String)]) -> [String: String] {
        var merged: [String: String] = [:]
        var spelling: [String: String] = [:]
        for (name, value) in headers {
            let lower = name.lowercased()
            guard !forbiddenRequestHeaders.contains(lower), !lower.hasPrefix("sec-"), !lower.hasPrefix("proxy-") else { continue }
            let key = spelling[lower] ?? name
            spelling[lower] = key
            merged[key] = merged[key].map { $0 + ", " + value } ?? value
        }
        return merged
    }

    func perform(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        guard whileLive({ true }) == true else { throw JSHTTPFailure.cancelled }
        if let terminal = token.terminalOutcome {
            throw Self.failure(for: WasmBridge.profiledTerminalResponse(token).failure ?? .admissionRefused, terminal: terminal)
        }
        let method = request.method.uppercased()
        guard !method.isEmpty else { throw JSHTTPFailure.refused }
        let policy = RequestPolicyV3(
            fetchKind: supportsProfiles ? (request.kind == .script ? .script : .xhr) : .none,
            initiator: supportsProfiles ? self.policy.origin.flatMap { ProtectedSourceWire.validHTTPSURL($0) ? $0 : nil } : nil,
            redirect: request.redirect == .follow ? .followWithinSite : .refuse,
            maxRedirects: request.redirect == .follow ? 5 : 0,
            pacing: self.policy.pacing, allowance: self.policy.allowance)
        let net = NetRequestV3(
            request: NetRequest(
                url: request.url, method: method, headers: Self.requestHeaders(request.headers),
                body: request.body.map { [UInt8]($0) }),
            policy: policy)
        if WasmBridge.profileFailure(net, supportsPacing: supportsPacing, supportsRequestProfiles: supportsProfiles) != nil {
            throw JSHTTPFailure.refused
        }

        let response: NetResponseV3
        do {
            response = WasmBridge.validatedProfiledResponse(try await fetch(net))
        } catch is TimedOut {
            _ = whileLive { token.recordHostCallTimeout(.net) }
            throw JSHTTPFailure.timedOut
        } catch {
            // Policy refusals and caller cancellation are recorded on the token, exactly as `fetchProfiled` does.
            let settled = whileLive { WasmBridge.profiledFailure(error, token: token) }
            throw Self.failure(for: settled?.failure ?? .cancelled, terminal: nil)
        }
        try Task.checkCancellation()
        if let failure = response.failure { throw Self.failure(for: failure, terminal: nil) }
        // The script never learns cookies: the host's jar is its own business (`cookie_query_v1`).
        let pairs = response.headers
            .filter { $0.key.lowercased() != "set-cookie" && $0.key.lowercased() != "set-cookie2" }
            .map { (name: $0.key, value: $0.value) }
        return JSHTTPResponse(status: Int(response.status), finalURL: response.finalURL, headers: pairs, body: Data(response.body))
    }

    private struct TimedOut: Error {}

    /// `module.fetch` raced against the host's net watchdog. Both children finish before this returns.
    private func fetch(_ net: NetRequestV3) async throws -> NetResponseV3 {
        let module = module
        let context = token.context
        let timeout = timeout
        return try await withThrowingTaskGroup(of: NetResponseV3?.self) { group in
            group.addTask { try await module.fetch(request: net, context: context) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0, min(timeout, 3600)) * 1_000_000_000))
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let response = first else { throw TimedOut() }
            return response
        }
    }

    private static func failure(for host: NetFailureV3, terminal: CallTerminalOutcome?) -> JSHTTPFailure {
        switch host {
        case .cancelled: .cancelled
        case .timedOut: .timedOut
        case .responseTooLarge: .tooLarge
        case .admissionRefused, .foregroundRequired, .budgetExhausted, .queueDeadline, .invalidRequest,
             .redirectRefused, .pacingUnavailable: .refused
        case .network: .network
        }
    }
}
