import Foundation
import Testing
import WAT
import WasmKit
@testable import ito_runner

@Suite("Protected-source guest memory bounds")
struct ProtectedSourceGuestMemoryTests {
    /// One 64 KiB page. The response is written at the end of the page, and out-of-range destinations
    /// and input pointers must trap instead of reading or writing past linear memory.
    private func instantiate(_ bridge: WasmBridge) throws -> Instance {
        let store = Store(engine: Engine())
        let module = try parseWasm(bytes: wat2wasm(#"""
        (module
          (import "ito:core/protected" "call_v1" (func $call (param i32 i32) (result i32)))
          (import "ito:core/protected" "read_v1" (func $read (param i32 i32) (result i32)))
          (memory (export "memory") 1)
          (data (i32.const 0) "{\22v\22:1,\22op\22:\22capabilities\22}")
          (func (export "call") (result i32) i32.const 0 i32.const 27 call $call)
          (func (export "callAt") (param i32 i32) (result i32) local.get 0 local.get 1 call $call)
          (func (export "readAt") (param i32 i32) (result i32) local.get 0 local.get 1 call $read))
        """#))
        return try module.instantiate(store: store, imports: bridge.buildImports(store: store))
    }

    @Test func responseFitsExactlyAtTheEndOfMemory() throws {
        let bridge = WasmBridge()
        bridge.activeCallToken = CallToken(context: .test)
        let instance = try instantiate(bridge)
        let call = try #require(instance.exports[function: "call"])
        let readAt = try #require(instance.exports[function: "readAt"])
        let size = try call([])[0].i32
        let destination = UInt32(65536) - size
        #expect(try readAt([.i32(destination), .i32(size)])[0].i32 == size)
        bridge.clearOperationState()
    }

    @Test func readDestinationPastMemoryTraps() throws {
        let bridge = WasmBridge()
        bridge.activeCallToken = CallToken(context: .test)
        let instance = try instantiate(bridge)
        let call = try #require(instance.exports[function: "call"])
        let readAt = try #require(instance.exports[function: "readAt"])
        let size = try call([])[0].i32
        #expect(throws: (any Error).self) {
            _ = try readAt([.i32(UInt32(65536) - size + 1), .i32(size)])
        }
        bridge.clearOperationState()
    }

    @Test func requestPointerPastMemoryTraps() throws {
        let bridge = WasmBridge()
        bridge.activeCallToken = CallToken(context: .test)
        let instance = try instantiate(bridge)
        let callAt = try #require(instance.exports[function: "callAt"])
        #expect(throws: (any Error).self) {
            _ = try callAt([.i32(65530), .i32(100)])
        }
        bridge.clearOperationState()
    }
}
