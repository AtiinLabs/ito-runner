import Foundation
import Testing
import WAT
import WasmKit
@testable import ito_runner

/// Runs a blocking, synchronous test body on a dispatch queue. Bridge host calls wait on tasks of the
/// cooperative pool, so many such bodies running on the pool itself could leave those tasks no thread.
private func offPool<Subject: Sendable>(
    _ subject: Subject, _ body: @escaping @Sendable (Subject) throws -> Void
) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        DispatchQueue.global().async { continuation.resume(with: Result { try body(subject) }) }
    }
}

// MARK: - Capability composition

private final class CapabilityModule: ProtectedSourceModule, @unchecked Sendable {
    private let result: Result<ProtectedValueV1, any Error>
    init(_ result: Result<ProtectedValueV1, any Error>) { self.result = result }
    func beginInvocation(context: NetworkOperationContext) {}
    func finishInvocation(context: NetworkOperationContext) {}
    func call(request: ProtectedRequestV1, context: NetworkOperationContext) async throws -> ProtectedValueV1 {
        try result.get()
    }
}

private struct UnusedProfiledNet: ProfiledNetModule {
    func fetch(request: NetRequestV3, context: NetworkOperationContext) async throws -> NetResponseV3 {
        .failed(.network)
    }
}

private enum Answer: Equatable {
    case features([String])
    case failure(String)

    init(_ bytes: [UInt8]) throws {
        let object = try #require(JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any])
        if object["ok"] as? Bool == true {
            let value = try #require(object["value"] as? [String: Any])
            #expect(value["kind"] as? String == "capabilities")
            self = .features(try #require(value["features"] as? [String]).sorted())
        } else {
            let error = try #require(object["error"] as? [String: Any])
            self = .failure(try #require(error["code"] as? String))
        }
    }
}

@Suite("Protected-source capability composition", .timeLimit(.minutes(1)))
struct ProtectedCapabilityTests {
    private func capabilities(
        module: (any ProtectedSourceModule)?, net: (any ProfiledNetModule)? = nil, evaluator: Bool
    ) throws -> Answer {
        let bridge = WasmBridge()
        bridge.activeCallToken = CallToken(context: .test)
        bridge.protectedSourceModule = module
        bridge.profiledNetModule = net
        bridge.scriptEvaluationAvailable = { evaluator }
        return try Answer(bridge.protectedCall(Array(#"{"v":1,"op":"capabilities"}"#.utf8)))
    }

    private func claims(_ features: [ProtectedSourceFeature]) -> CapabilityModule {
        CapabilityModule(.success(.capabilities(features: features)))
    }

    private func checkFeatures(_ answer: Answer, present: Set<String>, absent: Set<String>) {
        guard case .features(let values) = answer else { Issue.record("Expected capabilities"); return }
        let features = Set(values)
        #expect(present.isSubset(of: features))
        #expect(absent.isDisjoint(with: features))
        // Platform support is independent of which optional app modules were injected.
        #expect(Set([
            "clock_v1", "sync_v1", "actions_v1", "pages_v1",
            "action_inputs_v1", "action_host_steps_v1", "sync_categories_scoped_v1"
        ]).isSubset(of: features))
    }

    @Test func withoutAProtectedModuleNoCacheIsAdvertised() async throws {
        try await offPool(self) { try $0.withoutAProtectedModuleNoCacheIsAdvertisedBody() }
    }
    private func withoutAProtectedModuleNoCacheIsAdvertisedBody() throws {
        checkFeatures(try capabilities(module: nil, evaluator: true),
                      present: ["script_eval_v1"], absent: ["derived_cache_v1", "net_v3"])
        checkFeatures(try capabilities(module: nil, evaluator: false),
                      present: [], absent: ["script_eval_v1", "derived_cache_v1", "net_v3"])
    }

    @Test func theModuleCannotClaimTheHostsOwnCapabilities() async throws {
        try await offPool(self) { try $0.theModuleCannotClaimTheHostsOwnCapabilitiesBody() }
    }
    private func theModuleCannotClaimTheHostsOwnCapabilitiesBody() throws {
        let greedy = claims([.derivedCacheV1, .scriptEvalV1, .netV3])
        checkFeatures(try capabilities(module: greedy, evaluator: false),
                      present: ["derived_cache_v1"], absent: ["script_eval_v1", "net_v3"])
        checkFeatures(try capabilities(module: greedy, evaluator: true),
                      present: ["derived_cache_v1", "script_eval_v1"], absent: ["net_v3"])
        checkFeatures(try capabilities(module: claims([.netV3]), evaluator: false),
                      present: [], absent: ["derived_cache_v1", "script_eval_v1", "net_v3"])
    }

    @Test func aProfiledNetModuleAdvertisesNetV3() async throws {
        try await offPool(self) { try $0.aProfiledNetModuleAdvertisesNetV3Body() }
    }
    private func aProfiledNetModuleAdvertisesNetV3Body() throws {
        let net = UnusedProfiledNet()
        checkFeatures(try capabilities(module: nil, net: net, evaluator: false),
                      present: ["net_v3"], absent: ["derived_cache_v1", "script_eval_v1"])
        checkFeatures(try capabilities(module: claims([.derivedCacheV1]), net: net, evaluator: true),
                      present: ["derived_cache_v1", "net_v3", "script_eval_v1"], absent: [])
    }

    @Test func aFailingModuleAdvertisesNothing() async throws {
        try await offPool(self) { try $0.aFailingModuleAdvertisesNothingBody() }
    }
    private func aFailingModuleAdvertisesNothingBody() throws {
        let unavailable = CapabilityModule(.failure(URLError(.notConnectedToInternet)))
        #expect(try capabilities(module: unavailable, net: UnusedProfiledNet(), evaluator: true)
            == .failure("capability_unavailable"))
        let typed = CapabilityModule(.failure(ProtectedSourceError(code: .capacityExceeded)))
        #expect(try capabilities(module: typed, evaluator: true) == .failure("capacity_exceeded"))
        let wrongValue = CapabilityModule(.success(.released))
        #expect(try capabilities(module: wrongValue, evaluator: true) == .failure("invalid_result"))
    }
}

// MARK: - eval_v1 through a guest

/// Runs blocking bridge work on a dispatch queue, as the runner does, off the cooperative pool.
private func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(with: Result { try work() }) }
    }
}

