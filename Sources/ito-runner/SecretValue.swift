import Foundation

/// A credential, token, URL, header value or other secret-bearing string carried by an action
/// envelope. It encodes as a plain JSON string. Every textual and reflective description is
/// redacted; read the value only with `exposeSecret()` at the point that needs it.
public struct SecretValue: Codable, Sendable, Equatable, RedactedWireValue {
    private let value: String

    public init(_ value: String) { self.value = value }

    public func exposeSecret() -> String { value }

    public init(from decoder: Decoder) throws {
        value = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// Wire values that can carry user content or secrets. `print`, string interpolation,
/// `String(reflecting:)`, `dump` and logging all see only the type name. Nested values are not
/// reachable through reflection, so redaction is transitive.
public protocol RedactedWireValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}

extension RedactedWireValue {
    public var description: String { "\(Self.self)([REDACTED])" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

extension ActionRequest: RedactedWireValue {}
extension ActionContinuation: RedactedWireValue {}
extension InputValue: RedactedWireValue {}
extension ActionFile: RedactedWireValue {}
extension ActionResult: RedactedWireValue {}
extension ActionOutcome: RedactedWireValue {}
extension HostStep: RedactedWireValue {}
extension HostStepResult: RedactedWireValue {}
extension ServerRequest: RedactedWireValue {}
extension MultipartField: RedactedWireValue {}
extension MultipartFile: RedactedWireValue {}
extension HttpReceipt: RedactedWireValue {}
extension OAuthRequest: RedactedWireValue {}
extension CallbackTarget: RedactedWireValue {}
