import Foundation

// MARK: - Profiled Net Module (net v3)

/// Host transport behind `ito:core/net.{fetch_v3,fetch_batch_v3}`.
///
/// Additive to `NetModule`: the v1 wire (`NetRequest`/`NetResponse`) is untouched. v3 reports the
/// host-observed final URL, enforces an explicit redirect policy and a per-call transmission
/// allowance, and reports failures as typed codes instead of a spoofable header.
///
/// Authority comes from `context`, never from the guest. Throw `HostNetworkPolicyOutcome` (or
/// `ItoError.networkPolicy`) for authoritative admission refusal and `CancellationError` for
/// cancellation, exactly as `NetModule`; the runner records those even if the DTO also carries a
/// failure. A module that cannot honour a non-default field must answer `NetFailureV3.invalidRequest`
/// (profiles, `request_profile_v1`) or `.pacingUnavailable` (`pacing_v1`); it never accepts and
/// ignores one.
///
/// `finishInvocation` and any cancellation observer a module registers on a call's token run synchronously
/// on the thread that cancels the call or records its outcome, which may hold a runner lock (the `"v": 2`
/// script transport records outcomes under its own). They must not block: cancel, signal, return.
public protocol ProfiledNetModule: Sendable {
    func beginInvocation(context: NetworkOperationContext)
    func finishInvocation(context: NetworkOperationContext)
    func fetch(request: NetRequestV3, context: NetworkOperationContext) async throws -> NetResponseV3
    /// Runs a batch of 1...4 requests as one call; the host enqueues in index order before awaiting any.
    ///
    /// Returns exactly one result per request, in index order. `onResult` must be called, in any order,
    /// as soon as an element finishes, so the runner can act on a policy refusal immediately. Once the
    /// task is cancelled (by the runner, after a policy refusal or the caller's cancellation) return
    /// promptly: unfinished elements are reported as failures such as `CancellationError`. A count other
    /// than `requests.count` fails the batch.
    func fetchBatch(
        requests: [NetRequestV3], context: NetworkOperationContext,
        onResult: @escaping @Sendable (Int, Result<NetResponseV3, Error>) -> Void
    ) async throws -> [Result<NetResponseV3, Error>]
}

public protocol ProfiledNetCapabilities {
    var supportsPacing: Bool { get }
    var supportsRequestProfiles: Bool { get }
}

public extension ProfiledNetModule {
    func beginInvocation(context: NetworkOperationContext) {}
    func finishInvocation(context: NetworkOperationContext) {}

    func fetchBatch(
        requests: [NetRequestV3], context: NetworkOperationContext,
        onResult: @escaping @Sendable (Int, Result<NetResponseV3, Error>) -> Void
    ) async throws -> [Result<NetResponseV3, Error>] {
        await withTaskGroup(of: (Int, Result<NetResponseV3, Error>).self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask {
                    do { return (index, .success(try await fetch(request: request, context: context))) }
                    catch { return (index, .failure(error)) }
                }
            }
            var results = [Result<NetResponseV3, Error>](repeating: .failure(CancellationError()), count: requests.count)
            for await (index, result) in group {
                results[index] = result
                onResult(index, result)
            }
            return results
        }
    }
}

/// What a request is, so a host can describe it like a browser would. Wire: `i32`.
public enum FetchKindV3: Int32, Codable, Sendable, PostcardEnumMarker {
    case none = 0
    case document = 1
    case script = 2
    case xhr = 3
    case image = 4
}

/// How `Referer` is derived. Wire: `i32`.
public enum ReferrerPolicyV3: Int32, Codable, Sendable, PostcardEnumMarker {
    case browserDefault = 0
    case noReferrer = 1
    case originOnly = 2
}

/// Which redirects the host follows. Wire: `i32`.
public enum RedirectModeV3: Int32, Codable, Sendable, PostcardEnumMarker {
    /// Follow only https targets without userinfo inside the source's declared site partitions.
    case followWithinSite = 0
    /// Follow nothing: the guest receives the 3xx response itself.
    case refuse = 1
    /// Follow every redirect the existing trust and policy gates allow.
    case followAny = 2
}

/// Typed response failure. Wire: `Option<i32>` on `NetResponseV3`.
public enum NetFailureV3: Int32, Codable, Sendable, PostcardEnumMarker {
    case network = 1
    case cancelled = 2
    case timedOut = 3
    case admissionRefused = 4
    case budgetExhausted = 5
    case queueDeadline = 6
    case responseTooLarge = 7
    case invalidRequest = 8
    case foregroundRequired = 9
    case redirectRefused = 10
    case pacingUnavailable = 11
}

/// Request pacing. Present only with `pacing_v1`; a host without it answers failure 11.
public struct PacingV3: Codable, Sendable, Equatable {
    public let permits: UInt32
    public let windowMs: UInt32
    public let minGapMs: UInt32
    public let jitterMs: UInt32
    public let maxQueueWaitMs: UInt32

