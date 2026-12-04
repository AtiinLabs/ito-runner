import Foundation
import Testing
@testable import ito_runner

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

/// Suspends until the surrounding task is cancelled. Resumes exactly once, by cancellation, even
/// when the task was cancelled before it got here.
private final class CancellationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = lock.withLock { () -> Bool in
                    if cancelled { return true }
                    self.continuation = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                cancelled = true
                defer { self.continuation = nil }
                return self.continuation
            }
            continuation?.resume()
        }
    }
}

private final class NamedProtected: ProtectedSourceModule, @unchecked Sendable {
    let recorder: Recorder
    init(_ recorder: Recorder) { self.recorder = recorder }
    func beginInvocation(context: NetworkOperationContext) { recorder.add("begin protected") }
    func finishInvocation(context: NetworkOperationContext) { recorder.add("finish protected") }
    func call(request: ProtectedRequestV1, context: NetworkOperationContext) async throws -> ProtectedValueV1 {
        .capabilities(features: [])
    }
}

private final class NamedCookie: CookieQueryModule, @unchecked Sendable {
    let recorder: Recorder
    let failure: (any Error)?
    init(_ recorder: Recorder, failure: (any Error)? = nil) { self.recorder = recorder; self.failure = failure }
    func beginInvocation(context: NetworkOperationContext) { recorder.add("begin cookie") }
    func finishInvocation(context: NetworkOperationContext) { recorder.add("finish cookie") }
    func contains(url: String, name: String, context: NetworkOperationContext) async throws -> Bool {
        if let failure { throw failure }
        return false
    }
}

private final class NamedVerification: VerificationModule, @unchecked Sendable {
    let recorder: Recorder
    let behavior: @Sendable () async throws -> VerificationValueV1
    init(_ recorder: Recorder, _ behavior: @escaping @Sendable () async throws -> VerificationValueV1) {
        self.recorder = recorder
        self.behavior = behavior
    }
    func beginInvocation(context: NetworkOperationContext) { recorder.add("begin verify") }
    func finishInvocation(context: NetworkOperationContext) { recorder.add("finish verify") }
    func call(request: VerificationRequestV1, context: NetworkOperationContext) async throws -> VerificationValueV1 {
        try await behavior()
    }
}

private class NamedNet: ProfiledNetModule, ProfiledNetCapabilities, @unchecked Sendable {
    let recorder: Recorder
    var supportsPacing: Bool { false }
    var supportsRequestProfiles: Bool { false }
    init(_ recorder: Recorder) { self.recorder = recorder }
    func beginInvocation(context: NetworkOperationContext) { recorder.add("begin net") }
    func finishInvocation(context: NetworkOperationContext) { recorder.add("finish net") }
    func fetchBatch(
        requests: [NetRequestV3], context: NetworkOperationContext,
        onResult: @escaping @Sendable (Int, Result<NetResponseV3, Error>) -> Void
    ) async throws -> [Result<NetResponseV3, Error>] {
        var results: [Result<NetResponseV3, Error>] = []
        for (index, request) in requests.enumerated() {
            let result: Result<NetResponseV3, Error>
            do { result = .success(try await fetch(request: request, context: context)) } catch { result = .failure(error) }
            onResult(index, result)
            results.append(result)
        }
        return results
    }
    func fetch(request: NetRequestV3, context: NetworkOperationContext) async throws -> NetResponseV3 { .failed(.network) }
}

/// Request 0 is refused while request 1 waits until it is cancelled.
private final class RefusingBatchNet: NamedNet, @unchecked Sendable {
    private let lock = NSLock()
    private var finishedWhenRefusalReturned = false
    private var siblingCompleted = false
    var sawFinishRightAfterRefusal: Bool { lock.withLock { finishedWhenRefusalReturned } }
    var siblingEndedByCancellation: Bool { lock.withLock { siblingCompleted } }

    override func fetchBatch(
        requests: [NetRequestV3], context: NetworkOperationContext,
        onResult: @escaping @Sendable (Int, Result<NetResponseV3, Error>) -> Void
    ) async throws -> [Result<NetResponseV3, Error>] {
        onResult(0, .failure(HostNetworkPolicyOutcome.hardUserBlocked))
        let finished = recorder.all.contains("finish net")
        lock.withLock { finishedWhenRefusalReturned = finished }
        await CancellationGate().wait()
        let cancelled = Task.isCancelled
        lock.withLock { siblingCompleted = cancelled }
        onResult(1, .failure(CancellationError()))
        return [.failure(HostNetworkPolicyOutcome.hardUserBlocked), .failure(CancellationError())]
    }
}

