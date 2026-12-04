import Foundation
import Testing
@testable import ito_runner

// MARK: - Helpers

/// A profiled net module driven by a closure. It records how many requests reached it.
private final class ScriptedProfiledNet: ProfiledNetModule, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let handler: @Sendable (NetRequestV3) async throws -> NetResponseV3

    init(_ handler: @escaping @Sendable (NetRequestV3) async throws -> NetResponseV3) {
        self.handler = handler
    }

    var calls: Int { lock.withLock { count } }

    func fetch(request: NetRequestV3, context: NetworkOperationContext) async throws -> NetResponseV3 {
        lock.withLock { count += 1 }
        return try await handler(request)
    }
}

/// Suspends until the surrounding task is cancelled, then returns. `AsyncStream` iteration ends
/// with the task's cancellation, so nothing here depends on timing.
private func untilCancelled() async {
    let wait = AsyncStream<Void>.makeStream()
    var iterator = wait.stream.makeAsyncIterator()
    _ = await iterator.next()
}

private let spent = MetaV3(
    transmissions: 2, rateLimitRetriesUsed: 1, challengeRecoveriesUsed: 0, redirects: 3, queueWaitMs: 250)

private func policy(
    fetchKind: FetchKindV3 = .none, initiator: String? = nil,
    referrerPolicy: ReferrerPolicyV3 = .browserDefault, maxRedirects: UInt8 = 5,
    pacing: PacingV3? = nil, transmissions: UInt8 = 1
) -> RequestPolicyV3 {
    RequestPolicyV3(
        fetchKind: fetchKind, initiator: initiator, referrerPolicy: referrerPolicy,
        redirect: .followWithinSite, maxRedirects: maxRedirects, pacing: pacing,
        allowance: AllowanceV3(transmissions: transmissions, rateLimitRetries: 0, challengeRecoveries: 0))
}

private func request(
    _ url: String = "https://example.test/a", method: String = "GET", policy: RequestPolicyV3 = policy()
) -> NetRequestV3 {
    NetRequestV3(request: NetRequest(url: url, method: method, headers: [:], body: nil), policy: policy)
}

private func success(
    body: [UInt8] = [1], finalURL: String = "https://example.test/final"
) -> NetResponseV3 {
    NetResponseV3(status: 200, headers: ["k": "v"], body: body, finalURL: finalURL, meta: spent)
}

/// What the guest's SDK enforces on every v3 answer: a failure has no response and a response has
/// a final URL.
private func isWellFormed(_ response: NetResponseV3) -> Bool {
    (response.failure != nil) == response.finalURL.isEmpty
        && (response.failure == nil || (response.status == 0 && response.body.isEmpty && response.headers.isEmpty))
}

/// Runs blocking bridge work on a dispatch queue, as the runner does, off the cooperative pool.
private func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(with: Result { try work() }) }
    }
}

/// A bridge configured before it reaches the queue and used only there, as in the runner.
private struct ProfiledBridge: @unchecked Sendable {
    let bridge = WasmBridge()
    let token = CallToken(context: .test)

    init(net: any ProfiledNetModule, timeouts: HostCallTimeouts = HostCallTimeouts()) {
        bridge.activeCallToken = token
        bridge.profiledNetModule = net
        bridge.timeouts = timeouts
    }

    func fetch(_ request: NetRequestV3) async throws -> NetResponseV3 {
        try await onQueue { self.bridge.fetchProfiled(request) }
    }

    func fetchBatch(_ requests: [NetRequestV3]) async throws -> [NetResponseV3] {
        try await onQueue { self.bridge.fetchProfiledBatch(requests) }
    }
}

private extension ItoRunner {
    func installProfiledBridge(_ net: any ProfiledNetModule, timeouts: HostCallTimeouts = HostCallTimeouts()) {
        let bridge = WasmBridge()
        bridge.profiledNetModule = net
        bridge.timeouts = timeouts
        self.bridge = bridge
    }

