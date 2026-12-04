import Foundation
import Testing
@testable import ito_runner

private let opaqueID = "0123456789abcdef0123456789abcdef"

private func decodeErrorCode(_ text: String) -> ProtectedSourceErrorCode? {
    do {
        _ = try ProtectedSourceWire.decodeRequest(Array(text.utf8))
        return nil
    } catch let error as ProtectedSourceError {
        return error.code
    } catch {
        return nil
    }
}

@Suite("Protected-source wire identifier validation")
struct ProtectedSourceWireValidationTests {
    @Test func failRejectsMalformedLeaseAsStale() {
        #expect(decodeErrorCode(#"{"v":1,"op":"fail","lease":"ABC","reason":"script_failed"}"#) == .leaseStale)
        #expect(decodeErrorCode(#"{"v":1,"op":"fail","lease":"\#(opaqueID.uppercased())","reason":"script_failed"}"#) == .leaseStale)
        #expect(decodeErrorCode(#"{"v":1,"op":"fail","lease":"\#(opaqueID)","reason":"script_failed"}"#) == nil)
    }

    @Test func rejectedInvalidationRequiresOpaqueGeneration() {
        let base = #""op":"invalidate","site":"https://comix.to","resource":"x","reason":"rejected""#
        #expect(decodeErrorCode("{\"v\":1,\(base),\"generation\":\"not-hex\"}") == .invalidRequest)
        #expect(decodeErrorCode("{\"v\":1,\(base),\"generation\":\"\(opaqueID)\"}") == nil)
    }

    @Test func newBuildRequiresValidBuildIdentityAndCanonicalOrder() {
        let base = #""op":"invalidate","site":"https://comix.to","resource":"x","reason":"new_build","generation":"\#(opaqueID)""#
        #expect(decodeErrorCode("{\"v\":1,\(base),\"build_id\":\"abc123\",\"build_order\":\"0123abcd\"}") == nil)
        // A leading zero byte is not canonical.
        #expect(decodeErrorCode("{\"v\":1,\(base),\"build_id\":\"abc123\",\"build_order\":\"00ff\"}") == .invalidRequest)
        // Build order is required; null is not an ordering value for new_build.
        #expect(decodeErrorCode("{\"v\":1,\(base),\"build_id\":\"abc123\",\"build_order\":null}") == .invalidRequest)
        #expect(decodeErrorCode("{\"v\":1,\(base),\"build_id\":\"\",\"build_order\":\"0123abcd\"}") == .invalidRequest)
    }
}
