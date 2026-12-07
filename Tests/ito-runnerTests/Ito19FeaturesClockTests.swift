import Foundation
import Testing
import WAT
import WasmKit
@testable import ito_runner

@Suite("Ito 1.9 static features and injected clock")
struct Ito19FeaturesClockTests {
    struct FixedClock: ClockModule {
        let value: Int64
        func nowMilliseconds() -> Int64 { value }
    }

    @Test func inspectionNeverRunsFeatureCodeAndUnknownBitsDoNotBecomeKnownNames() throws {
        for body in ["", "(func (export \"ito_features\") (result i32) unreachable)", "(global (export \"ito_features\") i32 (i32.const 31))"] {
            let bytes = try wat2wasm("(module \(abi3Prelude()) \(body))")
            #expect(try ItoRunner.inspectBinary(bytes).features.isEmpty)
        }
        let binary = try ItoRunner.inspectBinary(wat2wasm("""
            (module \(abi3Prelude())
              (func (export "ito_features") (result i32) i32.const 1073742079))
            """))
        #expect(binary.features.knownOnly == .known)
        #expect(binary.features.rawValue == 0x4000_00FF)
        #expect(binary.features.names == [
            "sync_push", "sync_pull", "actions", "pages", "user_origin",
            "action_inputs", "action_host_steps", "sync_categories_scoped"
        ])
        #expect(PluginFeatures(names: ["pages", "future"]) == .pages)
    }

    @Test func defaultClockLoadsWithoutAnyHostConfigurationAndInjectedClockPreservesSignedMilliseconds() async throws {
        let bytes = try wat2wasm("""
            (module
              (import "ito:core/clock" "now_v1" (func $now (result i64)))
              (memory (export "memory") 1)
              \(abi3Prelude())
              (func (export "read_clock") (result i64) call $now))
            """)
        let runner = ItoRunner()
        try await runner.loadPlugin(fromBytes: bytes)
        #expect(try await runner.executeExport("read_clock")[0].i64 > 0)
        await runner.setClockModule(FixedClock(value: -1234))
        try await runner.loadPlugin(fromBytes: bytes)
        #expect(try await runner.executeExport("read_clock") == [.i64(UInt64(bitPattern: -1234))])
        #expect(ItoRunner.unsupportedImports(["ito:core/clock.now_v1"]).isEmpty)
    }

    @Test func unknownClockImportStillRequiresANewerHost() async throws {
        let bytes = try wat2wasm("""
            (module
              (import "ito:core/clock" "now_v2" (func (result i64)))
              (memory (export "memory") 1) \(abi3Prelude()))
            """)
        let runner = ItoRunner()
        await #expect(throws: ItoError.requiresNewerHost(missingImports: ["ito:core/clock.now_v2"])) {
            try await runner.loadPlugin(fromBytes: bytes)
        }
    }

    @Test func manifestFeatureHintsAreLenient() throws {
        let base = #"{"id":"test","name":"Test","version":"1","features":123}"#
        #expect(try JSONDecoder().decode(PluginInfo.self, from: Data(base.utf8)).features == nil)
    }
}
