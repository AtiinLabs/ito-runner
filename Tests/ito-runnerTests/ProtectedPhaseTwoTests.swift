import Foundation
import Testing
import WAT
import WasmKit
@testable import ito_runner

private final class PhaseTwoModules: CookieQueryModule, VerificationModule, ProfiledNetModule, ProfiledNetCapabilities, @unchecked Sendable {
    let supportsPacing = true
    let supportsRequestProfiles = true
    private let lock = NSLock()
    private var events: [String] = []
    var log: [String] { lock.withLock { events } }
    func beginInvocation(context: NetworkOperationContext) { lock.withLock { events.append("begin") } }
    func finishInvocation(context: NetworkOperationContext) { lock.withLock { events.append("finish") } }
    func contains(url: String, name: String, context: NetworkOperationContext) async throws -> Bool { true }
    func call(request: VerificationRequestV1, context: NetworkOperationContext) async throws -> VerificationValueV1 {
        throw ProtectedSourceError(code: .foregroundRequired)
    }
    func fetch(request: NetRequestV3, context: NetworkOperationContext) async throws -> NetResponseV3 { .failed(.network) }
    func fetchBatch(
        requests: [NetRequestV3], context: NetworkOperationContext,
        onResult: @escaping @Sendable (Int, Result<NetResponseV3, Error>) -> Void
    ) async throws -> [Result<NetResponseV3, Error>] {
        lock.withLock { events.append("batch") }
        return requests.enumerated().map { index, request in
            .success(.init(status: Int32(200 + index), headers: [:], body: [], finalURL: request.request.url, meta: .none))
        }
    }
}

private extension ItoRunner {
    func installPhaseTwo(_ module: PhaseTwoModules) {
        let bridge = WasmBridge()
        bridge.cookieQueryModule = module
        bridge.verificationModule = module
        bridge.profiledNetModule = module
        self.bridge = bridge
    }
    func phaseTwoJob(_ work: @escaping @Sendable (WasmBridge) throws -> Void) async throws {
        let bridge = self.bridge!
        try await performSerialized(context: .test) { try work(bridge) }
    }
}