/// A plugin that forwards a request buffer to `eval_v1` and copies the answer out with `read_v1`.
private struct EvalGuest: @unchecked Sendable {
    private static let wat = """
        (module
          (import "ito:core/script" "eval_v1" (func $eval (param i32 i32) (result i32)))
          (import "ito:core/script" "read_v1" (func $read (param i32 i32) (result i32)))
          (memory (export "memory") 1)
          (func (export "eval") (param i32 i32) (result i32) local.get 0 local.get 1 call $eval)
          (func (export "read") (param i32 i32) (result i32) local.get 0 local.get 1 call $read))
        """

    let instance: Instance
    let memory: Memory

    init(bridge: WasmBridge) throws {
        let store = Store(engine: Engine())
        let module = try parseWasm(bytes: wat2wasm(Self.wat))
        instance = try module.instantiate(store: store, imports: bridge.buildImports(store: store))
        guard case .memory(let memory)? = instance.exports["memory"] else {
            throw ItoError.wasmTrap("missing memory")
        }
        self.memory = memory
    }

    static func request(source: String, timeoutMs: Int = 1_000, maxOutput: Int = 64) -> String {
        let quoted = String(decoding: (try? JSONSerialization.data(
            withJSONObject: [source], options: [])) ?? Data(), as: UTF8.self).dropFirst().dropLast()
        return #"{"v":1,"source":\#(quoted),"timeout_ms":\#(timeoutMs),"max_output_bytes":\#(maxOutput)}"#
    }

