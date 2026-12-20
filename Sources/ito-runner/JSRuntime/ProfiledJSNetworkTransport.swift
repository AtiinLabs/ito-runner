import Foundation

private struct SharedBridge: @unchecked Sendable { let value: WasmBridge }

extension WasmBridge {
    /// The `"v": 2` host: availability, filesystem directory and the profiled-fetch transport of this bridge.
    func jsRuntimeHost(token: CallToken) -> JSRuntimeHost {
        var host = JSRuntimeHost()
        host.isAvailable = jsRuntimeAvailable
        host.filesystemRoot = jsRuntimeFilesystemRoot
        host.gate = jsRuntimeGate
        // The runner serialises plugin calls; the script thread only reads the bridge while that call is
        // blocked in `eval_v1`, so sharing it across the evaluation thread is safe.
        let shared = SharedBridge(value: self)
        host.transport = { policy in
            if let override = shared.value.jsRuntimeTransportOverride { return override(policy) }
            guard shared.value.profiledNetModule != nil else { return nil }
            return ProfiledJSNetworkTransport(bridge: shared.value, policy: policy)
        }
        return host
    }
}

/// Routes script HTTP through the runner's profiled fetch (`net_v3`) of the calling plugin's call, so
/// admission, per-source cookies, pacing, redirect policy and allowance accounting all apply, and a
/// policy refusal is recorded on the call token.
///
/// Every request blocks one background thread in `fetchProfiled`; the runner's own host-call watchdog bounds
/// it. Cancelling the evaluation cancels the plugin call's token, which ends those waits; a request
/// cancelled on its own (an `AbortController`) finishes in the background and its answer is dropped.
final class ProfiledJSNetworkTransport: JSNetworkTransport, @unchecked Sendable {
    private let bridge: WasmBridge
    private let policy: JSRuntimeNetworkPolicy
    private let supportsProfiles: Bool

    /// Headers the host's request profile owns; a script cannot set them.
    static let forbiddenRequestHeaders: Set<String> = [
        "cookie", "cookie2", "host", "origin", "user-agent", "connection", "content-length", "referer"
    ]

    init(bridge: WasmBridge, policy: JSRuntimeNetworkPolicy) {
        self.bridge = bridge
        self.policy = policy
        supportsProfiles = (bridge.profiledNetModule as? any ProfiledNetCapabilities)?.supportsRequestProfiles == true
    }

    func perform(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        guard let method = Optional(request.method.uppercased()), !method.isEmpty else { throw JSHTTPFailure.refused }
        var headers: [String: String] = [:]
        for (name, value) in request.headers {
            let lower = name.lowercased()
            guard !Self.forbiddenRequestHeaders.contains(lower), !lower.hasPrefix("sec-"), !lower.hasPrefix("proxy-") else { continue }
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }
        let redirect: RedirectModeV3 = request.redirect == .follow ? .followWithinSite : .refuse
        let policy = RequestPolicyV3(
            fetchKind: supportsProfiles ? (request.kind == .script ? .script : .xhr) : .none,
            initiator: supportsProfiles ? self.policy.origin.flatMap { ProtectedSourceWire.validHTTPSURL($0) ? $0 : nil } : nil,
            redirect: redirect, maxRedirects: request.redirect == .follow ? 5 : 0,
            pacing: self.policy.pacing, allowance: self.policy.allowance)
        let net = NetRequestV3(
            request: NetRequest(url: request.url, method: method, headers: headers, body: request.body.map { [UInt8]($0) }),
            policy: policy)

        // The runner serialises plugin calls; see `jsRuntimeHost`.
        nonisolated(unsafe) let bridge = self.bridge
        let response: NetResponseV3 = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: bridge.fetchProfiled(net))
            }
        }
        try Task.checkCancellation()
        if let failure = response.failure {
            switch failure {
            case .cancelled: throw JSHTTPFailure.cancelled
            case .timedOut: throw JSHTTPFailure.timedOut
            case .responseTooLarge: throw JSHTTPFailure.tooLarge
            case .admissionRefused, .foregroundRequired, .budgetExhausted, .queueDeadline, .invalidRequest,
                 .redirectRefused, .pacingUnavailable:
                throw JSHTTPFailure.refused
            case .network: throw JSHTTPFailure.network
            }
        }
        // The script never learns cookies: the host's jar is its own business (`cookie_query_v1`).
        let pairs = response.headers.filter { $0.key.lowercased() != "set-cookie" && $0.key.lowercased() != "set-cookie2" }
            .map { (name: $0.key, value: $0.value) }
        return JSHTTPResponse(status: Int(response.status), finalURL: response.finalURL, headers: pairs, body: Data(response.body))
    }
}