/// Cancellation synchronously reports a policy refusal, including when cancellation arrives before
/// the module starts. A settled watchdog must already own the terminal outcome at this point.
private final class PolicyOnCancellationBatchNet: NamedNet, @unchecked Sendable {
    let reported: AsyncStream<Void>.Continuation
    init(_ recorder: Recorder, reported: AsyncStream<Void>.Continuation) {
        self.reported = reported
        super.init(recorder)
    }

    override func fetchBatch(
        requests: [NetRequestV3], context: NetworkOperationContext,
        onResult: @escaping @Sendable (Int, Result<NetResponseV3, Error>) -> Void
    ) async throws -> [Result<NetResponseV3, Error>] {
        await withTaskCancellationHandler {
            await CancellationGate().wait()
        } onCancel: {
            onResult(0, .failure(HostNetworkPolicyOutcome.foregroundPermissionRequired))
            self.reported.yield()
        }
        throw CancellationError()
    }
}

private final class WrongCountNet: NamedNet, @unchecked Sendable {
    override func fetchBatch(
        requests: [NetRequestV3], context: NetworkOperationContext,
        onResult: @escaping @Sendable (Int, Result<NetResponseV3, Error>) -> Void
    ) async throws -> [Result<NetResponseV3, Error>] {
        [.success(.init(status: 200, headers: [:], body: [], finalURL: "https://example.test/", meta: .none))]
    }
}

private final class ProfilesNet: NamedNet, @unchecked Sendable {
    override var supportsPacing: Bool { true }
    override var supportsRequestProfiles: Bool { true }
}

private func request(
    _ path: String = "a", fetchKind: FetchKindV3 = .none, pacing: PacingV3? = nil
) -> NetRequestV3 {
    NetRequestV3(
        request: NetRequest(url: "https://example.test/\(path)", method: "GET", headers: [:], body: nil),
        policy: RequestPolicyV3(
            fetchKind: fetchKind, redirect: .followWithinSite, maxRedirects: 1, pacing: pacing,
            allowance: AllowanceV3(transmissions: 1, rateLimitRetries: 0, challengeRecoveries: 0)))
}

private let lease = String(repeating: "b", count: 32)
private let generation = String(repeating: "a", count: 32)

private func json(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }
private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

private func code(_ work: () throws -> Void) -> ProtectedSourceErrorCode? {
    do { try work(); return nil } catch let error as ProtectedSourceError { return error.code } catch { return nil }
}

@Suite("Protected phase two review fixes", .timeLimit(.minutes(2)))
struct ProtectedPhaseTwoReviewTests {
    // MARK: Batch policy precedence

    @Test func aRefusedElementDecidesTheJobAtOnceAndCancelsItsSibling() async throws {
        let recorder = Recorder(), net = RefusingBatchNet(recorder)
        nonisolated(unsafe) let bridge = WasmBridge()
        bridge.profiledNetModule = net
        let runner = ItoRunner()
        await runner.setBridgeForTesting(bridge)
        let responses = ResponseBox()
        do {
            try await runner.performSerialized(context: .test) {
                responses.set(bridge.fetchProfiledBatch([request("0"), request("1")]))
            }
            Issue.record("The refused job succeeded")
        } catch let error as ItoError {
            #expect(error == .networkPolicy(.hardUserBlocked))
        }
        #expect(net.sawFinishRightAfterRefusal)
        #expect(net.siblingEndedByCancellation)
        #expect(recorder.all == ["begin net", "finish net"])
        #expect(responses.get().map(\.failure) == [.admissionRefused, .cancelled])
    }

    @Test func aWatchdogOwnsSettlementBeforeRevocationCanReportPolicy() {
        let token = CallToken(context: .test)
        let cell = HostCallCell<Void>(timeout: (token, .net))
        let recorder = Recorder()
        token.addCancellationObserver {
            // Deterministically run in the exact settlement/revocation boundary, before finish()
            // returns or any host work is cancelled. The cell lock must not be held by observers.
            let admitted = cell.recordPolicyIfPending(.foregroundPermissionRequired, token: token)
            recorder.add(admitted ? "policy admitted" : "policy rejected")
        }
        cell.finish(.timedOut)
        #expect(recorder.all == ["policy rejected"])
        #expect(token.terminalOutcome == .hostCallTimedOut(.net))
        #expect(!cell.recordPolicyIfPending(.hardUserBlocked, token: token))
    }