@Suite("Protected phase two")
struct ProtectedPhaseTwoTests {
    private let id = String(repeating: "a", count: 32)
    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    @Test func cookieFixtureAndStrictParsing() throws {
        let request = try CookieQueryWire.decodeRequest(bytes(#"{"v":1,"op":"contains","url":"https://comix.to/","name":"waf_pass"}"#))
        #expect(request.url == "https://comix.to/" && request.name == "waf_pass")
        #expect(String(decoding: try CookieQueryWire.encodeSuccess(true), as: UTF8.self) == #"{"ok":true,"v":1,"value":{"kind":"cookie_presence","present":true}}"#)
        for text in [
            #"{"v":1,"op":"contains","url":"https://example.test/","name":"x","extra":0}"#,
            #"{"v":1,"op":"contains","url":"https://example.test/","name":"x","name":"y"}"#,
            #"{"v":true,"op":"contains","url":"https://example.test/","name":"x"}"#,
            #"{"v":1,"op":"contains","url":"http://example.test/","name":"x"}"#,
            #"{"v":1,"op":"contains","url":"https://example.test/","name":"bad name"}"#
        ] { #expect(throws: ProtectedSourceError.self) { try CookieQueryWire.decodeRequest(bytes(text)) } }
    }

    @Test func verificationFixturesAndStrictParsing() throws {
        let request = try VerificationWire.decodeRequest(bytes(#"{"v":1,"op":"acquire","site":"https://comix.to","scope":"waf","observed":null}"#))
        #expect(request == .acquire(site: "https://comix.to", scope: "waf", observed: nil))
        let response = try VerificationWire.encodeSuccess(.verified(generation: id, persisted: nil), request: request)
        #expect(String(decoding: response, as: UTF8.self) == "{\"ok\":true,\"v\":1,\"value\":{\"generation\":\"\(id)\",\"kind\":\"verified\"}}")
        #expect(throws: ProtectedSourceError.self) {
            try VerificationWire.encodeSuccess(.verified(generation: id, persisted: true), request: request)
        }
        for text in [
            #"{"v":1,"op":"acquire","site":"https://comix.to","scope":"waf"}"#,
            #"{"v":1,"op":"status","site":"https://comix.to","scope":"INVALID"}"#,
            #"{"v":1,"op":"status","site":"https://comix.to","scope":"waf","scope":"x"}"#,
            #"{"v":1,"op":"status","site":"https://comix.to","scope":"waf","extra":0}"#
        ] { #expect(throws: ProtectedSourceError.self) { try VerificationWire.decodeRequest(bytes(text)) } }
        #expect(!String(reflecting: VerificationValueV1.turnstileToken(token: "secret-token")).contains("secret-token"))
        #expect(!String(reflecting: VerificationRequestV1.status(site: "secret-url", scope: "waf")).contains("secret-url"))
        #expect(String(decoding: try ProtectedSourceWire.encodeFailure(.init(code: .verificationCooldown, retryAfterMilliseconds: 30000)), as: UTF8.self) == #"{"error":{"code":"verification_cooldown","retry_after_ms":30000},"ok":false,"v":1}"#)
    }

    @Test func capabilitiesAreComposedFromInjectedModules() throws {
        let bridge = WasmBridge()
        bridge.activeCallToken = CallToken(context: .test)
        bridge.scriptEvaluationAvailable = { false }
        let input = bytes(#"{"v":1,"op":"capabilities"}"#)
        #expect(!String(decoding: bridge.protectedCall(input), as: UTF8.self).contains("cookie_query_v1"))
        let modules = PhaseTwoModules()
        bridge.cookieQueryModule = modules; bridge.verificationModule = modules; bridge.profiledNetModule = modules
        let response = String(decoding: bridge.protectedCall(input), as: UTF8.self)
        for feature in ["cookie_query_v1", "verification_v1", "pacing_v1", "request_profile_v1", "net_v3"] {
            #expect(response.contains(feature))
        }
    }

    @Test func foregroundRequiredClaimsTerminalOutcome() {
        let bridge = WasmBridge(), module = PhaseTwoModules()
        let token = CallToken(context: .test)
        bridge.activeCallToken = token; bridge.verificationModule = module
        let result = bridge.verificationCall(bytes(#"{"v":1,"op":"acquire","site":"https://comix.to","scope":"waf","observed":null}"#))
        #expect(String(decoding: result, as: UTF8.self).contains("foreground_required"))
        #expect(token.terminalOutcome == .policy(.foregroundPermissionRequired))
    }

    @Test func lifecycleFinishesOnceForSuccessErrorAndCancellation() async throws {
        for fail in [false, true] {
            let runner = ItoRunner(), module = PhaseTwoModules()
            await runner.installPhaseTwo(module)
            do { try await runner.phaseTwoJob { _ in if fail { throw ItoError.wasmTrap("test") } } } catch {}
            #expect(module.log == ["begin", "begin", "begin", "finish", "finish", "finish"])
        }
        let runner = ItoRunner(), module = PhaseTwoModules()
        await runner.installPhaseTwo(module)
        let entered = AsyncStream<Void>.makeStream(), release = DispatchSemaphore(value: 0)
        let task = Task {
            try await runner.phaseTwoJob { _ in entered.continuation.yield(); release.wait() }
        }
        var iterator = entered.stream.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        #expect(module.log == ["begin", "begin", "begin", "finish", "finish", "finish"])
        release.signal()
        do { try await task.value; Issue.record("cancelled invocation succeeded") } catch is CancellationError {} catch { Issue.record("unexpected error") }
        #expect(module.log.count == 6)
    }

    @Test func pacingPassesOnlyWhenSupportedAndBatchUsesOverrideInOrder() throws {
        let bridge = WasmBridge(), module = PhaseTwoModules()
        bridge.activeCallToken = CallToken(context: .test)
        func request(_ index: Int, wait: UInt32 = 1000, permits: UInt32 = 2) -> NetRequestV3 {
            .init(request: .init(url: "https://example.test/\(index)", method: "GET", headers: [:], body: nil),
                policy: .init(fetchKind: .xhr, initiator: "https://example.test/", redirect: .followWithinSite, maxRedirects: 2,
                    pacing: .init(permits: permits, windowMs: 1000, minGapMs: 1, jitterMs: 1, maxQueueWaitMs: wait),
                    allowance: .init(transmissions: 1, rateLimitRetries: 0, challengeRecoveries: 0)))
        }
        #expect(bridge.fetchProfiled(request(0)).failure == .pacingUnavailable)
        bridge.profiledNetModule = module
        #expect(bridge.profileFailure(request(0)) == nil)
        #expect(bridge.profileFailure(request(0, permits: 11)) == .invalidRequest)
        let result = bridge.fetchProfiledBatch([request(0), request(1), request(2)])
        #expect(result.map(\.status) == [200,201,202])
        #expect(result.map(\.finalURL) == ["https://example.test/0", "https://example.test/1", "https://example.test/2"])
        #expect(module.log == ["batch"])
        #expect(bridge.fetchProfiledBatch([request(0, wait: 60000), request(1, wait: 60000)]).allSatisfy { $0.failure == .invalidRequest })
    }

    @Test(arguments: ["cookies", "verify"]) func newImportsCheckMemoryAndClearPending(module: String) throws {
        let bridge = WasmBridge(), store = Store(engine: Engine())
        bridge.activeCallToken = CallToken(context: .test)
        let wat = """
        (module
          (import "ito:core/\(module)" "call_v1" (func $call (param i32 i32) (result i32)))
          (import "ito:core/\(module)" "read_v1" (func $read (param i32 i32) (result i32)))
          (memory (export "memory") 1)
          (func (export "call") (param i32 i32) (result i32) local.get 0 local.get 1 call $call)
          (func (export "read") (param i32 i32) (result i32) local.get 0 local.get 1 call $read))
        """
        let instance = try parseWasm(bytes: wat2wasm(wat)).instantiate(store: store, imports: bridge.buildImports(store: store))
        let call = try #require(instance.exports[function: "call"]), read = try #require(instance.exports[function: "read"])
        #expect(throws: (any Error).self) { _ = try call([.i32(65530), .i32(100)]) }
        let size = try call([.i32(0), .i32(0)])[0].i32
        #expect(throws: (any Error).self) { _ = try read([.i32(65536 - size + 1), .i32(size)]) }
        #expect(try read([.i32(0), .i32(size - 1)])[0].i32 == UInt32(bitPattern: -2))
        #expect(try read([.i32(65536 - size), .i32(size)])[0].i32 == size)
        #expect(try read([.i32(0), .i32(size)])[0].i32 == UInt32(bitPattern: -1))
        _ = try call([.i32(0), .i32(0)])
        bridge.clearOperationState()
        #expect(bridge.operationStateIsClear)
        #expect(try read([.i32(0), .i32(size)])[0].i32 == UInt32(bitPattern: -1))
    }
}
