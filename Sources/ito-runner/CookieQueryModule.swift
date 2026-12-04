import Foundation

public protocol CookieQueryModule: Sendable {
    func beginInvocation(context: NetworkOperationContext)
    func finishInvocation(context: NetworkOperationContext)
    func contains(url: String, name: String, context: NetworkOperationContext) async throws -> Bool
}

enum CookieQueryWire {
    static func decodeRequest(_ bytes: [UInt8]) throws -> (url: String, name: String) {
        let fields = try ProtectedSourceWire.requestFields(bytes)
        guard try ProtectedSourceWire.string(fields, "op") == "contains" else {
            throw ProtectedSourceError(code: .unsupportedOperation)
        }
        try ProtectedSourceWire.requireKeys(fields, ["v", "op", "url", "name"])
        let url = try ProtectedSourceWire.string(fields, "url")
        let name = try ProtectedSourceWire.string(fields, "name")
        guard ProtectedSourceWire.validHTTPSURL(url), validName(name) else {
            throw ProtectedSourceError(code: .invalidRequest)
        }
        return (url, name)
    }

    static func validName(_ name: String) -> Bool {
        (1...128).contains(name.utf8.count) && name.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || "!#$%&'*+-.^_`|~".utf8.contains($0)
        }
    }

    static func encodeSuccess(_ present: Bool) throws -> [UInt8] {
        try ProtectedSourceWire.encode(["v": 1, "ok": true,
            "value": ["kind": "cookie_presence", "present": present]])
    }
}
