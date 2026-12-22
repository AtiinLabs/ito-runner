import CoreFoundation
import Foundation

/// Strict UTF-8 JSON framing used by protected-source v1 imports.
enum ProtectedSourceWire {
    static let maximumRequestBytes = 4 * 1024 * 1024
    static let maximumSourceBytes = 512 * 1024
    static let maximumResponseBytes = 512 * 1024
    static let maximumPayloadBytes = 8 * 1024

    static func validateUniqueJSONKeys(_ bytes: [UInt8]) throws {
        var scanner = DuplicateKeyScanner(bytes)
        guard scanner.hasNoDuplicateObjectKeys() else { throw invalid() }
    }

    static func decodeRequest(_ bytes: [UInt8]) throws -> ProtectedRequestV1 {
        guard !bytes.isEmpty, bytes.count <= maximumRequestBytes,
              String(bytes: bytes, encoding: .utf8) != nil else { throw invalid() }
        try validateUniqueJSONKeys(bytes)
        let object: Any
        do { object = try JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed]) }
        catch { throw invalid() }
        guard let fields = object as? [String: Any] else { throw invalid() }
        guard let version = fields["v"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID() else { throw invalid() }
        guard version == NSNumber(value: 1) else {
            throw ProtectedSourceError(code: .unsupportedVersion)
        }
        guard let operation = fields["op"] as? String else { throw invalid() }
        switch operation {
        case "capabilities":
            try requireKeys(fields, ["v", "op"])
            return .capabilities
        case "acquire":
            try requireKeys(fields, ["v", "op", "site", "resource"])
            return .acquire(site: try string(fields, "site"), resource: try string(fields, "resource"))
        case "commit":
            try requireKeys(fields, ["v", "op", "lease", "candidate"])
            guard let candidate = fields["candidate"] as? [String: Any] else { throw invalid() }
            try requireKeys(candidate, ["build_id", "build_order", "payload_b64"])
            let protectedCandidate = ProtectedCandidateV1(
                buildID: try string(candidate, "build_id"),
                buildOrder: try optionalString(candidate, "build_order"),
                payloadBase64: try string(candidate, "payload_b64"))
            guard validBuildID(protectedCandidate.buildID),
                  validBuildOrder(protectedCandidate.buildOrder),
                  validPayload(protectedCandidate.payloadBase64) else {
                throw ProtectedSourceError(code: .candidateInvalid)
            }
            let lease = try string(fields, "lease")
            guard validOpaqueID(lease) else { throw ProtectedSourceError(code: .leaseStale) }
            return .commit(lease: lease, candidate: protectedCandidate)
        case "fail":
            try requireKeys(fields, ["v", "op", "lease", "reason"])
            guard let raw = fields["reason"] as? String,
                  let reason = ProtectedFailureReasonV1(rawValue: raw) else { throw invalid() }
            let lease = try string(fields, "lease")
            guard validOpaqueID(lease) else { throw ProtectedSourceError(code: .leaseStale) }
            return .fail(lease: lease, reason: reason)
        case "invalidate":
            guard let raw = fields["reason"] as? String,
                  let reason = ProtectedInvalidationReasonV1(rawValue: raw) else { throw invalid() }
            switch reason {
            case .rejected:
                try requireKeys(fields, ["v", "op", "site", "resource", "generation", "reason"])
                let generation = try string(fields, "generation")
                guard validOpaqueID(generation) else { throw invalid() }
                return .invalidate(site: try string(fields, "site"), resource: try string(fields, "resource"),
                    generation: generation, reason: reason, buildID: nil, buildOrder: nil)
            case .newBuild:
                try requireKeys(fields, ["v", "op", "site", "resource", "generation", "reason", "build_id", "build_order"])
                let generation = try string(fields, "generation")
                guard validOpaqueID(generation), let order = fields["build_order"] as? String else { throw invalid() }
                let buildID = try string(fields, "build_id")
                guard validBuildID(buildID), validBuildOrder(order) else { throw invalid() }
                return .invalidate(site: try string(fields, "site"), resource: try string(fields, "resource"),
                    generation: generation, reason: reason, buildID: buildID, buildOrder: order)
            }
        default:
            throw ProtectedSourceError(code: .unsupportedOperation)
        }
    }

    private static func validBuildID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy { (32...126).contains($0) }
    }

    static func validOpaqueID(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validBuildOrder(_ value: String?) -> Bool {
        guard let value else { return true }
        let bytes = Array(value.utf8)
        return !bytes.isEmpty && bytes.count <= 64 && bytes.count.isMultiple(of: 2)
            && bytes.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            && (bytes.count == 2 || !value.hasPrefix("00"))
    }

    private static func validPayload(_ value: String) -> Bool {
        guard value.utf8.count <= ((maximumPayloadBytes + 2) / 3) * 4,
              let decoded = Data(base64Encoded: value),
              decoded.count <= maximumPayloadBytes else { return false }
        return decoded.base64EncodedString() == value
    }

    static func encodeSuccess(_ value: ProtectedValueV1) throws -> [UInt8] {
        let valueObject: [String: Any]
        switch value {
        case .capabilities(let features):
            valueObject = ["kind": "capabilities", "features": features.map(\.rawValue)]
        case .ready(let snapshot):
            valueObject = ["kind": "ready", "snapshot": snapshotObject(snapshot)]
        case .lease(let id, let expires):
            valueObject = ["kind": "lease", "lease": id, "expires_in_ms": expires]
        case .released:
            valueObject = ["kind": "released"]
        case .invalidated(let changed):
            valueObject = ["kind": "invalidated", "changed": changed]
        }
        return try encode(["v": 1, "ok": true, "value": valueObject])
    }

    static func encodeFailure(_ error: ProtectedSourceError, version: Int = 1) throws -> [UInt8] {
        var errorObject: [String: Any] = ["code": error.code.rawValue]
        if (error.code == .cacheCooldown || error.code == .verificationCooldown), let retry = error.retryAfterMilliseconds {
            errorObject["retry_after_ms"] = retry
        }
        return try encode(["v": version, "ok": false, "error": errorObject])
    }

    private static func snapshotObject(_ snapshot: ProtectedSnapshotV1) -> [String: Any] {
        ["generation": snapshot.generation, "build_id": snapshot.buildID,
         "build_order": snapshot.buildOrder as Any? ?? NSNull(),
         "payload_b64": snapshot.payloadBase64, "expires_in_ms": snapshot.expiresInMilliseconds]
    }

    static func encode(_ object: [String: Any]) throws -> [UInt8] {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard data.count <= maximumResponseBytes else { throw ProtectedSourceError(code: .invalidResult) }
        return Array(data)
    }

    static func requireKeys(_ fields: [String: Any], _ expected: Set<String>) throws {
        guard Set(fields.keys) == expected else { throw invalid() }
    }
    static func requireKeys(_ fields: [String: Any], _ expected: [String]) throws {
        try requireKeys(fields, Set(expected))
    }
    static func string(_ fields: [String: Any], _ key: String) throws -> String {
        guard let value = fields[key] as? String else { throw invalid() }
        return value
    }
    static func optionalString(_ fields: [String: Any], _ key: String) throws -> String? {
        guard let value = fields[key] else { throw invalid() }
        if value is NSNull { return nil }
        guard let string = value as? String else { throw invalid() }
        return string
    }
    static func requestFields(_ bytes: [UInt8]) throws -> [String: Any] {
        guard !bytes.isEmpty, bytes.count <= maximumRequestBytes,
              String(bytes: bytes, encoding: .utf8) != nil else { throw invalid() }
        try validateUniqueJSONKeys(bytes)
        guard let fields = try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
              let version = fields["v"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID() else { throw invalid() }
        guard version == NSNumber(value: 1) else { throw ProtectedSourceError(code: .unsupportedVersion) }
        return fields
    }

    /// Byte-level port of the SDK's `cookies::validate_url`. It must not depend on `URL` parsing,
    /// which differs between OS versions.
    static func validHTTPSURL(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        let prefix = Array("https://".utf8)
        guard bytes.count > prefix.count, bytes.starts(with: prefix) else { return false }
        if bytes.contains(where: { $0 <= 0x20 || $0 == 0x7f || $0 == 0x5c }) { return false }
        let rest = bytes[prefix.count...]
        let authority = Array(rest.prefix { $0 != 0x2f && $0 != 0x3f && $0 != 0x23 })
        guard !authority.isEmpty, !authority.contains(0x40), authority.allSatisfy({ $0 < 0x80 }) else { return false }
        let host: [UInt8]
        let port: [UInt8]?
        if authority[0] == 0x5b {
            guard let close = authority.firstIndex(of: 0x5d) else { return false }
            host = Array(authority[1..<close])
            let suffix = authority[(close + 1)...]
            if suffix.isEmpty { port = nil } else {
                guard suffix.first == 0x3a else { return false }
                port = Array(suffix.dropFirst())
            }
            var address = in6_addr()
            guard let text = String(bytes: host, encoding: .ascii),
                  inet_pton(AF_INET6, text, &address) == 1 else { return false }
        } else {
            if let colon = authority.firstIndex(of: 0x3a) {
                host = Array(authority[..<colon])
                port = Array(authority[(colon + 1)...])
            } else {
                host = authority
                port = nil
            }
            guard host.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5a)
                || ($0 >= 0x61 && $0 <= 0x7a) || $0 == 0x2e || $0 == 0x2d }) else { return false }
        }
        guard !host.isEmpty else { return false }
        if let port {
            guard !port.isEmpty, port.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                  let number = Int(String(decoding: port, as: UTF8.self)), number <= 65535 else { return false }
        }
        return true
    }

    /// A bare https origin: the SDK's `validate_site` plus `validate_url`.
    static func validSite(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        let prefix = Array("https://".utf8)
        guard validHTTPSURL(value), bytes.starts(with: prefix) else { return false }
        let authority = bytes[prefix.count...]
        guard !authority.contains(where: { [0x40, 0x3f, 0x23, 0x5c].contains($0) }) else { return false }
        guard let slash = authority.firstIndex(of: 0x2f) else { return true }
        return authority[slash...].count == 1
    }
    private static func invalid() -> ProtectedSourceError { ProtectedSourceError(code: .invalidRequest) }
}