    public init(permits: UInt32, windowMs: UInt32, minGapMs: UInt32, jitterMs: UInt32, maxQueueWaitMs: UInt32) {
        self.permits = permits
        self.windowMs = windowMs
        self.minGapMs = minGapMs
        self.jitterMs = jitterMs
        self.maxQueueWaitMs = maxQueueWaitMs
    }
}

/// What one call may spend. The plugin owns the totals; the host enforces these per call.
public struct AllowanceV3: Codable, Sendable, Equatable {
    /// Original transmissions the host may make for this call (1...6), retries included.
    public let transmissions: UInt8
    /// Automatic 429 retries (0...2).
    public let rateLimitRetries: UInt8
    /// Automatic challenge recoveries (0...1).
    public let challengeRecoveries: UInt8

    public static let maximumTransmissions: UInt8 = 6
    public static let maximumRateLimitRetries: UInt8 = 2
    public static let maximumChallengeRecoveries: UInt8 = 1

    public init(transmissions: UInt8, rateLimitRetries: UInt8, challengeRecoveries: UInt8) {
        self.transmissions = transmissions
        self.rateLimitRetries = rateLimitRetries
        self.challengeRecoveries = challengeRecoveries
    }
}

/// Per-request policy. Field order is the wire order.
public struct RequestPolicyV3: Codable, Sendable, Equatable {
    public let fetchKind: FetchKindV3
    /// An https URL inside the site partition. Needs `request_profile_v1`.
    public let initiator: String?
    public let referrerPolicy: ReferrerPolicyV3
    public let redirect: RedirectModeV3
    /// Hops the host may follow (0...10).
    public let maxRedirects: UInt8
    public let pacing: PacingV3?
    public let allowance: AllowanceV3

    public static let maximumRedirects: UInt8 = 10

    public init(
        fetchKind: FetchKindV3 = .none, initiator: String? = nil,
        referrerPolicy: ReferrerPolicyV3 = .browserDefault,
        redirect: RedirectModeV3, maxRedirects: UInt8, pacing: PacingV3? = nil,
        allowance: AllowanceV3
    ) {
        self.fetchKind = fetchKind
        self.initiator = initiator
        self.referrerPolicy = referrerPolicy
        self.redirect = redirect
        self.maxRedirects = maxRedirects
        self.pacing = pacing
        self.allowance = allowance
    }
}

public struct NetRequestV3: Codable, Sendable {
    public let request: NetRequest
    public let policy: RequestPolicyV3

    public init(request: NetRequest, policy: RequestPolicyV3) {
        self.request = request
        self.policy = policy
    }
}

/// What the call actually consumed, never an echo of the allowance.
public struct MetaV3: Codable, Sendable, Equatable {
    public let transmissions: UInt8
    public let rateLimitRetriesUsed: UInt8
    public let challengeRecoveriesUsed: UInt8
    /// Redirect hops followed by the last attempt.
    public let redirects: UInt8
    public let queueWaitMs: UInt32

    public static let none = MetaV3(
        transmissions: 0, rateLimitRetriesUsed: 0, challengeRecoveriesUsed: 0, redirects: 0, queueWaitMs: 0)

    public init(
        transmissions: UInt8, rateLimitRetriesUsed: UInt8, challengeRecoveriesUsed: UInt8,
        redirects: UInt8, queueWaitMs: UInt32
    ) {
        self.transmissions = transmissions
        self.rateLimitRetriesUsed = rateLimitRetriesUsed
        self.challengeRecoveriesUsed = challengeRecoveriesUsed
        self.redirects = redirects
        self.queueWaitMs = queueWaitMs
    }
}

public struct NetResponseV3: Codable, Sendable {
    public let status: Int32
    @PostcardMapCoded public var headers: [String: String]
    public let body: [UInt8]
    /// The URL of the last response received, as the host's transport observed it. Empty if and
    /// only if no response was received (`failure != nil`). Never a copy of the requested URL.
    public let finalURL: String
    public let meta: MetaV3
    public let failure: NetFailureV3?

    public init(
        status: Int32, headers: [String: String], body: [UInt8], finalURL: String,
        meta: MetaV3, failure: NetFailureV3? = nil
    ) {
        self.status = status
        self._headers = PostcardMapCoded(wrappedValue: headers)
        self.body = body
        self.finalURL = finalURL
        self.meta = meta
        self.failure = failure
    }

    /// A failure carries no response: status 0, no headers or body, and an empty `finalURL`.
    public static func failed(_ failure: NetFailureV3, meta: MetaV3 = .none) -> NetResponseV3 {
        NetResponseV3(status: 0, headers: [:], body: [], finalURL: "", meta: meta, failure: failure)
    }
}

/// Native-only terminal error with the work already spent by the transport. The bridge unwraps `underlying`
/// before recording policy/cancellation, then returns only a fixed failure code and `meta` to the guest.
/// Never serialize or log the underlying error, which may contain transport or user content.
public struct ProfiledNetTransportError: Error, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let underlying: any Error
    public let meta: MetaV3

    public init(underlying: any Error, meta: MetaV3) {
        self.underlying = underlying
        self.meta = meta
    }

    public var description: String { "profiled_net_transport_failed" }
    public var debugDescription: String { description }
}