    @Test func aPolicyReportedBeforeWatchdogSettlementStillWins() {
        let token = CallToken(context: .test)
        let cell = HostCallCell<Void>(timeout: (token, .net))
        #expect(cell.recordPolicyIfPending(.foregroundPermissionRequired, token: token))
        cell.finish(.timedOut)
        #expect(token.terminalOutcome == .policy(.foregroundPermissionRequired))
    }

    @Test func aBatchReportingPolicyFromItsCancellationHandlerCannotReplaceItsWatchdog() async throws {
        let recorder = Recorder()
        let reported = AsyncStream<Void>.makeStream()
        nonisolated(unsafe) let bridge = WasmBridge()
        bridge.timeouts = HostCallTimeouts(net: 0.01)
        bridge.profiledNetModule = PolicyOnCancellationBatchNet(recorder, reported: reported.continuation)
        let runner = ItoRunner()
        await runner.setBridgeForTesting(bridge)
        let responses = ResponseBox()
        do {
            try await runner.performSerialized(context: .test) {
                responses.set(bridge.fetchProfiledBatch([request("0"), request("1")]))
            }
            Issue.record("The timed-out batch succeeded")
        } catch let error as ItoError {
            #expect(error == .hostCallTimedOut(.net))
        }
        // Observe that the callback actually ran, not just that the watchdog returned first.
        var iterator = reported.stream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(responses.get().map(\.failure) == [.timedOut, .timedOut])
        #expect(recorder.all == ["begin net", "finish net"])
    }

    @Test func aBatchWithTheWrongResultCountFails() {
        let bridge = WasmBridge()
        bridge.activeCallToken = CallToken(context: .test)
        bridge.profiledNetModule = WrongCountNet(Recorder())
        #expect(bridge.fetchProfiledBatch([request("0"), request("1")]).map(\.failure) == [.network, .network])
    }

    // MARK: Lifecycle