private struct DuplicateKeyScanner {
    private let bytes: [UInt8]
    private var index = 0
    private var valid = true
    private var depth = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func hasNoDuplicateObjectKeys() -> Bool {
        skipWhitespace()
        parseValue()
        skipWhitespace()
        return valid && index == bytes.count
    }

    private mutating func parseValue() {
        guard depth < 16 else { valid = false; return }
        depth += 1
        defer { depth -= 1 }
        skipWhitespace()
        guard index < bytes.count else { valid = false; return }
        switch bytes[index] {
        case 123: parseObject()
        case 91: parseArray()
        case 34: _ = parseString()
        default: parseScalar()
        }
    }

    private mutating func parseObject() {
        index += 1
        skipWhitespace()
        if consume(125) { return }
        var keys = Set<String>()
        while valid {
            skipWhitespace()
            guard let key = parseString(), keys.insert(key).inserted else { valid = false; return }
            skipWhitespace()
            guard consume(58) else { valid = false; return }
            parseValue()
            skipWhitespace()
            if consume(125) { return }
            guard consume(44) else { valid = false; return }
        }
    }

    private mutating func parseArray() {
        index += 1
        skipWhitespace()
        if consume(93) { return }
        while valid {
            parseValue()
            skipWhitespace()
            if consume(93) { return }
            guard consume(44) else { valid = false; return }
        }
    }

    private mutating func parseString() -> String? {
        guard consume(34) else { valid = false; return nil }
        let start = index - 1
        var escaped = false
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if escaped { escaped = false; continue }
            if byte == 92 { escaped = true; continue }
            if byte == 34 {
                let json = Data([91] + bytes[start..<index] + [93])
                guard let values = try? JSONSerialization.jsonObject(with: json, options: [.fragmentsAllowed]) as? [String],
                      let value = values.first else { valid = false; return nil }
                return value
            }
        }
        valid = false
        return nil
    }

    private mutating func parseScalar() {
        let start = index
        while index < bytes.count, ![44, 93, 125, 32, 9, 10, 13].contains(bytes[index]) { index += 1 }
        if index == start { valid = false }
    }
    private mutating func skipWhitespace() {
        while index < bytes.count, [32, 9, 10, 13].contains(bytes[index]) { index += 1 }
    }
    private mutating func consume(_ byte: UInt8) -> Bool {
        guard index < bytes.count, bytes[index] == byte else { return false }
        index += 1
        return true
    }
}
