import Foundation

/// What the bridge needs from its host to serve a `"v": 2` script request.
struct JSRuntimeHost: Sendable {
    /// Whether the runtime initialised on this device. Read per call.
    var isAvailable: @Sendable () -> Bool = { JSRuntimeExecutor.isAvailable }
    /// The private directory the plugin's `tjs` filesystem API is confined to, if it has one.
    var filesystemRoot: @Sendable () -> URL? = { nil }
    /// Builds the transport for a request that asked for network access; nil when the host has none.
    var transport: @Sendable (JSRuntimeNetworkPolicy) -> (any JSNetworkTransport)? = { _ in nil }
    /// The engine entry point; replaced in tests.
    var execute: @Sendable (JSRuntimeRequest, ScriptCancellation) throws -> JSRuntimeOutput = {
        try JSRuntimeExecutor.run($0, cancellation: $1)
    }
    /// The gate every `"v": 2` evaluation of this host queues on.
    var gate: ScriptEvaluationGate = ProtectedJSRuntimeBridge.gate
    /// The plugin the evaluation runs for (its source id); abandoned evaluations are counted per plugin.
    var owner: String = ""
}

/// The per-request network terms a transport applies to every request of the evaluation.
public struct JSRuntimeNetworkPolicy: Sendable, Equatable {
    public let origin: String?
    public let allowance: AllowanceV3
    public let pacing: PacingV3?
    public let maxRequests: UInt32
}

/// Validates a `"v": 2` script request and maps runtime failures to stable wire codes.
enum ProtectedJSRuntimeBridge {
    /// Separate from the v1 gate: a long, network-bound evaluation must not queue bounded v1 scripts.
    static let gate = ScriptEvaluationGate()

    private struct Request: Decodable {
        struct Net: Decodable {
            let maxRequests: UInt32
            let allowance: AllowanceV3
            let pacing: PacingV3?
            enum CodingKeys: String, CodingKey, CaseIterable {
                case maxRequests = "max_requests", redirect, allowance, pacing
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                try Request.requireKeys(c, required: [.maxRequests], allowed: Set(CodingKeys.allCases))
                maxRequests = try c.decode(UInt32.self, forKey: .maxRequests)
                // `within_site` is the only redirect policy; the host maps it to following inside the site.
                if let redirect = try c.decodeIfPresent(String.self, forKey: .redirect), redirect != "within_site" {
                    throw ProtectedSourceError(code: .invalidRequest)
                }
                allowance = try c.decodeIfPresent(AllowanceWire.self, forKey: .allowance)?.value
                    ?? AllowanceV3(transmissions: 1, rateLimitRetries: 0, challengeRecoveries: 0)
                pacing = try c.decodeIfPresent(PacingWire.self, forKey: .pacing)?.value
            }
        }
        struct AllowanceWire: Decodable {
            let value: AllowanceV3
            enum CodingKeys: String, CodingKey, CaseIterable {
                case transmissions, rateLimitRetries = "rate_limit_retries", challengeRecoveries = "challenge_recoveries"
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                try Request.requireKeys(c, required: Set(CodingKeys.allCases), allowed: Set(CodingKeys.allCases))
                value = AllowanceV3(
                    transmissions: try c.decode(UInt8.self, forKey: .transmissions),
                    rateLimitRetries: try c.decode(UInt8.self, forKey: .rateLimitRetries),
                    challengeRecoveries: try c.decode(UInt8.self, forKey: .challengeRecoveries))
            }
        }
        struct PacingWire: Decodable {
            let value: PacingV3
            enum CodingKeys: String, CodingKey, CaseIterable {
                case permits, windowMs = "window_ms", minGapMs = "min_gap_ms", jitterMs = "jitter_ms",
                     maxQueueWaitMs = "max_queue_wait_ms"
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                try Request.requireKeys(c, required: Set(CodingKeys.allCases), allowed: Set(CodingKeys.allCases))
                value = PacingV3(
                    permits: try c.decode(UInt32.self, forKey: .permits),
                    windowMs: try c.decode(UInt32.self, forKey: .windowMs),
                    minGapMs: try c.decode(UInt32.self, forKey: .minGapMs),
                    jitterMs: try c.decode(UInt32.self, forKey: .jitterMs),
                    maxQueueWaitMs: try c.decode(UInt32.self, forKey: .maxQueueWaitMs))
            }
        }