    @Test func finishRunsInReverseOrderOfBeginAcrossDistinctModules() async throws {
        let recorder = Recorder()
        nonisolated(unsafe) let bridge = WasmBridge()
        bridge.protectedSourceModule = NamedProtected(recorder)
        bridge.cookieQueryModule = NamedCookie(recorder)
        bridge.verificationModule = NamedVerification(recorder) { .released }
        bridge.profiledNetModule = NamedNet(recorder)
        let runner = ItoRunner()
        await runner.setBridgeForTesting(bridge)
        try await runner.performSerialized(context: .test) {}
        #expect(recorder.all == [
            "begin protected", "begin cookie", "begin verify", "begin net",
            "finish net", "finish verify", "finish cookie", "finish protected"
        ])
    }

    @Test func aPolicyRefusalFromTheVerificationModuleFinishesOnceAndReachesTheGuestAsForegroundRequired() async throws {
        let recorder = Recorder()
        nonisolated(unsafe) let bridge = WasmBridge()
        bridge.verificationModule = NamedVerification(recorder) { throw HostNetworkPolicyOutcome.foregroundPermissionRequired }
        let runner = ItoRunner()
        await runner.setBridgeForTesting(bridge)
        let answer = ResponseBox()
        do {
            try await runner.performSerialized(context: .test) {
                answer.setText(json(bridge.verificationCall(bytes(
                    #"{"v":1,"op":"acquire","site":"https://comix.to","scope":"waf","observed":null}"#))))
            }
            Issue.record("The refused job succeeded")
        } catch let error as ItoError {
            #expect(error == .networkPolicy(.foregroundPermissionRequired))
        }
        #expect(answer.text.contains("foreground_required"))
        #expect(recorder.all == ["begin verify", "finish verify"])
    }

    @Test func aPolicyRefusalFromTheCookieModuleFinishesOnce() async throws {
        let recorder = Recorder()
        nonisolated(unsafe) let bridge = WasmBridge()
        bridge.cookieQueryModule = NamedCookie(recorder, failure: HostNetworkPolicyOutcome.hardUserBlocked)
        let runner = ItoRunner()
        await runner.setBridgeForTesting(bridge)
        do {
            try await runner.performSerialized(context: .test) {
                _ = bridge.cookieCall(bytes(#"{"v":1,"op":"contains","url":"https://comix.to/","name":"waf_pass"}"#))
            }
            Issue.record("The refused job succeeded")
        } catch let error as ItoError {
            #expect(error == .networkPolicy(.hardUserBlocked))
        }
        #expect(recorder.all == ["begin cookie", "finish cookie"])
    }

    @Test func aVerificationTimeoutIsReportedAsWebviewAndFinishesOnce() async throws {
        let recorder = Recorder()
        let gate = CancellationGate()
        nonisolated(unsafe) let bridge = WasmBridge()
        bridge.timeouts = HostCallTimeouts(verification: 0.05)
        bridge.verificationModule = NamedVerification(recorder) { await gate.wait(); throw CancellationError() }
        let runner = ItoRunner()
        await runner.setBridgeForTesting(bridge)
        let answer = ResponseBox()
        do {
            try await runner.performSerialized(context: .test) {
                answer.setText(json(bridge.verificationCall(bytes(
                    #"{"v":1,"op":"status","site":"https://comix.to","scope":"waf"}"#))))
            }
            Issue.record("The timed-out job succeeded")
        } catch let error as ItoError {
            #expect(error == .hostCallTimedOut(.webview))
        }
        #expect(answer.text.contains("deadline_exceeded"))
        #expect(recorder.all == ["begin verify", "finish verify"])
        #expect(HostCallTimeouts().verification == 330)
    }

    // MARK: Capabilities and pacing

    @Test func aNetModuleWithoutProfileSupportRefusesPacingAndProfiles() {
        let bridge = WasmBridge()
        bridge.activeCallToken = CallToken(context: .test)
        bridge.scriptEvaluationAvailable = { false }
        bridge.profiledNetModule = NamedNet(Recorder())
        let pacing = PacingV3(permits: 1, windowMs: 1000, minGapMs: 0, jitterMs: 0, maxQueueWaitMs: 0)
        #expect(bridge.fetchProfiled(request(pacing: pacing)).failure == .pacingUnavailable)
        #expect(bridge.fetchProfiled(request(fetchKind: .xhr)).failure == .invalidRequest)
        let features = json(bridge.protectedCall(bytes(#"{"v":1,"op":"capabilities"}"#)))
        #expect(features.contains("net_v3") && !features.contains("pacing_v1") && !features.contains("request_profile_v1"))
        bridge.profiledNetModule = ProfilesNet(Recorder())
        let supported = json(bridge.protectedCall(bytes(#"{"v":1,"op":"capabilities"}"#)))
        #expect(supported.contains("pacing_v1") && supported.contains("request_profile_v1"))
    }

    // MARK: Wire

    @Test func verificationValuesEncodeToTheirFixtures() throws {
        let site = "https://comix.to"
        #expect(json(try VerificationWire.encodeSuccess(.status(generation: nil), request: .status(site: site, scope: "waf")))
            == #"{"ok":true,"v":1,"value":{"generation":null,"kind":"status"}}"#)
        let complete = VerificationRequestV1.complete(
            lease: lease, ack: .init(status: 200, success: true), requireCookie: .init(url: "https://comix.to/", name: "waf_pass"))
        #expect(json(try VerificationWire.encodeSuccess(.verified(generation: generation, persisted: false), request: complete))
            == "{\"ok\":true,\"v\":1,\"value\":{\"generation\":\"\(generation)\",\"kind\":\"verified\",\"persisted\":false}}")
        #expect(json(try VerificationWire.encodeSuccess(.released, request: .fail(lease: lease, reason: .cookieMissing)))
            == #"{"ok":true,"v":1,"value":{"kind":"released"}}"#)
        #expect(json(try VerificationWire.encodeSuccess(.lease(id: lease, expiresInMilliseconds: 300_000), request: .acquire(site: site, scope: "waf", observed: nil)))
            == "{\"ok\":true,\"v\":1,\"value\":{\"expires_in_ms\":300000,\"kind\":\"lease\",\"lease\":\"\(lease)\"}}")
        #expect(code { _ = try VerificationWire.encodeSuccess(.verified(generation: generation, persisted: nil), request: complete) } == .invalidResult)
        #expect(code { _ = try VerificationWire.encodeSuccess(.released, request: complete) } == .invalidResult)
    }

    @Test func urlValidationMatchesTheSDKByteForByte() {
        let valid = [
            "https://example.test/", "https://example.test", "https://a.b:8443/x?y#z", "https://[::1]:443/",
            "https://example.test/é", "https://x:000080/", "https://example.test?q"
        ]
        let invalid = [
            "http://x/", "https://", "https:///x", "https://user@x/", "https://x /", "https://x\\y",
            "https://exämple.test/", "https://x:/", "https://x:65536/", "https://x:80a/", "https://[::1/",
            "https://[zz]/", "https://exa_mple.test/", "https://x/\u{7f}", "https://x/\n", "https://x:1:2/",
            "https://[::1]x/", "https://x/\\", "HTTPS://x/", "https://x/\u{1}"
        ]
        for url in valid { #expect(ProtectedSourceWire.validHTTPSURL(url), "\(url)") }
        for url in invalid { #expect(!ProtectedSourceWire.validHTTPSURL(url), "\(url)") }
    }

    @Test func aSiteIsABareHTTPSOrigin() {
        for site in ["https://comix.to", "https://comix.to/", "https://comix.to:8443"] {
            #expect(ProtectedSourceWire.validSite(site), "\(site)")
        }
        for site in ["https://comix.to/x", "https://comix.to/?a", "https://comix.to//", "https://comix.to#f", "http://comix.to"] {
            #expect(!ProtectedSourceWire.validSite(site), "\(site)")
        }
        #expect(code { _ = try VerificationWire.decodeRequest(bytes(#"{"v":1,"op":"status","site":"https://comix.to/x","scope":"waf"}"#)) } == .invalidRequest)
    }

    @Test func turnstileActionAndCdataFollowCloudflaresLimits() throws {
        func solve(action: String?, cdata: String?) -> ProtectedSourceErrorCode? {
            func literal(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
            let text = "{\"v\":1,\"op\":\"solve_turnstile\",\"lease\":\"\(lease)\",\"challenge_url\":\"https://comix.to/c\",\"site_key\":\"key\",\"action\":\(literal(action)),\"cdata\":\(literal(cdata))}"
            return code { _ = try VerificationWire.decodeRequest(bytes(text)) }
        }
        #expect(solve(action: nil, cdata: nil) == nil)
        #expect(solve(action: String(repeating: "a", count: 32), cdata: String(repeating: "c-_", count: 85)) == nil)
        #expect(solve(action: String(repeating: "a", count: 33), cdata: nil) == .invalidRequest)
        #expect(solve(action: nil, cdata: String(repeating: "c", count: 256)) == .invalidRequest)
        #expect(solve(action: "a b", cdata: nil) == .invalidRequest)
        #expect(solve(action: nil, cdata: "é") == .invalidRequest)
    }

    @Test func cooldownHintsAreClampedAndOnlyForCooldownCodes() throws {
        #expect(ProtectedSourceError(code: .verificationCooldown, retryAfterMilliseconds: 999_999).retryAfterMilliseconds == 30_000)
        #expect(ProtectedSourceError(code: .cacheCooldown, retryAfterMilliseconds: 31_000).retryAfterMilliseconds == 30_000)
        #expect(ProtectedSourceError(code: .cacheCooldown, retryAfterMilliseconds: 1_500).retryAfterMilliseconds == 1_500)
        #expect(ProtectedSourceError(code: .invalidRequest, retryAfterMilliseconds: 5).retryAfterMilliseconds == nil)
        #expect(json(try ProtectedSourceWire.encodeFailure(.init(code: .cacheCooldown, retryAfterMilliseconds: 1 << 40)))
            == #"{"error":{"code":"cache_cooldown","retry_after_ms":30000},"ok":false,"v":1}"#)
    }

    @Test func anUnknownCookieOperationIsReportedBeforeTheKeySetIsChecked() {
        #expect(code { _ = try CookieQueryWire.decodeRequest(bytes(#"{"v":1,"op":"nope"}"#)) } == .unsupportedOperation)
        #expect(code { _ = try CookieQueryWire.decodeRequest(bytes(#"{"v":1,"op":"contains"}"#)) } == .invalidRequest)
    }
}

private final class ResponseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [NetResponseV3] = []
    private var value = ""
    func set(_ responses: [NetResponseV3]) { lock.withLock { self.responses = responses } }
    func get() -> [NetResponseV3] { lock.withLock { responses } }
    func setText(_ text: String) { lock.withLock { value = text } }
    var text: String { lock.withLock { value } }
}

extension ItoRunner {
    fileprivate func setBridgeForTesting(_ bridge: WasmBridge) { self.bridge = bridge }
}