    /// The raw JSON `eval_v1` answers for `json`.
    func evaluate(_ json: String) throws -> [UInt8] {
        let bytes = Array(json.utf8)
        memory.withUnsafeMutableBufferPointer(offset: 0, count: bytes.count) { buffer in
            bytes.withUnsafeBytes { buffer.copyMemory(from: $0) }
        }
        let eval = try #require(instance.exports[function: "eval"])
        let read = try #require(instance.exports[function: "read"])
        let length = try eval([.i32(0), .i32(UInt32(bytes.count))])[0].i32
        let destination: UInt32 = 4096
        #expect(try read([.i32(destination), .i32(length)])[0].i32 == length)
        return memory.withUnsafeMutableBufferPointer(offset: UInt(destination), count: Int(length)) { Array($0) }
    }
}

private func errorCode(_ bytes: [UInt8]) throws -> String? {
    let object = try #require(JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any])
    guard object["ok"] as? Bool == false else { return nil }
    return (object["error"] as? [String: Any])?["code"] as? String
}

private func gateEntered(_ gate: ScriptEvaluationGate) -> (stream: AsyncStream<Void>, release: DispatchSemaphore) {
    let entered = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        _ = try? gate.withPermit(cancellation: ScriptCancellation()) {
            entered.continuation.yield()
            release.wait()
        }
    }
    return (entered.stream, release)
}

private func firstSignal(_ stream: AsyncStream<Void>) async {
    var iterator = stream.makeAsyncIterator()
    _ = await iterator.next()
}

@Suite("eval_v1 import", .timeLimit(.minutes(2)))
struct ProtectedScriptImportTests {
    private func makeBridge(available: Bool = true, gate: ScriptEvaluationGate? = nil) -> (WasmBridge, CallToken) {
        let bridge = WasmBridge()
        let token = CallToken(context: .test)
        bridge.activeCallToken = token
        bridge.scriptEvaluationAvailable = { available }
        if let gate { bridge.scriptGate = gate }
        return (bridge, token)
    }

    @Test func anUnavailableEngineAnswersCapabilityUnavailable() async throws {
        try await offPool(self) { try $0.anUnavailableEngineAnswersCapabilityUnavailableBody() }
    }
    private func anUnavailableEngineAnswersCapabilityUnavailableBody() throws {
        let (bridge, _) = makeBridge(available: false)
        let guest = try EvalGuest(bridge: bridge)
        let answer = try guest.evaluate(EvalGuest.request(source: "'ok'"))
        #expect(try errorCode(answer) == "capability_unavailable")
    }

    @Test func anAvailableEngineEvaluatesAScript() async throws {
        try await offPool(self) { try $0.anAvailableEngineEvaluatesAScriptBody() }
    }
    private func anAvailableEngineEvaluatesAScriptBody() throws {
        let (bridge, _) = makeBridge()
        let guest = try EvalGuest(bridge: bridge)
        let answer = try guest.evaluate(EvalGuest.request(source: "'ok'"))
        let object = try #require(JSONSerialization.jsonObject(with: Data(answer)) as? [String: Any])
        #expect(object["ok"] as? Bool == true)
        let value = try #require(object["value"] as? [String: Any])
        #expect(value["kind"] as? String == "script_result" && value["text"] as? String == "ok")
    }