    /// One runner job whose guest work is `work`, so the job's own outcome (the terminal outcome
    /// beating the guest's result) is what the caller sees.
    func profiledJob<T: Sendable>(_ work: @escaping @Sendable (WasmBridge) -> T) async throws -> T {
        guard let bridge else { throw ItoError.wasmTrap("no bridge") }
        return try await performSerialized(context: .test) { work(bridge) }
    }
}

// MARK: - Terminal outcome precedence

@Suite("fetch_v3 / fetch_batch_v3 terminal outcomes", .timeLimit(.minutes(2)))
struct ProfiledNetOutcomeTests {
    /// A module that never answers: it ends only when cancelled, and then reports that as
    /// `CancellationError` (bare, or wrapped with the work it spent), as the module contract asks.
    private static func hanging(wrapped: Bool) -> ScriptedProfiledNet {
        ScriptedProfiledNet { _ in
            await untilCancelled()
            if wrapped { throw ProfiledNetTransportError(underlying: CancellationError(), meta: spent) }
            throw CancellationError()
        }
    }

    /// The watchdog cancels the batch's tasks before it records the timeout. A task that reacts to
    /// that cancellation must not be able to turn the job into a user cancellation, whichever
    /// thread gets there first, so the race is run many times.
    @Test func aBatchTimeoutIsNeverReportedAsACancellation() async throws {
        for iteration in 0..<50 {
            let runner = ItoRunner()
            await runner.installProfiledBridge(
                Self.hanging(wrapped: iteration.isMultiple(of: 2)),
                timeouts: HostCallTimeouts(net: 0.01, webview: 0.01))
            do {
                _ = try await runner.profiledJob { $0.fetchProfiledBatch([request(), request(), request()]) }
                Issue.record("iteration \(iteration): the timed-out job succeeded")
            } catch let error as ItoError {
                #expect(error == .hostCallTimedOut(.net), "iteration \(iteration): \(error)")
            } catch {
                Issue.record("iteration \(iteration): the job ended with \(error)")
            }
        }
    }

    @Test func aBatchTimeoutAnswersEveryElementTimedOutAndRecordsItOnTheCall() async throws {
        for iteration in 0..<20 {
            let bridge = ProfiledBridge(
                net: Self.hanging(wrapped: iteration.isMultiple(of: 2)),
                timeouts: HostCallTimeouts(net: 0.01, webview: 0.01))
            let responses = try await bridge.fetchBatch([request(), request()])
            #expect(responses.map(\.failure) == [.timedOut, .timedOut])
            #expect(responses.allSatisfy(isWellFormed))
            #expect(bridge.token.terminalOutcome == .hostCallTimedOut(.net))
            #expect(!bridge.token.isCancelled)
        }
    }

    @Test func aSingleTimeoutIsNeverReportedAsACancellation() async throws {
        for iteration in 0..<20 {
            let runner = ItoRunner()
            await runner.installProfiledBridge(
                Self.hanging(wrapped: iteration.isMultiple(of: 2)),
                timeouts: HostCallTimeouts(net: 0.01, webview: 0.01))
            do {
                _ = try await runner.profiledJob { $0.fetchProfiled(request()) }
                Issue.record("iteration \(iteration): the timed-out job succeeded")
            } catch let error as ItoError {
                #expect(error == .hostCallTimedOut(.net), "iteration \(iteration): \(error)")
            } catch {
                Issue.record("iteration \(iteration): the job ended with \(error)")
            }
        }
    }