        let kind: JSScriptKind
        let source: String
        let origin: String?
        let timeoutMS: UInt32
        let cpuMS: UInt32?
        let heapBytes: UInt64?
        let maxOutputBytes: UInt32
        let net: Net?
        let modules: [String: String]

        enum CodingKeys: String, CodingKey, CaseIterable {
            case version = "v", kind, source, origin, timeoutMS = "timeout_ms", cpuMS = "cpu_ms",
                 heapBytes = "heap_bytes", maxOutputBytes = "max_output_bytes", net, modules
        }

        static func requireKeys<K: CodingKey>(
            _ container: KeyedDecodingContainer<K>, required: Set<K>, allowed: Set<K>
        ) throws where K: Hashable {
            let present = Set(container.allKeys)
            guard required.isSubset(of: present), present.isSubset(of: allowed) else {
                throw ProtectedSourceError(code: .invalidRequest)
            }
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try Self.requireKeys(
                c, required: [.version, .kind, .source, .timeoutMS, .maxOutputBytes], allowed: Set(CodingKeys.allCases))
            guard let kind = JSScriptKind(rawValue: try c.decode(String.self, forKey: .kind)) else {
                throw ProtectedSourceError(code: .invalidRequest)
            }
            self.kind = kind
            source = try c.decode(String.self, forKey: .source)
            origin = try c.decodeIfPresent(String.self, forKey: .origin)
            timeoutMS = try c.decode(UInt32.self, forKey: .timeoutMS)
            cpuMS = try c.decodeIfPresent(UInt32.self, forKey: .cpuMS)
            heapBytes = try c.decodeIfPresent(UInt64.self, forKey: .heapBytes)
            maxOutputBytes = try c.decode(UInt32.self, forKey: .maxOutputBytes)
            net = try c.decodeIfPresent(Net.self, forKey: .net)
            modules = try c.decodeIfPresent([String: String].self, forKey: .modules) ?? [:]
        }
    }

    /// `bytes` is a request whose `v` is 2. Every failure, including a malformed request, answers as a v2 failure.
    static func evaluate(_ bytes: [UInt8], cancellation: ScriptCancellation, host: JSRuntimeHost) throws -> [UInt8] {
        do {
            return try evaluateChecked(bytes, cancellation: cancellation, host: host)
        } catch let error as ProtectedSourceError {
            return try ProtectedSourceWire.encodeFailure(error, version: 2)
        }
    }

