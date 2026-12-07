import Foundation
import Testing
import WAT
import WasmKit
@testable import ito_runner

private func ito19Fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        .appendingPathComponent("ito19/\(name).json")
    return try Data(contentsOf: url)
}

private func ito19Decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
    try JSONDecoder().decode(type, from: ito19Fixture(name))
}

private func ito19Module(_ name: String, response: Data, request: Bool = false, body: String? = nil) throws -> [UInt8] {
    let encoded = response.map { String(format: "\\%02x", $0) }.joined()
    return try wat2wasm("""
        (module
          (memory (export "memory") 1)
          \(abi3Prelude())
          (func (export "ito_features") (result i32) i32.const 31)
          (func (export "alloc") (param i32) (result i32) i32.const 8192)
          (func (export "dealloc") (param i32 i32))
          (data (i32.const 64) "\(encoded)")
          (func (export "\(name)") \(request ? "(param i32 i32)" : "") (result i64)
            \(body ?? "i64.const \((UInt64(64) << 32) | UInt64(response.count))")))
        """)
}

/// Fields added by later amendments that an older fixture omits. A re-encoded older fixture may
/// carry them only with their default value (null or an empty list); anything else must match.
private let ito19AddedFields: Set<String> = [
    "managed_remote_ids", "invocation_id", "continuation", "account_setting_ids", "account_label_setting_id",
    "manifest_origin"
]

/// `encoded` without added fields the fixture `original` doesn't name, when they hold defaults.
func ito19WithoutAddedDefaults(_ encoded: Any, comparedTo original: Any) -> Any {
    if let source = encoded as? [String: Any] {
        let reference = original as? [String: Any] ?? [:]
        var result: [String: Any] = [:]
        for (key, item) in source {
            if reference[key] == nil, ito19AddedFields.contains(key),
               item is NSNull || (item as? [Any])?.isEmpty == true { continue }
            result[key] = reference[key].map { ito19WithoutAddedDefaults(item, comparedTo: $0) } ?? item
        }
        return result
    }
    if let array = encoded as? [Any], let reference = original as? [Any], array.count == reference.count {
        return zip(array, reference).map { ito19WithoutAddedDefaults($0, comparedTo: $1) }
    }
    return encoded
}

@Suite("Ito 1.9 golden JSON and bridge")
struct Ito19EnvelopeTests {
    private static func comparable(_ encoded: Data, _ original: Data) throws -> (NSDictionary?, NSDictionary?) {
        let expected = try JSONSerialization.jsonObject(with: original)
        let actual = ito19WithoutAddedDefaults(try JSONSerialization.jsonObject(with: encoded), comparedTo: expected)
        return (actual as? NSDictionary, expected as? NSDictionary)
    }

    private func roundTrip<T: Codable>(_ type: T.Type, _ name: String) throws {
        let original = try ito19Fixture(name)
        let value = try JSONDecoder().decode(type, from: original)
        let encoded = try JSONEncoder().encode(value)
        let (actual, expected) = try Self.comparable(encoded, original)
        #expect(actual == expected, "SDK fixture \(name)")
    }

    @Test func everySDKEnvelopeRoundTripsWithoutChangingOpaqueMapKeys() throws {
        try roundTrip(SiteDeclaration.self, "site_declaration")
        try roundTrip(SyncInfo.self, "sync_info")
        try roundTrip(SyncPushRequest.self, "sync_push_request")
        try roundTrip(SyncPushResponse.self, "sync_push_response")
        try roundTrip(SyncPullRequest.self, "sync_pull_request")
        try roundTrip(SyncPullResponse.self, "sync_pull_response")
        try roundTrip(SyncCategoriesResponse.self, "sync_categories")
        for target in ["source", "entry", "chapter", "chapters", "page", "row"] {
            try roundTrip(ActionsQuery.self, "actions_query_\(target)")
        }
        try roundTrip(ActionsResponse.self, "actions_response")
        try roundTrip(ActionRequest.self, "action_request")
        for outcome in ["done", "no_change", "started", "partial"] {
            try roundTrip(ActionResult.self, "action_result_\(outcome)")
        }
        try roundTrip(ManagementIndex.self, "management_index")
        try roundTrip(PageRequest.self, "page_request")
        try roundTrip(ManagementPage.self, "management_page")
        var request = try ito19Decode(PageRequest.self, "page_request")
        request.params = ["keep_this_KEY": "value"]
        let value = try JSONDecoder().decode(PageRequest.self, from: JSONEncoder().encode(request))
        #expect(value.params == request.params)
    }