    @Test func engineFailuresMapToStableCodes() async throws {
        try await offPool(self) { try $0.engineFailuresMapToStableCodesBody() }
    }
    private func engineFailuresMapToStableCodesBody() throws {
        let (bridge, _) = makeBridge()
        let guest = try EvalGuest(bridge: bridge)
        let cases: [(String, String)] = [
            ("const x = ;", "script_syntax"),
            ("throw new Error('private_marker')", "script_exception"),
            ("42", "invalid_result"),
            ("'abcdefghijklmnopqrstuvwxyz'.repeat(10)", "output_limit")
        ]
        for (source, code) in cases {
            let answer = try guest.evaluate(EvalGuest.request(source: source, maxOutput: 16))
            #expect(try errorCode(answer) == code, "\(source)")
            #expect(!String(decoding: answer, as: UTF8.self).contains("private_marker"))
        }
        let spinning = try guest.evaluate(EvalGuest.request(source: "for (;;) {}", timeoutMs: 50))
        #expect(try errorCode(spinning) == "deadline_exceeded")
        let missing = try guest.evaluate(#"{"v":1,"source":"1","timeout_ms":10}"#)
        #expect(try errorCode(missing) == "invalid_request")
        // Version 2 is the native runtime's envelope now; the next one is still unknown.
        let future = try guest.evaluate(#"{"v":3,"source":"1","timeout_ms":10,"max_output_bytes":10}"#)
        #expect(try errorCode(future) == "unsupported_version")
    }

    /// A call queued behind a running evaluation ends as soon as its own call is cancelled, without
    /// waiting for the evaluation ahead of it.
    @Test func cancellingACallWakesItsQueuedEvaluation() async throws {
        let waiting = AsyncStream<Void>.makeStream()
        let gate = ScriptEvaluationGate(willWait: { waiting.continuation.yield() })
        let (entered, release) = gateEntered(gate)
        await firstSignal(entered)

        let (bridge, token) = makeBridge(gate: gate)
        let guest = try EvalGuest(bridge: bridge)
        let call = Task { try await onQueue { try guest.evaluate(EvalGuest.request(source: "'ok'")) } }
        await firstSignal(waiting.stream)
        token.cancel()

        let answer = try await call.value
        #expect(try errorCode(answer) == "cancelled")
        release.signal()
    }

    @Test func aHostCallTerminalOutcomeWakesItsQueuedEvaluationToo() async throws {
        let waiting = AsyncStream<Void>.makeStream()
        let gate = ScriptEvaluationGate(willWait: { waiting.continuation.yield() })
        let (entered, release) = gateEntered(gate)
        await firstSignal(entered)

        let (bridge, token) = makeBridge(gate: gate)
        let guest = try EvalGuest(bridge: bridge)
        let call = Task { try await onQueue { try guest.evaluate(EvalGuest.request(source: "'ok'")) } }
        await firstSignal(waiting.stream)
        token.recordHostCallTimeout(.net)

        let answer = try await call.value
        #expect(try errorCode(answer) == "cancelled")
        release.signal()
    }
}

@Suite("Script evaluation gate", .timeLimit(.minutes(1)))
struct ScriptEvaluationGateTests {
    @Test func aCancelledWaiterWakesWhileTheHolderStillRuns() async throws {
        let waiting = AsyncStream<Void>.makeStream()
        let gate = ScriptEvaluationGate(willWait: { waiting.continuation.yield() })
        let (entered, release) = gateEntered(gate)
        await firstSignal(entered)

        let cancellation = ScriptCancellation()
        let waiter = Task {
            try await onQueue { () throws -> Bool in
                do {
                    try gate.withPermit(cancellation: cancellation) {}
                    return false
                } catch let error as ProtectedSourceError {
                    return error.code == .cancelled
                }
            }
        }
        await firstSignal(waiting.stream)
        cancellation.cancel()
        gate.wakeWaiters()

        // The holder has not been released: the waiter ended only because it was cancelled.
        #expect(try await waiter.value)
        release.signal()
    }

    @Test func aWaiterThatIsNotCancelledRunsOnceTheHolderReleases() async throws {
        let waiting = AsyncStream<Void>.makeStream()
        let gate = ScriptEvaluationGate(willWait: { waiting.continuation.yield() })
        let (entered, release) = gateEntered(gate)
        await firstSignal(entered)

        let waiter = Task { try await onQueue { try gate.withPermit(cancellation: ScriptCancellation()) { 7 } } }
        await firstSignal(waiting.stream)
        gate.wakeWaiters()  // A spurious wake-up must not let it past the holder.
        release.signal()

        #expect(try await waiter.value == 7)
    }

    @Test func anAlreadyCancelledCallNeverEntersTheGate() async throws {
        let gate = ScriptEvaluationGate()
        let cancellation = ScriptCancellation()
        cancellation.cancel()
        #expect(throws: ProtectedSourceError(code: .cancelled)) {
            try gate.withPermit(cancellation: cancellation) { Issue.record("ran") }
        }
    }
}
