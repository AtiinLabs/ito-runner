import Foundation

/// A capability implemented by the host's protected-source services.
public enum ProtectedSourceFeature: String, Codable, Sendable, Hashable {
    case scriptEvalV1 = "script_eval_v1"
    /// The native JavaScript runtime behind `ito:core/script` `"v": 2` requests.
    case jsRuntimeV1 = "js_runtime_v1"
    case derivedCacheV1 = "derived_cache_v1"
    case netV3 = "net_v3"
    case cookieQueryV1 = "cookie_query_v1"
    case verificationV1 = "verification_v1"
    case pacingV1 = "pacing_v1"
    case requestProfileV1 = "request_profile_v1"
    /// `ito:core/clock.now_v1`. Every runner provides it.
    case clockV1 = "clock_v1"
    /// The runner calls a plugin's `*_v1` sync, action and page exports (`PluginFeatures` says
    /// which of them a plugin implements). Hosts that don't drive them drop the plugin's calls.
    case syncV1 = "sync_v1"
    case actionsV1 = "actions_v1"
    case pagesV1 = "pages_v1"
    /// Secret, multi-select and file action inputs.
    case actionInputsV1 = "action_inputs_v1"
    /// `needs_host_step` suspensions resumed through `run_action_v1` continuations.
    case actionHostStepsV1 = "action_host_steps_v1"
    /// Scoped `CategoriesChanged` pushes with `managed_remote_ids`.
    case syncCategoriesScopedV1 = "sync_categories_scoped_v1"
}

/// A version-one protected-source operation decoded from guest JSON.
public enum ProtectedRequestV1: Sendable, Equatable {
    case capabilities
    case acquire(site: String, resource: String)
    case commit(lease: String, candidate: ProtectedCandidateV1)
    case fail(lease: String, reason: ProtectedFailureReasonV1)
    case invalidate(
        site: String, resource: String, generation: String,
        reason: ProtectedInvalidationReasonV1, buildID: String?, buildOrder: String?
    )
}

/// Candidate material supplied when a refresh lease is committed.
public struct ProtectedCandidateV1: Sendable, Equatable {
    public let buildID: String
    public let buildOrder: String?
    public let payloadBase64: String

    public init(buildID: String, buildOrder: String?, payloadBase64: String) {
        self.buildID = buildID
        self.buildOrder = buildOrder
        self.payloadBase64 = payloadBase64
    }
}

/// A published protected-source material snapshot.
public struct ProtectedSnapshotV1: Sendable, Equatable {
    public let generation: String
    public let buildID: String
    public let buildOrder: String?
    public let payloadBase64: String
    public let expiresInMilliseconds: UInt64

    public init(
        generation: String, buildID: String, buildOrder: String?, payloadBase64: String,
        expiresInMilliseconds: UInt64
    ) {
        self.generation = generation
        self.buildID = buildID
        self.buildOrder = buildOrder
        self.payloadBase64 = payloadBase64
        self.expiresInMilliseconds = expiresInMilliseconds
    }
}

/// The result of one protected-source operation.
public enum ProtectedValueV1: Sendable, Equatable {
    case capabilities(features: [ProtectedSourceFeature])
    case ready(snapshot: ProtectedSnapshotV1)
    case lease(id: String, expiresInMilliseconds: UInt64)
    case released
    case invalidated(changed: Bool)
}

/// A reason an extraction lease was explicitly released after a failed refresh.
public enum ProtectedFailureReasonV1: String, Codable, Sendable {
    case discoveryFailed = "discovery_failed"
    case moduleUnsupported = "module_unsupported"
    case scriptFailed = "script_failed"
    case invalidMaterial = "invalid_material"
    case transportFailed = "transport_failed"
}

/// A generation invalidation reason.
public enum ProtectedInvalidationReasonV1: String, Codable, Sendable {
    case rejected
    case newBuild = "new_build"
}

/// Stable version-one protected-source failure categories.
public enum ProtectedSourceErrorCode: String, Codable, Sendable {
    case unsupportedVersion = "unsupported_version"
    case unsupportedOperation = "unsupported_operation"
    case invalidRequest = "invalid_request"
    case capabilityUnavailable = "capability_unavailable"
    case missingContext = "missing_context"
    case staleContext = "stale_context"
    case cancelled
    case deadlineExceeded = "deadline_exceeded"
    case capacityExceeded = "capacity_exceeded"
    case sourceLimit = "source_limit"
    case heapLimit = "heap_limit"
    case stackLimit = "stack_limit"
    case outputLimit = "output_limit"
    case scriptSyntax = "script_syntax"
    case scriptException = "script_exception"
    /// `js_runtime_v1` only.
    case cpuLimit = "cpu_limit"
    case unsettled
    case moduleLoadFailed = "module_load_failed"
    case requestLimit = "request_limit"
    case networkRefused = "network_refused"
    case invalidResult = "invalid_result"
    case cacheCooldown = "cache_cooldown"
    case leaseStale = "lease_stale"
    case leaseReentrant = "lease_reentrant"
    case candidateInvalid = "candidate_invalid"
    case buildTooOld = "build_too_old"
    case unknownProtocol = "unknown_protocol"
    case siteNotPermitted = "site_not_permitted"
    case cookieStoreUnavailable = "cookie_store_unavailable"
    case foregroundRequired = "foreground_required"
    case verificationCooldown = "verification_cooldown"
    case cookieRequirementUnmet = "cookie_requirement_unmet"
    case interactionDismissed = "interaction_dismissed"
    case solveTimeout = "solve_timeout"
    case solveFailed = "solve_failed"
    case rendererCrashed = "renderer_crashed"
    case navigationRefused = "navigation_refused"
    case verificationUnavailablePinned = "verification_unavailable_pinned"
}

/// A typed failure containing only a stable code and optional cooldown duration.
public struct ProtectedSourceError: Error, Sendable, Equatable {
    public let code: ProtectedSourceErrorCode
    public let retryAfterMilliseconds: UInt64?
    /// Cooldown hints are bounded so a host bug cannot park a guest for an unbounded time.
    public static let maximumRetryAfterMilliseconds: UInt64 = 30_000

    public init(code: ProtectedSourceErrorCode, retryAfterMilliseconds: UInt64? = nil) {
        self.code = code
        self.retryAfterMilliseconds = (code == .cacheCooldown || code == .verificationCooldown)
            ? retryAfterMilliseconds.map { min($0, Self.maximumRetryAfterMilliseconds) } : nil
    }
}

/// Host services for scoped protected-source operations.
public protocol ProtectedSourceModule: Sendable {
    /// Synchronously registers this host-authorized invocation.
    func beginInvocation(context: NetworkOperationContext)

    /// Performs one operation for the invocation identified by its host context.
    func call(request: ProtectedRequestV1, context: NetworkOperationContext) async throws -> ProtectedValueV1

    /// Synchronously revokes the invocation and all of its outstanding leases.
    func finishInvocation(context: NetworkOperationContext)
}
