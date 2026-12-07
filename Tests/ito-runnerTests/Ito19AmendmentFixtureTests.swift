import Foundation
import Testing
@testable import ito_runner

/// Parity with the SDK's published amendment fixtures: every valid fixture decodes, validates and
/// re-encodes to the same JSON, and every reject fixture decodes but fails validation whole.
@Suite("Ito 1.9 amendment fixture parity")
struct Ito19AmendmentFixtureTests {
    private static let sensitive = "zz-secret-zz"

    private func data(_ name: String) throws -> Data {
        let directory = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return try Data(contentsOf: directory.appendingPathComponent("ito19/\(name).json"))
    }

    enum Kind: Sendable {
        case site, push, actions, request, result, page, navigation
        case credentialKind, hostFailureCode, remoteDisposition, callbackTarget, manifestOrigin
    }

    /// Decodes the fixture, optionally checks its round trip, and runs the validation its
    /// envelope gets.
    private func validate(_ name: String, _ kind: Kind, roundTrip: Bool) throws {
        let original = try data(name)
        func decoded<T: Codable>(_ type: T.Type) throws -> T {
            let value = try JSONDecoder().decode(type, from: original)
            if roundTrip {
                let expected = try JSONSerialization.jsonObject(with: original)
                let actual = ito19WithoutAddedDefaults(
                    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)), comparedTo: expected)
                #expect(actual as? NSDictionary == expected as? NSDictionary, "round trip of \(name)")
            }
            #expect(!String(reflecting: value).contains(Self.sensitive), "redaction of \(name)")
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!dumped.contains(Self.sensitive), "dump redaction of \(name)")
            return value
        }
        switch kind {
        case .site:
            var value = try decoded(SiteDeclaration.self); _ = try EnvelopeValidation.normalize(&value)
        case .push:
            try EnvelopeValidation.request(decoded(SyncPushRequest.self))
        case .actions:
            var value = try decoded(ActionsResponse.self); _ = try EnvelopeValidation.normalize(&value)
        case .request:
            try EnvelopeValidation.request(decoded(ActionRequest.self))
        case .result:
            var value = try decoded(ActionResult.self); _ = try EnvelopeValidation.normalize(&value)
        case .page:
            var value = try decoded(ManagementPage.self)
            let request = try JSONDecoder().decode(PageRequest.self, from: data("page_request"))
            _ = try EnvelopeValidation.normalize(&value, request: request)
        case .navigation:
            if case .serverLink(let path) = try decoded(Navigation.self) {
                try EnvelopeValidation.serverRelativePath(path)
            }
        case .credentialKind: _ = try decoded(CredentialKind.self)
        case .hostFailureCode: _ = try decoded(HostFailureCode.self)
        case .remoteDisposition: _ = try decoded(RemoteDisposition.self)
        case .callbackTarget: _ = try decoded(CallbackTarget.self)
        case .manifestOrigin:
            var site = SiteDeclaration(manifestOrigin: try decoded(ManifestOrigin.self))
            _ = try EnvelopeValidation.normalize(&site)
        }
    }

    @Test(arguments: [
        ("site_declaration_account", Kind.site), ("sync_push_request_scoped", .push),
        ("actions_response_inputs", .actions), ("action_request_inputs", .request),
        ("action_request_continuation_file_picked", .request), ("action_request_continuation_downloaded", .request),
        ("action_request_continuation_uploaded", .request), ("action_request_continuation_shared", .request),
        ("action_request_continuation_oauth_callback", .request), ("action_request_continuation_confirmed", .request),
        ("action_request_continuation_failed", .request), ("action_request_continuation_failed_unknown", .request),
        ("action_result_needs_host_step_pick_file", .result), ("action_result_needs_host_step_download", .result),
        ("action_result_needs_host_step_multipart_upload", .result), ("action_result_needs_host_step_share_file", .result),
        ("action_result_needs_host_step_oauth", .result), ("action_result_needs_host_step_oauth_custom_scheme", .result),
        ("action_result_needs_host_step_confirm", .result), ("action_result_open_page", .result),
        ("enum_Navigation_server_link", .navigation), ("enum_Navigation_server_link_nested", .navigation),
        ("management_page_server_link_home", .page), ("management_page_server_link_nested", .page),
        ("manifest_origin", .manifestOrigin), ("site_declaration_manifest", .site),
        ("site_declaration_manifest_actions", .site), ("site_declaration_manifest_defaults", .site),
        ("site_declaration_manifest_pages", .site), ("site_declaration_manifest_private_http", .site),
        ("site_declaration_manifest_sync_pull", .site), ("site_declaration_manifest_sync_push", .site),
        ("site_declaration_no_origins", .site), ("site_declaration_dynamic", .site)
    ] as [(String, Kind)])
    func validFixturesRoundTripAndValidate(_ name: String, _ kind: Kind) throws {
        try validate(name, kind, roundTrip: true)
    }

    @Test func validEnumFixturesRoundTrip() throws {
        let types: [(String, Kind)] = [
            ("CredentialKind", .credentialKind), ("HostFailureCode", .hostFailureCode),
            ("RemoteDisposition", .remoteDisposition), ("CallbackTarget", .callbackTarget)
        ]
        let directory = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent("ito19")
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        for (prefix, kind) in types {
            let matches = names.filter { $0.hasPrefix("enum_\(prefix)_") }.map { String($0.dropLast(5)) }
            #expect(!matches.isEmpty)
            for name in matches { try validate(name, kind, roundTrip: true) }
        }
    }

    @Test func amendmentFutureTagsDecodeAsUnknown() throws {
        func unknown<T: Codable & Equatable>(_ type: T.Type, _ name: String, _ expected: T) throws {
            #expect(try JSONDecoder().decode(type, from: data("unknown_\(name)")) == expected)
        }
        try unknown(CredentialKind.self, "CredentialKind", .unknown)
        try unknown(CallbackTarget.self, "CallbackTarget", .unknown)
        try unknown(HostStep.self, "HostStep", .unknown)
        try unknown(HostFailureCode.self, "HostFailureCode", .unknown)
        try unknown(RemoteDisposition.self, "RemoteDisposition", .unknown)
        try unknown(HostStepResult.self, "HostStepResult", .unknown)
    }

    @Test(arguments: [
        ("reject_unknown_host_step", Kind.result, EnvelopeViolation.unsupported),
        ("reject_unknown_step_result", .request, .unsupported),
        ("reject_continuation_with_inputs", .request, .invalidValue),
        ("reject_continuation_without_invocation", .request, .invalidValue),
        ("reject_continuation_step_zero", .request, .invalidValue),
        ("reject_continuation_step_nine", .request, .invalidValue),
        ("reject_unknown_input_value", .request, .unsupported),
        ("reject_unknown_credential_kind", .actions, .unsupported),
        ("reject_unknown_action_input", .actions, .unsupported),
        ("reject_multi_select_default_not_option", .actions, .invalidValue),
        ("reject_multi_select_duplicate_value", .request, .duplicateID),
        ("reject_forbidden_header", .result, .invalidValue),
        ("reject_header_injection", .result, .invalidValue),
        ("reject_url_userinfo", .result, .unsafeURL),
        ("reject_url_fragment", .result, .unsafeURL),
        ("reject_oauth_http_authorization", .result, .unsafeURL),
        ("reject_unknown_callback", .result, .unsupported),
        ("reject_path_filename", .result, .invalidValue),
        ("reject_needs_host_step_with_effects", .result, .invalidValue),
        ("reject_confirm_unknown_risk", .result, .unsupported),
        ("reject_receipt_too_large", .request, .invalidValue),
        ("reject_category_outside_managed", .push, .unexpectedID),
        ("reject_account_settings_duplicate", .site, .duplicateID),
        ("reject_account_settings_too_many", .site, .count)
    ] as [(String, Kind, EnvelopeViolation)])
    func rejectFixturesFailWhole(_ name: String, _ kind: Kind, _ violation: EnvelopeViolation) throws {
        #expect(throws: violation) { try validate(name, kind, roundTrip: false) }
    }

    @Test(arguments: [
        "leading_slash", "network_path", "empty_segment", "double_trailing_slash", "dot_segment",
        "parent_segment", "encoded_traversal", "encoded_separator", "backslash", "colon", "userinfo",
        "query", "fragment", "space", "control", "non_ascii", "length"
    ])
    func serverLinkRejectFixturesFailTheWholePage(_ name: String) throws {
        #expect(throws: EnvelopeViolation.unsafeURL) { try validate("reject_server_link_\(name)", .page, roundTrip: false) }
    }

    @Test(arguments: [
        ("reject_site_origins_ambiguous", EnvelopeViolation.invalidValue),
        ("reject_manifest_account_settings_duplicate", .duplicateID),
        ("reject_manifest_account_settings_empty", .identifier),
        ("reject_manifest_account_settings_id_too_long", .identifier),
        ("reject_manifest_account_settings_label_empty", .identifier),
        ("reject_manifest_account_settings_label_too_long", .identifier),
        ("reject_manifest_account_settings_too_many", .count)
    ] as [(String, EnvelopeViolation)])
    func manifestRejectFixturesFailWhole(_ name: String, _ violation: EnvelopeViolation) throws {
        #expect(throws: violation) { try validate(name, .site, roundTrip: false) }
    }

    @Test func manifestOriginToleratesUnknownFieldsAndDefaultsAccountControls() throws {
        let origin = try JSONDecoder().decode(ManifestOrigin.self, from: data("manifest_origin_unknown_field"))
        #expect(try origin == JSONDecoder().decode(ManifestOrigin.self, from: data("manifest_origin")))
        let defaults = try JSONDecoder().decode(SiteDeclaration.self, from: data("site_declaration_manifest_defaults"))
        #expect(defaults.manifestOrigin?.accountSettingIds == [])
        #expect(defaults.manifestOrigin?.accountLabelSettingId == nil)
        // Core declarations without the field still decode with no manifest origin.
        #expect(try JSONDecoder().decode(SiteDeclaration.self, from: data("site_declaration")).manifestOrigin == nil)
    }

    @Test func serverLinkGrammarBoundaries() throws {
        for path in ["", "a", "settings/accounts/", "A-z_0.9~", "a/b/c", String(repeating: "a", count: 2048)] {
            try EnvelopeValidation.serverRelativePath(path)
        }
        for path in ["/", "//", "a//", "a//b", ".", "..", "./a", "a/..", "%41", "a b", "a?b", "a#b", "a@b", "a:b",
                     "a\\b", "a\u{7f}", "é", String(repeating: "a", count: 2049)] {
            #expect(throws: EnvelopeViolation.unsafeURL) { try EnvelopeValidation.serverRelativePath(path) }
        }
        for byte in UInt8(0)...UInt8(127) {
            let path = String(decoding: [UInt8(ascii: "a"), byte], as: UTF8.self)
            let unreserved = (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || "-._~/".utf8.contains(byte)
            if unreserved {
                try EnvelopeValidation.serverRelativePath(path)
            } else {
                #expect(throws: EnvelopeViolation.unsafeURL) { try EnvelopeValidation.serverRelativePath(path) }
            }
        }
        // External links stay HTTPS-only.
        #expect(throws: EnvelopeViolation.unsafeURL) { try EnvelopeValidation.externalURL("http://server.test/") }
    }
}