    @Test func everySDKStandaloneEnumRoundTrips() throws {
        let directory = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent("ito19")
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where url.lastPathComponent.hasPrefix("enum_") {
            let name = url.deletingPathExtension().lastPathComponent
            let type = name.split(separator: "_")[1]
            switch type {
            case "HttpPolicy": try roundTrip(HttpPolicy.self, name)
            case "OriginUse": try roundTrip(OriginUse.self, name)
            case "MediaKindWire": try roundTrip(MediaKindWire.self, name)
            case "SyncTopic": try roundTrip(SyncTopic.self, name)
            case "PullScope": try roundTrip(PullScope.self, name)
            case "CategoryModel": try roundTrip(CategoryModel.self, name)
            case "ReadOrigin": try roundTrip(ReadOrigin.self, name)
            case "EventOutcome": try roundTrip(EventOutcome.self, name)
            case "ErrorCategoryWire": try roundTrip(ErrorCategoryWire.self, name)
            case "SystemIcon": try roundTrip(SystemIcon.self, name)
            case "RemoteStatus": try roundTrip(RemoteStatus.self, name)
            case "Tone": try roundTrip(Tone.self, name)
            case "Layout": try roundTrip(Layout.self, name)
            case "RowStatus": try roundTrip(RowStatus.self, name)
            case "ImageRef": try roundTrip(ImageRef.self, name)
            case "Accessory": try roundTrip(Accessory.self, name)
            case "Navigation": try roundTrip(Navigation.self, name)
            case "RefreshPolicy": try roundTrip(RefreshPolicy.self, name)
            case "CredentialKind": try roundTrip(CredentialKind.self, name)
            case "HostFailureCode": try roundTrip(HostFailureCode.self, name)
            case "RemoteDisposition": try roundTrip(RemoteDisposition.self, name)
            case "CallbackTarget": try roundTrip(CallbackTarget.self, name)
            default: Issue.record("Unmapped SDK fixture type \(type)")
            }
        }
    }

    @Test func unknownFieldsAndVariantsAreToleratedWithoutInventingSuccess() throws {
        #expect(try ito19Decode(SiteDeclaration.self, "unknown_field").userOrigin == nil)
        var result = try ito19Decode(ActionResult.self, "unknown_variant")
        #expect(result.outcome == .unknown)
        #expect(try EnvelopeValidation.normalize(&result) == 2)
        #expect(result.effects.isEmpty)
        var actions = try JSONSerialization.jsonObject(with: ito19Fixture("actions_response")) as! [String: Any]
        var list = actions["actions"] as! [[String: Any]]
        list[0].removeValue(forKey: "risk")
        actions["actions"] = list
        let missingRisk = try JSONDecoder().decode(ActionsResponse.self, from: JSONSerialization.data(withJSONObject: actions))
        #expect(missingRisk.actions[0].risk == .stateChanging)
    }

