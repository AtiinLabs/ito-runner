import Foundation
import Testing
@testable import ito_runner

private let decoder = ItoPostcardDecoder(abiVersion: 3)
private let encoder = ItoPostcardEncoder(abiVersion: 3)

/// The net v3 Postcard layout, pinned to the bytes the plugin SDK's own tests assert for the same values.
@Suite("Net v3 wire")
struct ProfiledNetCodecTests {
    private func utf8(_ text: String) -> [UInt8] { [UInt8(text.utf8.count)] + Array(text.utf8) }

    private var requestBytes: [UInt8] {
        utf8("https://example.test/") + utf8("GET") + [0, 0]
            // policy: fetch_kind, initiator, referrer, redirect (zigzag 2), max_redirects, pacing, allowance
            + [0, 0, 0, 4, 3, 0, 6, 2, 1]
    }

    private var responseBytes: [UInt8] {
        [0x90, 0x03, 0] + [2, 0x6F, 0x6B] + utf8("https://example.test/final") + [1, 0, 0, 2, 0] + [0]
    }

    @Test func requestMatchesTheSDKBytes() throws {
        let request = NetRequestV3(
            request: NetRequest(url: "https://example.test/", method: "GET", headers: [:], body: nil),
            policy: RequestPolicyV3(
                redirect: .followAny, maxRedirects: 3,
                allowance: AllowanceV3(transmissions: 6, rateLimitRetries: 2, challengeRecoveries: 1)))
        #expect(try encoder.encode(request) == requestBytes)

        let decoded = try decoder.decode(NetRequestV3.self, from: requestBytes)
        #expect(decoded.request.url == "https://example.test/")
        #expect(decoded.request.body == nil)
        #expect(decoded.policy.redirect == .followAny)
        #expect(decoded.policy.maxRedirects == 3)
        #expect(decoded.policy.fetchKind == .none)
        #expect(decoded.policy.initiator == nil)
        #expect(decoded.policy.pacing == nil)
        #expect(decoded.policy.allowance == AllowanceV3(transmissions: 6, rateLimitRetries: 2, challengeRecoveries: 1))
    }

    @Test func responseMatchesTheSDKBytes() throws {
        let response = NetResponseV3(
            status: 200, headers: [:], body: Array("ok".utf8), finalURL: "https://example.test/final",
            meta: MetaV3(transmissions: 1, rateLimitRetriesUsed: 0, challengeRecoveriesUsed: 0, redirects: 2, queueWaitMs: 0))
        #expect(try encoder.encode(response) == responseBytes)

        let decoded = try decoder.decode(NetResponseV3.self, from: responseBytes)
        #expect(decoded.status == 200)
        #expect(decoded.finalURL == "https://example.test/final")
        #expect(decoded.meta.redirects == 2)
        #expect(decoded.failure == nil)
    }

    @Test func aFailureCarriesNoResponseAndAnEmptyFinalURL() throws {
        let failure = NetResponseV3.failed(.redirectRefused)
        #expect(failure.finalURL.isEmpty)
        #expect(failure.status == 0)
        #expect(try encoder.encode(failure) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0x14])
        let decoded = try decoder.decode(NetResponseV3.self, from: [0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0x14])
        #expect(decoded.failure == .redirectRefused)
    }

    @Test func everyFailureCodeKeepsItsWireValue() {
        let codes: [NetFailureV3: Int32] = [
            .network: 1, .cancelled: 2, .timedOut: 3, .admissionRefused: 4, .budgetExhausted: 5,
            .queueDeadline: 6, .responseTooLarge: 7, .invalidRequest: 8, .foregroundRequired: 9,
            .redirectRefused: 10, .pacingUnavailable: 11,
        ]
        for (failure, code) in codes { #expect(failure.rawValue == code) }
    }

    @Test func anEnumValueTheHostDoesNotKnowIsRefusedNotMapped() {
        var wire = requestBytes
        let redirect = wire.count - 6
        wire[redirect] = 6  // zigzag 3: no such redirect mode
        #expect(throws: (any Error).self) { try decoder.decode(NetRequestV3.self, from: wire) }
    }
}