    /// A module may throw `CancellationError` for its own reasons. Only the caller's cancellation
    /// cancels the job; the guest just gets the typed `cancelled` failure it can handle.
    @Test func aCancellationTheCallerDidNotRequestDoesNotCancelTheJob() async throws {
        let net = ScriptedProfiledNet { _ in throw CancellationError() }
        let runner = ItoRunner()
        await runner.installProfiledBridge(net)

        let single = try await runner.profiledJob { $0.fetchProfiled(request()) }
        #expect(single.failure == .cancelled)
        #expect(isWellFormed(single))

        let wrapped = ScriptedProfiledNet { _ in
            throw ProfiledNetTransportError(underlying: CancellationError(), meta: spent)
        }
        await runner.installProfiledBridge(wrapped)
        let wrappedSingle = try await runner.profiledJob { $0.fetchProfiled(request()) }
        #expect(wrappedSingle.failure == .cancelled)
        #expect(wrappedSingle.meta == spent)

        await runner.installProfiledBridge(net)
        let batch = try await runner.profiledJob { $0.fetchProfiledBatch([request(), request()]) }
        #expect(batch.map(\.failure) == [.cancelled, .cancelled])
    }

    @Test func aCancellationTheCallerDidNotRequestLeavesTheCallTokenOpen() async throws {
        let bridge = ProfiledBridge(net: ScriptedProfiledNet { _ in throw CancellationError() })
        _ = try await bridge.fetch(request())
        _ = try await bridge.fetchBatch([request()])
        #expect(bridge.token.terminalOutcome == nil)
        #expect(!bridge.token.isCancelled)
    }

    @Test func theCallersCancellationStillCancelsTheJob() async throws {
        let started = AsyncStream<Void>.makeStream()
        let net = ScriptedProfiledNet { _ in
            started.continuation.yield()
            await untilCancelled()
            throw CancellationError()
        }
        let bridge = ProfiledBridge(net: net)
        let call = Task { try await bridge.fetch(request()) }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        bridge.token.cancel()

        let response = try await call.value
        #expect(response.failure == .cancelled)
        #expect(bridge.token.terminalOutcome == .cancelled)
    }

    // MARK: ProfiledNetTransportError

    private static let outcomes: [(HostNetworkPolicyOutcome, NetFailureV3)] = [
        (.hardUserBlocked, .admissionRefused),
        (.sourceAuthorizationFailure, .admissionRefused),
        (.deferred(.offline), .admissionRefused),
        (.foregroundPermissionRequired, .foregroundRequired)
    ]

    @Test func aTransportErrorIsUnwrappedForItsPolicyOutcomeAndKeepsItsMeta() async throws {
        for (outcome, code) in Self.outcomes {
            let net = ScriptedProfiledNet { _ in throw ProfiledNetTransportError(underlying: outcome, meta: spent) }

            let bridge = ProfiledBridge(net: net)
            let response = try await bridge.fetch(request())
            #expect(response.failure == code)
            #expect(response.meta == spent)
            #expect(isWellFormed(response))
            #expect(bridge.token.terminalOutcome == .policy(outcome))

            let runner = ItoRunner()
            await runner.installProfiledBridge(net)
            do {
                _ = try await runner.profiledJob { $0.fetchProfiled(request()) }
                Issue.record("\(outcome): the refused job succeeded")
            } catch let error as ItoError {
                #expect(error == .networkPolicy(outcome))
            }
        }
    }

    @Test func aWrappedItoErrorPolicyIsUnwrappedToo() async throws {
        let net = ScriptedProfiledNet {
            _ in throw ProfiledNetTransportError(underlying: ItoError.networkPolicy(.hardUserBlocked), meta: spent)
        }
        let bridge = ProfiledBridge(net: net)
        let response = try await bridge.fetch(request())
        #expect(response.failure == .admissionRefused && response.meta == spent)
        #expect(bridge.token.terminalOutcome == .policy(.hardUserBlocked))
    }