    @Test func allNewExportsDecodeSDKPayloads() async throws {
        let runner = ItoRunner()
        try await runner.loadPlugin(fromBytes: ito19Module("get_site_declaration_v1", response: ito19Fixture("site_declaration")))
        #expect(try await runner.getSiteDeclaration(context: .test)?.userOrigin?.settingId == "server")
        try await runner.loadPlugin(fromBytes: ito19Module("get_sync_info_v1", response: ito19Fixture("sync_info")))
        #expect(try await runner.getSyncInfo(context: .test)?.pushTopics.count == 5)
        try await runner.loadPlugin(fromBytes: ito19Module("sync_push_v1", response: ito19Fixture("sync_push_response"), request: true))
        let push = try ito19Decode(SyncPushRequest.self, "sync_push_request")
        #expect(try await runner.syncPush(push, context: .test)?.results[3].category == .network)
        try await runner.loadPlugin(fromBytes: ito19Module("sync_pull_v1", response: ito19Fixture("sync_pull_response"), request: true))
        #expect(try await runner.syncPull(ito19Decode(SyncPullRequest.self, "sync_pull_request"), context: .test)?.entries[0].chapters[0].read == true)
        try await runner.loadPlugin(fromBytes: ito19Module("sync_categories_v1", response: ito19Fixture("sync_categories")))
        #expect(try await runner.getSyncCategories(context: .test)?.categories[0].id == "cat-1")
        try await runner.loadPlugin(fromBytes: ito19Module("get_actions_v1", response: ito19Fixture("actions_response"), request: true))
        #expect(try await runner.getActions(ito19Decode(ActionsQuery.self, "actions_query_source"), context: .test)?.actions[2].risk == .destructive)
        try await runner.loadPlugin(fromBytes: ito19Module("run_action_v1", response: ito19Fixture("action_result_partial"), request: true))
        let result = try await runner.runAction(ito19Decode(ActionRequest.self, "action_request"), context: .test)
        #expect(result?.outcome == .partial(succeeded: 1, failed: 1, failures: [.init(id: "chapter-2", code: "server.failed")]))
        try await runner.loadPlugin(fromBytes: ito19Module("get_management_v1", response: ito19Fixture("management_index")))
        #expect(try await runner.getManagementIndex(context: .test)?.entries[0].id == "downloads")
        try await runner.loadPlugin(fromBytes: ito19Module("get_page_v1", response: ito19Fixture("management_page"), request: true))
        #expect(try await runner.getPage(ito19Decode(PageRequest.self, "page_request"), context: .test)?.sections[0].rows[0].title == "Example")
    }

    @Test func badAcknowledgmentsNeverInventRemoteSuccess() throws {
        let request = try ito19Decode(SyncPushRequest.self, "sync_push_request")
        var response = try ito19Decode(SyncPushResponse.self, "sync_push_response")
        response.results.removeLast()
        _ = try EnvelopeValidation.normalize(&response, request: request)
        #expect(response.results.last?.outcome == .error)
        #expect(response.results.last?.category == .other)
        response.results.append(response.results[0])
        #expect(throws: EnvelopeViolation.duplicateID) { try EnvelopeValidation.normalize(&response, request: request) }
        response.results = [.init(id: 999, outcome: .ok)]
        #expect(throws: EnvelopeViolation.unexpectedID) { try EnvelopeValidation.normalize(&response, request: request) }
    }

    @Test func invalidResponsesAreRejectedBeforeMemoryReadAndErrorsArePrivate() async throws {
        let runner = ItoRunner()
        try await runner.loadPlugin(fromBytes: ito19Module("get_site_declaration_v1", response: Data(), body: "i64.const \((UInt64(0xfffffff0) << 32) | UInt64(EnvelopeLimits.bytes + 1))"))
        await #expect(throws: ItoError.envelopeContractViolation(export: "get_site_declaration_v1", reason: .responseTooLarge)) {
            try await runner.getSiteDeclaration(context: .test)
        }
        for payload in [#"{"v":2,"user_origin":null}"#, #"{"v":1,"v":1,"user_origin":null}"#, "private-server-response"] {
            try await runner.loadPlugin(fromBytes: ito19Module("get_site_declaration_v1", response: Data(payload.utf8)))
            do { _ = try await runner.getSiteDeclaration(context: .test); Issue.record("Invalid response accepted") }
            catch let error as ItoError { #expect(!error.localizedDescription.contains("private-server-response")) }
        }
    }

    @Test func pageLimitsAndSafeLocatorsAreEnforced() throws {
        let request = try ito19Decode(PageRequest.self, "page_request")
        var page = try ito19Decode(ManagementPage.self, "management_page")
        page.title = String(repeating: "界", count: 130)
        page.refresh = .poll(intervalS: 1)
        _ = try EnvelopeValidation.normalize(&page, request: request)
        #expect(page.title.count == 120 && page.title.hasSuffix("…"))
        #expect(page.refresh == .poll(intervalS: 2))
        page.sections[0].rows[0].image = .locator(locator: "https://tracking.test/pixel")
        #expect(throws: EnvelopeViolation.unsafeURL) { try EnvelopeValidation.normalize(&page, request: request) }
        page.sections[0].rows[0].image = nil
        page.sections[0].rows[0].progress?.value = 1.1
        #expect(throws: EnvelopeViolation.invalidValue) { try EnvelopeValidation.normalize(&page, request: request) }
    }

