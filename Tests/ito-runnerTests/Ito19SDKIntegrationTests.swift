import Foundation
import Testing
@testable import ito_runner

@Suite("Ito 1.9 compiled Rust SDK fixture")
struct Ito19SDKIntegrationTests {
    struct DiscardStd: StdModule {
        func print(message: String) {}
    }
    private func data(_ name: String) throws -> Data {
        let directory = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return try Data(contentsOf: directory.appendingPathComponent("ito19/\(name).json"))
    }
    private func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try JSONDecoder().decode(type, from: data(name))
    }

    @Test func realPluginExportsRoundTripAllPlatformEnvelopes() async throws {
        let directory = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let url = directory.appendingPathComponent("ito19/ito19_fixture.wasm")
        let binary = try ItoRunner.inspectBinary(Array(Data(contentsOf: url)))
        #expect(binary.features == .known)
        #expect(binary.imports.contains("ito:core/clock.now_v1"))
        let runner = ItoRunner()
        await runner.setClockModule(Ito19FeaturesClockTests.FixedClock(value: 1000))
        await runner.setStdModule(DiscardStd())
        try await runner.loadPlugin(from: url)
        #expect(await runner.getFeatures() == .known)
        #expect(try await runner.getSiteDeclaration(context: .test) == decode(SiteDeclaration.self, "site_declaration"))
        #expect(try await runner.getSyncInfo(context: .test) == decode(SyncInfo.self, "sync_info"))
        #expect(try await runner.getSyncCategories(context: .test) == decode(SyncCategoriesResponse.self, "sync_categories"))
        let push = try decode(SyncPushRequest.self, "sync_push_request")
        let response = try #require(await runner.syncPush(push, context: .test))
        #expect(response.results.map(\.id) == push.events.map(\.id))
        #expect(response.results.allSatisfy { $0.outcome == .ok })
        #expect(try await runner.syncPull(decode(SyncPullRequest.self, "sync_pull_request"), context: .test) == decode(SyncPullResponse.self, "sync_pull_response"))
        for target in ["source", "entry", "chapter", "chapters", "page", "row"] {
            #expect(try await runner.getActions(decode(ActionsQuery.self, "actions_query_\(target)"), context: .test) == decode(ActionsResponse.self, "actions_response"))
        }
        #expect(try await runner.runAction(decode(ActionRequest.self, "action_request"), context: .test) == decode(ActionResult.self, "action_result_done"))
        var action = try decode(ActionRequest.self, "action_request")
        action.confirmed = false
        await #expect(throws: ItoError.envelopeContractViolation(export: "run_action_v1", reason: .pluginReported)) {
            try await runner.runAction(action, context: .test)
        }
        action.actionId = "safe"
        #expect(try await runner.runAction(action, context: .test)?.outcome == .done)
        #expect(try await runner.getManagementIndex(context: .test) == decode(ManagementIndex.self, "management_index"))
        #expect(try await runner.getPage(decode(PageRequest.self, "page_request"), context: .test) == decode(ManagementPage.self, "management_page"))
    }

    @Test func realPluginSuspendsForHostStepsAndResumesFromContinuations() async throws {
        let directory = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let runner = ItoRunner()
        await runner.setClockModule(Ito19FeaturesClockTests.FixedClock(value: 1000))
        await runner.setStdModule(DiscardStd())
        try await runner.loadPlugin(from: directory.appendingPathComponent("ito19/ito19_fixture.wasm"))
        var request = try decode(ActionRequest.self, "action_request")
        for step in ["pick_file", "download", "multipart_upload", "share_file", "oauth", "oauth_custom_scheme", "confirm"] {
            request.actionId = "host_step_\(step)"
            var expected = try decode(ActionResult.self, "action_result_needs_host_step_\(step)")
            _ = try EnvelopeValidation.normalize(&expected)
            let result = try #require(await runner.runAction(request, context: .test))
            #expect(result == expected, "host step \(step)")
            guard case .needsHostStep = result.outcome else { Issue.record("\(step) did not suspend"); continue }
        }
        for name in ["file_picked", "downloaded", "uploaded", "shared", "oauth_callback", "confirmed"] {
            let resumed = try await runner.runAction(decode(ActionRequest.self, "action_request_continuation_\(name)"), context: .test)
            #expect(try resumed == decode(ActionResult.self, "action_result_open_page"), "continuation \(name)")
        }
        // A failed step is reported by the plugin as its own failure, never as success.
        for name in ["failed", "failed_unknown"] {
            await #expect(throws: ItoError.pluginFailed(function: "run_action_v1", reason: nil, category: .server)) {
                try await runner.runAction(self.decode(ActionRequest.self, "action_request_continuation_\(name)"), context: .test)
            }
        }
    }
}
