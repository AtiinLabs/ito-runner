import Foundation
import Testing
@testable import ito_runner

private final class ProtectedCancellationCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var observerValue = 0
    private var waitValue = 0
    func observed() { lock.withLock { observerValue += 1 } }
    func waited() { lock.withLock { waitValue += 1 } }
    var values: (Int, Int) { lock.withLock { (observerValue, waitValue) } }
}

@Suite("Protected-source v1 bridge")
struct ProtectedSourceBridgeTests {
    @Test func registersOnlyTheFrozenVersionOneImports() {
        #expect(ItoRunner.supportedImports["ito:core/script"] == ["eval_v1", "read_v1"])
        #expect(ItoRunner.supportedImports["ito:core/protected"] == ["call_v1", "read_v1"])
        #expect(ItoRunner.supportedImports["ito:core/net"]?.isSuperset(of: ["fetch_v3", "fetch_batch_v3", "fetch_read"]) == true)
    }

    @Test func decodesCapabilitiesAndRejectsDuplicateOrUnknownFields() throws {
        #expect(try ProtectedSourceWire.decodeRequest(Array(#"{"v":1,"op":"capabilities"}"#.utf8)) == .capabilities)
        #expect(throws: ProtectedSourceError.self) {
            try ProtectedSourceWire.decodeRequest(Array(#"{"v":1,"v":1,"op":"capabilities"}"#.utf8))
        }
        #expect(throws: ProtectedSourceError.self) {
            try ProtectedSourceWire.decodeRequest(Array(#"{"v":1,"op":"capabilities","extra":true}"#.utf8))
        }
        #expect(throws: ProtectedSourceError.self) {
            try ProtectedSourceWire.decodeRequest(Array(#"{"v":1,"op":"acquire","site":"https://comix.to","resource":"x","resource":"y"}"#.utf8))
        }
    }

    @Test func preservesCooldownRetryOnlyOnCacheCooldown() throws {
        let retry = try ProtectedSourceWire.encodeFailure(
            ProtectedSourceError(code: .cacheCooldown, retryAfterMilliseconds: 42_000))
        let object = try #require(JSONSerialization.jsonObject(with: Data(retry)) as? [String: Any])
        let failure = try #require(object["error"] as? [String: Any])
        #expect(failure["code"] as? String == "cache_cooldown")
        #expect(failure["retry_after_ms"] as? Int == 42_000)

        let noRetry = try ProtectedSourceWire.encodeFailure(
            ProtectedSourceError(code: .invalidRequest, retryAfterMilliseconds: 42_000))
        let noRetryObject = try #require(JSONSerialization.jsonObject(with: Data(noRetry)) as? [String: Any])
        let noRetryFailure = try #require(noRetryObject["error"] as? [String: Any])
        #expect(noRetryFailure["retry_after_ms"] == nil)
    }

    @Test func cancellationRevokesIndependentObserversWithoutReplacingHostWait() {
        let token = CallToken(context: .test)
        let counts = ProtectedCancellationCounts()
        let observer = token.addCancellationObserver { counts.observed() }
        token.setCancelAction { counts.waited() }
        token.cancel()
        token.removeCancellationObserver(observer)
        #expect(counts.values.0 == 1)
        #expect(counts.values.1 == 1)
    }
}