    @Test func missingExportsAreAbsentButSilentZeroAndWrongSignaturesAreFailures() async throws {
        let runner = ItoRunner()
        try await runner.loadPlugin(fromBytes: wat2wasm("(module (memory (export \"memory\") 1) \(abi3Prelude()))"))
        #expect(try await runner.getSiteDeclaration(context: .test) == nil)
        #expect(try await runner.getSyncInfo(context: .test) == nil)
        #expect(try await runner.getManagementIndex(context: .test) == nil)
        #expect(try await runner.getSyncCategories(context: .test) == nil)
        #expect(try await runner.getActions(ito19Decode(ActionsQuery.self, "actions_query_source"), context: .test) == nil)
        #expect(try await runner.runAction(ito19Decode(ActionRequest.self, "action_request"), context: .test) == nil)
        #expect(try await runner.getPage(ito19Decode(PageRequest.self, "page_request"), context: .test) == nil)
        #expect(try await runner.syncPush(ito19Decode(SyncPushRequest.self, "sync_push_request"), context: .test) == nil)
        #expect(try await runner.syncPull(ito19Decode(SyncPullRequest.self, "sync_pull_request"), context: .test) == nil)
        try await runner.loadPlugin(fromBytes: ito19Module("get_site_declaration_v1", response: Data(), body: "i64.const 0"))
        await #expect(throws: ItoError.pluginFailed(function: "get_site_declaration_v1", reason: nil, category: .other)) {
            try await runner.getSiteDeclaration(context: .test)
        }
        try await runner.loadPlugin(fromBytes: ito19Module("get_site_declaration_v1", response: Data(), request: true))
        await #expect(throws: ItoError.envelopeContractViolation(export: "get_site_declaration_v1", reason: .signature)) {
            try await runner.getSiteDeclaration(context: .test)
        }
    }

    @Test func unknownActionInputsRejectTheWholeResponse() throws {
        var response = try ito19Decode(ActionsResponse.self, "actions_response")
        response.actions[0].inputs.append(.unknown)
        #expect(throws: EnvelopeViolation.unsupported) { try EnvelopeValidation.normalize(&response) }
    }

    private func unknown<T: Codable>(_ type: T.Type, _ name: String) throws {
        let value = try ito19Decode(type, "unknown_\(name)")
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: String]
        #expect(encoded == ["type": "unknown"])
    }

    @Test func allSDKFutureTagsDecodeWithoutAdoptingTheirSemantics() throws {
        try unknown(HttpPolicy.self, "HttpPolicy")
        try unknown(OriginUse.self, "OriginUse")
        try unknown(MediaKindWire.self, "MediaKindWire")
        try unknown(SyncTopic.self, "SyncTopic")
        try unknown(PullScope.self, "PullScope")
        try unknown(CategoryModel.self, "CategoryModel")
        try unknown(ReadOrigin.self, "ReadOrigin")
        try unknown(EventOutcome.self, "EventOutcome")
        try unknown(ErrorCategoryWire.self, "ErrorCategoryWire")
        try unknown(RemoteStatus.self, "RemoteStatus")
        try unknown(SystemIcon.self, "SystemIcon")
        try unknown(ActionRisk.self, "ActionRisk")
        try unknown(ActionTarget.self, "ActionTarget")
        try unknown(ActionInput.self, "ActionInput")
        try unknown(InputValue.self, "InputValue")
        try unknown(ActionOutcome.self, "ActionOutcome")
        try unknown(ActionEffect.self, "ActionEffect")
        try unknown(ImageRef.self, "ImageRef")
        try unknown(Accessory.self, "Accessory")
        try unknown(Navigation.self, "Navigation")
        try unknown(RefreshPolicy.self, "RefreshPolicy")
        try unknown(FilterSpec.self, "FilterSpec")
        try unknown(Layout.self, "Layout")
        try unknown(Tone.self, "Tone")
        try unknown(RowStatus.self, "RowStatus")
        try unknown(SyncEvent.self, "SyncEvent")
    }
}