    @Test func aBatchElementsWrappedPolicyDecidesTheJobAndTheSiblingsAreCancelled() async throws {
        let net = ScriptedProfiledNet { request in
            if request.request.url.hasSuffix("/refuse") {
                throw ProfiledNetTransportError(underlying: HostNetworkPolicyOutcome.hardUserBlocked, meta: spent)
            }
            await untilCancelled()
            throw CancellationError()
        }
        let runner = ItoRunner()
        await runner.installProfiledBridge(net)
        let bridge = ProfiledBridge(net: net)

        let responses = try await bridge.fetchBatch([
            request("https://example.test/hang"), request("https://example.test/refuse"),
            request("https://example.test/hang")
        ])
        #expect(responses[1].failure == .admissionRefused && responses[1].meta == spent)
        #expect(responses[0].failure == .cancelled && responses[2].failure == .cancelled)
        #expect(bridge.token.terminalOutcome == .policy(.hardUserBlocked))
        #expect(!bridge.token.isCancelled)

        do {
            _ = try await runner.profiledJob {
                $0.fetchProfiledBatch([request("https://example.test/hang"), request("https://example.test/refuse")])
            }
            Issue.record("The refused batch job succeeded")
        } catch let error as ItoError {
            #expect(error == .networkPolicy(.hardUserBlocked))
        }
    }

    @Test func aTransportErrorWithOtherCausesAnswersTheMatchingCodeAndKeepsItsMeta() async throws {
        let timedOut = ScriptedProfiledNet { _ in
            throw ProfiledNetTransportError(underlying: URLError(.timedOut), meta: spent)
        }
        let failed = ScriptedProfiledNet { _ in
            throw ProfiledNetTransportError(underlying: URLError(.notConnectedToInternet), meta: spent)
        }
        let timedOutResponse = try await ProfiledBridge(net: timedOut).fetch(request())
        let failedResponse = try await ProfiledBridge(net: failed).fetch(request())
        #expect(timedOutResponse.failure == .timedOut && timedOutResponse.meta == spent)
        #expect(failedResponse.failure == .network && failedResponse.meta == spent)
        #expect(isWellFormed(timedOutResponse) && isWellFormed(failedResponse))
    }
}

// MARK: - Request profile and response validation

@Suite("fetch_v3 request and response validation", .timeLimit(.minutes(1)))
struct ProfiledNetValidationTests {
    private func pacing() -> PacingV3 {
        PacingV3(permits: 1, windowMs: 1000, minGapMs: 0, jitterMs: 0, maxQueueWaitMs: 1000)
    }

    @Test func pacingIsAnsweredUnavailableWithoutCallingTheModule() async throws {
        let net = ScriptedProfiledNet { _ in success() }
        let bridge = ProfiledBridge(net: net)

        let single = try await bridge.fetch(request(policy: policy(pacing: pacing())))
        #expect(single.failure == .pacingUnavailable)
        #expect(isWellFormed(single))

        let batch = try await bridge.fetchBatch([request(), request(policy: policy(pacing: pacing()))])
        #expect(batch.map(\.failure) == [.pacingUnavailable, .pacingUnavailable])
        #expect(net.calls == 0)
        #expect(bridge.token.terminalOutcome == nil)
    }

    @Test func aNonDefaultProfileIsAnsweredInvalidWithoutCallingTheModule() async throws {
        let net = ScriptedProfiledNet { _ in success() }
        let bridge = ProfiledBridge(net: net)
        let invalid: [RequestPolicyV3] = [
            policy(fetchKind: .document), policy(fetchKind: .xhr),
            policy(referrerPolicy: .noReferrer), policy(referrerPolicy: .originOnly),
            policy(initiator: "https://example.test/"),
            policy(maxRedirects: RequestPolicyV3.maximumRedirects + 1),
            policy(transmissions: 0), policy(transmissions: AllowanceV3.maximumTransmissions + 1)
        ]
        for policy in invalid {
            let single = try await bridge.fetch(request(policy: policy))
            #expect(single.failure == .invalidRequest)
            #expect(isWellFormed(single))
            let batch = try await bridge.fetchBatch([request(), request(policy: policy)])
            #expect(batch.map(\.failure) == [.invalidRequest, .invalidRequest])
        }
        #expect(net.calls == 0)
    }

