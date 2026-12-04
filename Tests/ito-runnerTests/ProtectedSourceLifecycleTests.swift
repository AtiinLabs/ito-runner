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

private final class LifecycleNet: ProfiledNetModule, @unchecked Sendable {
    private let handler: @Sendable () async throws -> NetResponseV3
    init(_ handler: @escaping @Sendable () async throws -> NetResponseV3) { self.handler = handler }
    func fetch(request: NetRequestV3, context: NetworkOperationContext) async throws -> NetResponseV3 {
        try await handler()
    }
}

private extension ItoRunner {
    func installLifecycleBridge(
        _ module: LifecycleModule, net: (any ProfiledNetModule)? = nil,
        timeouts: HostCallTimeouts = HostCallTimeouts()
    ) {
        let bridge = WasmBridge()
        bridge.protectedSourceModule = module
        bridge.profiledNetModule = net
        bridge.timeouts = timeouts
        self.bridge = bridge
    }
    /// One job whose guest work is `work`, so the lifecycle wrapper's behaviour is what is observed.
    func lifecycleJob(_ work: @escaping @Sendable (WasmBridge) throws -> Void) async throws {
        guard let bridge else { throw ItoError.wasmTrap("no bridge") }
        try await performSerialized(context: .test) { try work(bridge) }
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

    // MARK: Exactly-once begin and finish for every way a job can end

    private static let netRequest = NetRequestV3(
        request: NetRequest(url: "https://example.test/", method: "GET", headers: [:], body: nil),
        policy: RequestPolicyV3(
            redirect: .followWithinSite, maxRedirects: 1,
            allowance: AllowanceV3(transmissions: 1, rateLimitRetries: 0, challengeRecoveries: 0)))

    /// Runs `work` as one runner job and reports how it ended and how often the invocation began and
    /// finished.
    private func lifecycle(
        net: (any ProfiledNetModule)? = nil, timeouts: HostCallTimeouts = HostCallTimeouts(),
        _ work: @escaping @Sendable (WasmBridge) throws -> Void
    ) async -> (error: (any Error)?, began: Int, ended: Int) {
        let runner = ItoRunner()
        let module = LifecycleModule()
        await runner.installLifecycleBridge(module, net: net, timeouts: timeouts)
        var failure: (any Error)?
        do { try await runner.lifecycleJob(work) } catch { failure = error }
        return (failure, module.counts.0, module.counts.1)
    }

    @Test func aSuccessfulJobFinishesOnce() async {
        let result = await lifecycle { _ in }
        #expect(result.error == nil)
        #expect(result.began == 1 && result.ended == 1)
    }

    @Test func aGuestErrorFinishesOnceAndIsReported() async {
        let result = await lifecycle { _ in throw ItoError.pluginFailed(function: "get_home", reason: "no") }
        #expect((result.error as? ItoError) == .pluginFailed(function: "get_home", reason: "no"))
        #expect(result.began == 1 && result.ended == 1)
    }

    @Test func aGuestTrapFinishesOnceAndIsReported() async {
        let result = await lifecycle { _ in throw ItoError.wasmTrap("unreachable") }
        #expect((result.error as? ItoError) == .wasmTrap("unreachable"))
        #expect(result.began == 1 && result.ended == 1)
    }

    @Test func aPolicyClaimFinishesOnceAndDecidesTheJob() async {
        let net = LifecycleNet { throw HostNetworkPolicyOutcome.hardUserBlocked }
        let result = await lifecycle(net: net) { bridge in _ = bridge.fetchProfiled(Self.netRequest) }
        #expect((result.error as? ItoError) == .networkPolicy(.hardUserBlocked))
        #expect(result.began == 1 && result.ended == 1)
    }

    @Test func aHostCallTimeoutFinishesOnceAndDecidesTheJob() async {
        let net = LifecycleNet {
            let wait = AsyncStream<Void>.makeStream()
            var iterator = wait.stream.makeAsyncIterator()
            _ = await iterator.next()
            throw CancellationError()
        }
        let result = await lifecycle(net: net, timeouts: HostCallTimeouts(net: 0.01, webview: 0.01)) { bridge in
            _ = bridge.fetchProfiled(Self.netRequest)
        }
        #expect((result.error as? ItoError) == .hostCallTimedOut(.net))
        #expect(result.began == 1 && result.ended == 1)
    }
}
