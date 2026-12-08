import Foundation

/// Fixed diagnostics only. No plugin text, identifiers, URLs or payloads are retained.
public enum EnvelopeViolation: String, Error, Sendable, Equatable {
    case signature, malformedJSON, unsupportedVersion, requestTooLarge, responseTooLarge
    case count, identifier, duplicateID, unexpectedID, invalidValue, unsafeURL, pluginReported
    /// An unknown alternative where interpreting it permissively could change security or what is
    /// sent: an unknown host step, callback target or credential kind. Rejected, never guessed.
    case unsupported
}

public enum EnvelopeLimits {
    public static let bytes = 2 * 1024 * 1024
    public static let pullBytes = 8 * 1024 * 1024
    public static let identifierBytes = 256
    public static let events = 64
    public static let entries = 200
    public static let chapters = 20_000
    public static let categories = 256
    public static let actions = 12
    public static let inputs = 8
    /// Options of a page filter.
    public static let options = 64
    /// Options of an action's choice or multi-select input.
    public static let actionOptions = 256
    public static let tokenBytes = 4 * 1024
    /// A credential value or an OAuth callback URL.
    public static let secretBytes = 16 * 1024
    public static let transferURLBytes = 8 * 1024
    /// Request headers of one host step, names and values together.
    public static let headerBytes = 16 * 1024
    public static let multipartFields = 16
    /// Multipart control fields of one upload, names and values together.
    public static let multipartBytes = 64 * 1024
    /// A decoded `HttpReceipt.body_utf8`.
    public static let receiptBytes = 64 * 1024
    /// The host's ceiling for one picked, downloaded or uploaded file. A larger request is lowered
    /// to it; the effective limit is the smaller of the two.
    public static let fileBytes: UInt64 = 2 * 1024 * 1024 * 1024
    /// Native host steps one action invocation may take.
    public static let hostSteps: UInt32 = 8
    public static let accountSettings = 8
    public static let sections = 16
    public static let rows = 200
    public static let badges = 4
    public static let parameters = 16
    public static let navigationDepth = 6
}

/// Validation shared by the 1.9 JSON envelopes. Wire types use explicit coding keys: dictionary
/// keys in params, filters and inputs are opaque and must never undergo snake-case conversion.
public enum EnvelopeValidation {
    public static func identifier(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= EnvelopeLimits.identifierBytes else {
            throw EnvelopeViolation.identifier
        }
    }

    static func version(_ value: UInt32) throws {
        guard value == 1 else { throw EnvelopeViolation.unsupportedVersion }
    }

    static func count(_ count: Int, _ maximum: Int) throws {
        guard count <= maximum else { throw EnvelopeViolation.count }
    }

    static func unique<S: Sequence>(_ values: S) throws where S.Element: Hashable {
        var seen = Set<S.Element>()
        for value in values where !seen.insert(value).inserted { throw EnvelopeViolation.duplicateID }
    }

    static func parameters(_ values: [String: String]) throws {
        try count(values.count, EnvelopeLimits.parameters)
        for (key, value) in values {
            try identifier(key)
            guard value.utf8.count <= 256 else { throw EnvelopeViolation.identifier }
        }
    }

    static func truncated(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 1)) + "…"
    }

    static func code(_ value: String?) throws {
        guard let value else { return }
        guard !value.isEmpty, value.utf8.count <= 64, value.utf8.allSatisfy({
            (97...122).contains($0) || (48...57).contains($0) || "_.-".utf8.contains($0)
        }) else { throw EnvelopeViolation.invalidValue }
    }

    static func externalURL(_ value: String) throws {
        guard value.utf8.count <= 2048, let url = URLComponents(string: value),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { throw EnvelopeViolation.unsafeURL }
    }
}