    @Test func aDefaultProfileReachesTheModule() async throws {
        let net = ScriptedProfiledNet { _ in success() }
        let response = try await ProfiledBridge(net: net).fetch(request())
        #expect(response.failure == nil && response.status == 200 && response.finalURL == "https://example.test/final")
        #expect(net.calls == 1)
    }

    @Test func aSuccessWithoutAFinalURLIsRejected() async throws {
        let net = ScriptedProfiledNet { _ in success(finalURL: "") }
        let bridge = ProfiledBridge(net: net)

        let single = try await bridge.fetch(request())
        #expect(single.failure == .network && single.meta == spent)
        #expect(isWellFormed(single))
        let batch = try await bridge.fetchBatch([request(), request()])
        #expect(batch.map(\.failure) == [.network, .network])
        #expect(batch.allSatisfy(isWellFormed))
    }

    @Test func aFinalURLThatIsNotAnObservedHTTPURLIsRejected() async throws {
        for finalURL in ["ftp://example.test/x", "https://user:pass@example.test/x",
                         "https://example.test/x#fragment", "not a url", "https:///x", "file:///etc/hosts"] {
            let net = ScriptedProfiledNet { _ in success(finalURL: finalURL) }
            let response = try await ProfiledBridge(net: net).fetch(request())
            #expect(response.failure == .network, "\(finalURL)")
            #expect(isWellFormed(response))
        }
        for finalURL in ["https://example.test/x?q=1", "http://example.test/x"] {
            let net = ScriptedProfiledNet { _ in success(finalURL: finalURL) }
            let response = try await ProfiledBridge(net: net).fetch(request())
            #expect(response.failure == nil && response.finalURL == finalURL)
        }
    }

    /// A failure carries no response: the final URL, status, headers and body a module attached to
    /// one are dropped, so the guest never sees a half-failed answer it would refuse.
    @Test func aFailureCarriesNoResponseAndNoFinalURL() async throws {
        let leaky = NetResponseV3(
            status: 200, headers: ["k": "v"], body: [1, 2, 3], finalURL: "https://example.test/final",
            meta: spent, failure: .queueDeadline)
        let net = ScriptedProfiledNet { _ in leaky }
        let bridge = ProfiledBridge(net: net)

        let single = try await bridge.fetch(request())
        #expect(single.failure == .queueDeadline && single.meta == spent)
        #expect(single.finalURL.isEmpty && single.status == 0 && single.body.isEmpty && single.headers.isEmpty)
        #expect(isWellFormed(single))
        let batch = try await bridge.fetchBatch([request(), request()])
        #expect(batch.allSatisfy { $0.failure == .queueDeadline && isWellFormed($0) })
        #expect(bridge.token.terminalOutcome == nil)
    }

    @Test func aBatchBodyBudgetOverflowFailsOnlyTheElementsPastIt() async throws {
        let megabyte = 1024 * 1024
        let net = ScriptedProfiledNet { request in
            success(body: Array(repeating: 7, count: request.request.url.hasSuffix("/small") ? 16 : 17 * megabyte))
        }
        let responses = try await ProfiledBridge(net: net).fetchBatch([
            request("https://example.test/big"), request("https://example.test/big"),
            request("https://example.test/small")
        ])
        #expect(responses.map(\.failure) == [nil, .responseTooLarge, nil])
        #expect(responses[0].body.count == 17 * megabyte && responses[2].body.count == 16)
        #expect(responses.allSatisfy(isWellFormed))
    }

    @Test func resultsKeepRequestOrder() async throws {
        let net = ScriptedProfiledNet { request in
            success(body: Array(request.request.url.utf8), finalURL: request.request.url)
        }
        let urls = (0..<4).map { "https://example.test/\($0)" }
        let responses = try await ProfiledBridge(net: net).fetchBatch(urls.map { request($0) })
        #expect(responses.map(\.finalURL) == urls)
        #expect(responses.map { String(decoding: $0.body, as: UTF8.self) } == urls)
    }
}
