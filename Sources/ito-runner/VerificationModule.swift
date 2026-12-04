import CoreFoundation
import Foundation

public protocol VerificationModule: Sendable {
    func beginInvocation(context: NetworkOperationContext)
    func finishInvocation(context: NetworkOperationContext)
    func call(request: VerificationRequestV1, context: NetworkOperationContext) async throws -> VerificationValueV1
}

public struct VerificationAckV1: Sendable, Equatable {
    public let status: UInt16
    public let success: Bool
    public init(status: UInt16, success: Bool) { self.status = status; self.success = success }
}

public struct CookieRequirementV1: Sendable, Equatable, CustomDebugStringConvertible {
    public let url: String
    public let name: String
    public init(url: String, name: String) { self.url = url; self.name = name }
    public var debugDescription: String { "CookieRequirementV1(<redacted>)" }
}

public enum VerificationFailureReasonV1: String, Sendable, Codable {
    case challengeUnparseable = "challenge_unparseable"
    case verifyRejected = "verify_rejected"
    case verifyTransportFailed = "verify_transport_failed"
    case cookieMissing = "cookie_missing"
}

public enum VerificationRequestV1: Sendable, Equatable, CustomDebugStringConvertible {
    case status(site: String, scope: String)
    case acquire(site: String, scope: String, observed: String?)
    case solveTurnstile(lease: String, challengeURL: String, siteKey: String, action: String?, cdata: String?)
    case complete(lease: String, ack: VerificationAckV1, requireCookie: CookieRequirementV1)
    case fail(lease: String, reason: VerificationFailureReasonV1)
    public var debugDescription: String { "VerificationRequestV1(<redacted>)" }
}

public enum VerificationValueV1: Sendable, Equatable, CustomDebugStringConvertible {
    case status(generation: String?)
    case verified(generation: String, persisted: Bool?)
    case lease(id: String, expiresInMilliseconds: UInt64)
    case turnstileToken(token: String)
    case released
    public var debugDescription: String { "VerificationValueV1(<redacted>)" }
}

enum VerificationWire {
    static func decodeRequest(_ bytes: [UInt8]) throws -> VerificationRequestV1 {
        let f = try ProtectedSourceWire.requestFields(bytes)
        func string(_ key: String) throws -> String { try ProtectedSourceWire.string(f, key) }
        func keys(_ names: [String]) throws { try ProtectedSourceWire.requireKeys(f, ["v", "op"] + names) }
        func invalid() -> ProtectedSourceError { ProtectedSourceError(code: .invalidRequest) }
        func lease() throws -> String {
            let value = try string("lease")
            guard ProtectedSourceWire.validOpaqueID(value) else { throw ProtectedSourceError(code: .leaseStale) }
            return value
        }
        func siteScope() throws -> (String, String) {
            let site = try string("site"), scope = try string("scope")
            guard ProtectedSourceWire.validSite(site), (1...32).contains(scope.utf8.count),
                  scope.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || [46,95,45].contains($0) }) else { throw invalid() }
            return (site, scope)
        }
        switch try string("op") {
        case "status":
            try keys(["site", "scope"])
            let (site, scope) = try siteScope()
            return .status(site: site, scope: scope)
        case "acquire":
            try keys(["site", "scope", "observed"])
            let (site, scope) = try siteScope()
            let observed = try ProtectedSourceWire.optionalString(f, "observed")
            guard observed.map(ProtectedSourceWire.validOpaqueID) ?? true else { throw invalid() }
            return .acquire(site: site, scope: scope, observed: observed)
        case "solve_turnstile":
            try keys(["lease", "challenge_url", "site_key", "action", "cdata"])
            let url = try string("challenge_url"), key = try string("site_key")
            let action = try ProtectedSourceWire.optionalString(f, "action")
            let cdata = try ProtectedSourceWire.optionalString(f, "cdata")
            let isToken: (UInt8) -> Bool = { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45 }
            guard ProtectedSourceWire.validHTTPSURL(url), (1...128).contains(key.utf8.count), key.utf8.allSatisfy(isToken),
                  action.map({ $0.utf8.count <= 32 && $0.utf8.allSatisfy(isToken) }) ?? true,
                  cdata.map({ $0.utf8.count <= 255 && $0.utf8.allSatisfy(isToken) }) ?? true else { throw invalid() }
            return .solveTurnstile(lease: try lease(), challengeURL: url, siteKey: key, action: action, cdata: cdata)
        case "complete":
            try keys(["lease", "ack", "require_cookie"])
            guard let ack = f["ack"] as? [String: Any], let cookie = f["require_cookie"] as? [String: Any] else { throw invalid() }
            try ProtectedSourceWire.requireKeys(ack, ["status", "success"])
            try ProtectedSourceWire.requireKeys(cookie, ["url", "name"])
            guard let status = ack["status"] as? NSNumber, CFGetTypeID(status) != CFBooleanGetTypeID(),
                  (200...299).contains(status.intValue), status == NSNumber(value: status.intValue),
                  let success = ack["success"] as? NSNumber, CFGetTypeID(success) == CFBooleanGetTypeID(), success.boolValue else { throw invalid() }
            let url = try ProtectedSourceWire.string(cookie, "url"), name = try ProtectedSourceWire.string(cookie, "name")
            guard ProtectedSourceWire.validHTTPSURL(url), CookieQueryWire.validName(name) else { throw invalid() }
            return .complete(lease: try lease(), ack: .init(status: status.uint16Value, success: true), requireCookie: .init(url: url, name: name))
        case "fail":
            try keys(["lease", "reason"])
            guard let reason = VerificationFailureReasonV1(rawValue: try string("reason")) else { throw invalid() }
            return .fail(lease: try lease(), reason: reason)
        default: throw ProtectedSourceError(code: .unsupportedOperation)
        }
    }

    static func encodeSuccess(_ value: VerificationValueV1, request: VerificationRequestV1) throws -> [UInt8] {
        var object: [String: Any]
        func valid(_ id: String) throws {
            guard ProtectedSourceWire.validOpaqueID(id) else { throw ProtectedSourceError(code: .invalidResult) }
        }
        switch (request, value) {
        case (.status, .status(let generation)):
            if let generation { try valid(generation) }
            object = ["kind": "status", "generation": generation as Any? ?? NSNull()]
        case (.acquire, .verified(let generation, nil)):
            try valid(generation); object = ["kind": "verified", "generation": generation]
        case (.complete, .verified(let generation, .some(let persisted))):
            try valid(generation); object = ["kind": "verified", "generation": generation, "persisted": persisted]
        case (.acquire, .lease(let id, let expires)):
            try valid(id)
            guard (1...300000).contains(expires) else { throw ProtectedSourceError(code: .invalidResult) }
            object = ["kind": "lease", "lease": id, "expires_in_ms": expires]
        case (.solveTurnstile, .turnstileToken(let token)):
            guard !token.isEmpty, token.utf8.count <= 4096 else { throw ProtectedSourceError(code: .invalidResult) }
            object = ["kind": "turnstile_token", "token": token]
        case (.fail, .released): object = ["kind": "released"]
        default: throw ProtectedSourceError(code: .invalidResult)
        }
        return try ProtectedSourceWire.encode(["v": 1, "ok": true, "value": object])
    }
}