    private static func evaluateChecked(
        _ bytes: [UInt8], cancellation: ScriptCancellation, host: JSRuntimeHost
    ) throws -> [UInt8] {
        // `Decodable` ignores keys it has no case for, so the exact key sets are checked on the raw object.
        guard let raw = try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
              hasKnownShape(raw) else { throw ProtectedSourceError(code: .invalidRequest) }
        let request: Request
        do { request = try JSONDecoder().decode(Request.self, from: Data(bytes)) }
        catch let error as ProtectedSourceError { throw error }
        catch { throw ProtectedSourceError(code: .invalidRequest) }
        guard request.source.utf8.count <= ProtectedSourceWire.maximumSourceBytes,
              request.modules.values.reduce(request.source.utf8.count, { $0 + $1.utf8.count })
                  <= ProtectedSourceWire.maximumRequestBytes else {
            throw ProtectedSourceError(code: .sourceLimit)
        }
        guard host.isAvailable() else { throw ProtectedSourceError(code: .capabilityUnavailable) }

        let defaults = JSRuntimeLimits()
        let limits = JSRuntimeLimits(
            wallMilliseconds: request.timeoutMS, cpuMilliseconds: request.cpuMS ?? defaults.cpuMilliseconds,
            heapBytes: request.heapBytes ?? defaults.heapBytes, maxOutputBytes: request.maxOutputBytes)
        guard limits.isValid else { throw ProtectedSourceError(code: .invalidRequest) }

        var network: JSRuntimeNetwork?
        // A budget of zero admits no request: the same as sending no `net` at all.
        if let net = request.net, net.maxRequests > 0 {
            guard JSRuntimeLimits.requestRange.contains(net.maxRequests) else {
                throw ProtectedSourceError(code: .invalidRequest)
            }
            let policy = JSRuntimeNetworkPolicy(
                origin: request.origin, allowance: net.allowance, pacing: net.pacing, maxRequests: net.maxRequests)
            guard let transport = host.transport(policy) else {
                throw ProtectedSourceError(code: .capabilityUnavailable)
            }
            network = JSRuntimeNetwork(maxRequests: net.maxRequests, transport: transport)
        }
        var runtimeRequest = JSRuntimeRequest(
            kind: request.kind, source: request.source, origin: request.origin, limits: limits,
            modules: request.modules, network: network, filesystemRoot: host.filesystemRoot())
        runtimeRequest.owner = host.owner

        return try host.gate.withPermit(cancellation: cancellation) {
            do {
                let output = try host.execute(runtimeRequest, cancellation)
                return try ProtectedSourceWire.encode([
                    "v": 2, "ok": true,
                    "value": [
                        "kind": "script_result", "text": output.text,
                        "stats": [
                            "wall_ms": output.wallMilliseconds, "cpu_ms": output.cpuMilliseconds,
                            "requests": output.requests
                        ]
                    ]
                ])
            } catch let failure as JSRuntimeFailure {
                return try ProtectedSourceWire.encodeFailure(
                    ProtectedSourceError(code: code(failure)), version: 2)
            }
        }
    }

    /// The exact key sets, on the raw object: `Decodable` ignores keys it has no case for. JSON null stands for
    /// "absent" on every optional member, which is how ito-rs sends `net: null` and `pacing: null`.
    private static func hasKnownShape(_ raw: [String: Any]) -> Bool {
        let required: Set<String> = ["v", "kind", "source", "timeout_ms", "max_output_bytes"]
        let allowed = required.union(["origin", "cpu_ms", "heap_bytes", "net", "modules"])
        let keys = Set(raw.keys)
        guard required.isSubset(of: keys), keys.isSubset(of: allowed) else { return false }
        if let net = raw["net"], !(net is NSNull) {
            guard let net = net as? [String: Any] else { return false }
            let netKeys = Set(net.keys)
            guard netKeys.contains("max_requests"),
                  netKeys.isSubset(of: ["max_requests", "redirect", "allowance", "pacing"]) else { return false }
            if let allowance = net["allowance"], !(allowance is NSNull) {
                guard let allowance = allowance as? [String: Any],
                      Set(allowance.keys) == ["transmissions", "rate_limit_retries", "challenge_recoveries"] else { return false }
            }
            if let pacing = net["pacing"], !(pacing is NSNull) {
                guard let pacing = pacing as? [String: Any],
                      Set(pacing.keys) == ["permits", "window_ms", "min_gap_ms", "jitter_ms", "max_queue_wait_ms"] else { return false }
            }
        }
        return true
    }

    static func code(_ failure: JSRuntimeFailure) -> ProtectedSourceErrorCode {
        switch failure {
        case .invalidRequest: .invalidRequest
        case .unavailable: .capabilityUnavailable
        case .capacityExceeded: .capacityExceeded
        case .syntax: .scriptSyntax
        case .exception: .scriptException
        case .timedOut: .deadlineExceeded
        case .cpuLimit: .cpuLimit
        case .cancelled: .cancelled
        case .heapLimit: .heapLimit
        case .stackLimit: .stackLimit
        case .outputLimit: .outputLimit
        case .nonString: .invalidResult
        case .unsettled: .unsettled
        case .moduleLoadFailed: .moduleLoadFailed
        case .requestLimit: .requestLimit
        case .networkRefused: .networkRefused
        }
    }
}
