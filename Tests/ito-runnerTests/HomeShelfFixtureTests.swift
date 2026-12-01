import CryptoKit
import Foundation
import Testing
@testable import ito_runner

/// The immutable SDK-owned shelf fixture; fixture bytes are never generated in this suite.
struct HomeShelfFixture: Decodable {
    let contract: String
    let version: Int
    let features: [String: UInt32]
    let codes: [String]
    let wire: [HomeFixture.Wire]
    let downgrade: [HomeFixture.Downgrade]

    static func load() throws -> Self {
        let url = try #require(Bundle.module.url(
            forResource: "home-shelves-v1", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

@Suite("Shelf home fixtures shared with the plugin SDK")
struct HomeShelfFixtureTests {
    private let decoder = ItoPostcardDecoder(abiVersion: 3)
    private let encoder = ItoPostcardEncoder(abiVersion: 3)

    private func layout(_ wire: HomeFixture.Wire) throws -> HomeLayout {
        switch wire.type {
        case "HomeLayout": return try decoder.decode(HomeLayout.self, from: wire.bytes)
        case "HomeComponentValue":
            return HomeLayout(components: [HomeComponent(value: try decoder.decode(HomeComponentValue.self, from: wire.bytes))])
        default: throw ItoError.wasmTrap("unknown fixture wire type")
        }
    }

    private func verdict(_ home: HomeLayout) -> String {
        do {
            try CatalogValidation.home(home)
            return "ok"
        } catch let violation as CatalogContractViolation {
            return "violation:\(violation.rule.rawValue)"
        } catch { return "unexpected error" }
    }

    @Test func theFixtureIsTheImmutableSDKCopy() throws {
        let url = try #require(Bundle.module.url(
            forResource: "home-shelves-v1", withExtension: "json", subdirectory: "Fixtures"))
        let digest = SHA256.hash(data: try Data(contentsOf: url))
            .map { String(format: "%02x", $0) }.joined()
        #expect(digest == "335699a03a48413416cc8660ede271f68fa3bea7d44f7c84b9c1a24d92dc1a37")
    }

    @Test func theFixtureContractAndFeatureBitsMatch() throws {
        let fixture = try HomeShelfFixture.load()
        #expect(fixture.contract == "ito-home-shelves" && fixture.version == 1)
        #expect(fixture.features == ["featured": 1, "shelves": 2])
        #expect(ItoRunner.supportedHomeFeatures.rawValue == 3)
        let rules = Set(CatalogContractViolation.Rule.allCases.map(\.rawValue))
        let pinned = Set(fixture.wire.compactMap(\.violation))
        for code in fixture.codes {
            #expect(rules.contains(code), Comment(rawValue: code))
            #expect(pinned.contains(code), Comment(rawValue: code))
        }
    }

    @Test func everyWireCaseDecodesReEncodesAndHasTheSDKVerdict() throws {
        let fixture = try HomeShelfFixture.load()
        #expect(!fixture.wire.isEmpty)
        for wire in fixture.wire {
            let home = try layout(wire)
            let bytes: [UInt8]
            if wire.type == "HomeLayout" {
                bytes = try encoder.encode(home)
            } else {
                bytes = try encoder.encode(home.components[0].value)
                if let variant = wire.variant { #expect(bytes.first == UInt8(variant)) }
            }
            #expect(bytes == wire.bytes, Comment(rawValue: wire.name))
            #expect(verdict(home) == wire.expect, Comment(rawValue: wire.name))
        }
    }

    @Test func SDKLoweringOutputsRoundTripAndKeepTheirVerdicts() throws {
        let fixture = try HomeShelfFixture.load()
        for item in fixture.downgrade {
            let input = decodeHex(item.input), output = decodeHex(item.output)
            let original = try decoder.decode(HomeLayout.self, from: input)
            let lowered = try decoder.decode(HomeLayout.self, from: output)
            #expect(try encoder.encode(original) == input, Comment(rawValue: item.name))
            #expect(try encoder.encode(lowered) == output, Comment(rawValue: item.name))
            #expect(verdict(lowered) == item.expect, Comment(rawValue: item.name))
            if !HomeFeatures(rawValue: item.features).contains(.shelves) {
                for component in lowered.components {
                    switch component.value {
                    case .shelf, .tiles: Issue.record("Unsupported shelf survived SDK lowering")
                    default: break
                    }
                }
            }
        }
    }
}
