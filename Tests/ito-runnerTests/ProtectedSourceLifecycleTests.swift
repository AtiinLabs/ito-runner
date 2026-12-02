import Foundation
import Testing
import WAT
import WasmKit
@testable import ito_runner

private final class LifecycleModule: ProtectedSourceModule, @unchecked Sendable {
    private let lock = NSLock()
    private var began = 0
    private var ended = 0
    func beginInvocation(context: NetworkOperationContext) { lock.withLock { began += 1 } }
    func finishInvocation(context: NetworkOperationContext) { lock.withLock { ended += 1 } }
    func call(request: ProtectedRequestV1, context: NetworkOperationContext) async throws -> ProtectedValueV1 {
        .capabilities(features: [.derivedCacheV1])
    }
    var counts: (Int, Int) { lock.withLock { (began, ended) } }
}

private extension ItoRunner {
    func installLifecycleBridge(_ module: LifecycleModule) {
        let bridge = WasmBridge()
        bridge.protectedSourceModule = module
        self.bridge = bridge
    }
    func heldProtectedInvocation(entered: AsyncStream<Void>.Continuation, release: DispatchSemaphore) async throws {
        try await performSerialized(context: .test) {
            entered.yield()
            release.wait()
        }
    }
}

@Suite("Protected-source invocation lifecycle")
struct ProtectedSourceLifecycleTests {
    @Test func cancellationSynchronouslyRevokesBeforeGuestUnwinds() async throws {
        let runner = ItoRunner()
        let module = LifecycleModule()
        await runner.installLifecycleBridge(module)
        let entered = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let task = Task { try await runner.heldProtectedInvocation(entered: entered.continuation, release: release) }
        var iterator = entered.stream.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        #expect(module.counts.0 == 1)
        #expect(module.counts.1 == 1)
        release.signal()
        do { try await task.value; Issue.record("Cancelled invocation unexpectedly succeeded") }
        catch is CancellationError {}
        #expect(module.counts.1 == 1)
    }

    @Test func readCapacityRetainsResponseAndSuccessfulReadConsumesIt() throws {
        let store = Store(engine: Engine())
        let bridge = WasmBridge()
        bridge.activeCallToken = CallToken(context: .test)
        let module = try parseWasm(bytes: wat2wasm(#"""
        (module
          (import "ito:core/protected" "call_v1" (func $call (param i32 i32) (result i32)))
          (import "ito:core/protected" "read_v1" (func $read (param i32 i32) (result i32)))
          (memory (export "memory") 1)
          (data (i32.const 0) "{\22v\22:1,\22op\22:\22capabilities\22}")
          (func (export "call") (result i32) i32.const 0 i32.const 27 call $call)
          (func (export "read") (param i32) (result i32) i32.const 1024 local.get 0 call $read))
        """#))
        let instance = try module.instantiate(store: store, imports: bridge.buildImports(store: store))
        let call = try #require(instance.exports[function: "call"])
        let read = try #require(instance.exports[function: "read"])
        let size = try call([])[0].i32
        #expect(size > 0)
        #expect(try read([.i32(0)])[0].i32 == UInt32(bitPattern: -2))
        #expect(try read([.i32(size)])[0].i32 == size)
        #expect(try read([.i32(size)])[0].i32 == UInt32(bitPattern: -1))
        bridge.clearOperationState()
        #expect(bridge.operationStateIsClear)
    }
}
