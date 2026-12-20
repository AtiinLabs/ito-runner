import OSLog
import Foundation
import WasmKit

/// WasmBridge acts as the FFI layer connecting WasmKit's `Memory` to native Swift protocols
/// using the Postcard serialization format.
/// The runner owns its bridge; the bridge holds no reference to the runner.
/// Import callbacks retain codecs and use caller memory.
public class WasmBridge {

    /// Host-module payloads are laid out for the supported ABI.
    private let postcardEncoder = ItoPostcardEncoder(abiVersion: sharedLayoutABIVersion)
    private let postcardDecoder = ItoPostcardDecoder(abiVersion: sharedLayoutABIVersion)

    // Dependencies
    var netModule: NetModule?
    var htmlModule: HtmlModule?
    var stdModule: StdModule?
    var defaultsModule: DefaultsModule?
    var envModule: EnvModule?
    var webviewModule: WebviewModule?
    var protectedSourceModule: (any ProtectedSourceModule)?
    var profiledNetModule: (any ProfiledNetModule)?
    var cookieQueryModule: (any CookieQueryModule)?
    var verificationModule: (any VerificationModule)?
    /// Answers `ito:core/clock.now_v1`. Always present, so a plugin that imports the clock loads
    /// on every runner; replacing it only changes what time the plugin sees.
    var clockModule: any ClockModule = SystemClockModule()
    private var pendingNetResponseBytes: [UInt8]?
    private var pendingWebviewResponseBytes: [UInt8]?
    private var pendingScriptResponseBytes: [UInt8]?
    private var pendingProtectedResponseBytes: [UInt8]?
    private var pendingCookieResponseBytes: [UInt8]?
    private var pendingVerificationResponseBytes: [UInt8]?
    /// The export currently running, and the reason it reported for a failure.
    private var currentExport: String?
    private var reportedFailure: String?
    /// Cancellation of the job currently running, so host work it waits on can be cancelled.
    var activeCallToken: CallToken?
    /// How long host work may block a plugin call.
    var timeouts = HostCallTimeouts()
    /// Whether the bounded script engine can run. Read per call, so a bridge reports `script_eval_v1`
    /// only while `eval_v1` can answer.
    var scriptEvaluationAvailable: @Sendable () -> Bool = { BoundedScriptExecutor.isAvailable }
    /// The gate this bridge's `eval_v1` calls queue on.
    var scriptGate = ProtectedScriptBridge.gate
    /// Whether the native JavaScript runtime (`js_runtime_v1`) initialised. Read per call.
    var jsRuntimeAvailable: @Sendable () -> Bool = { JSRuntimeExecutor.isAvailable }
    /// The private directory the runtime confines a plugin's `tjs` filesystem API to. Nil: no filesystem.
    var jsRuntimeFilesystemRoot: @Sendable () -> URL? = { nil }
    /// Replaces the production transport (profiled fetch through the host) for `"v": 2` requests; tests only.
    var jsRuntimeTransportOverride: (@Sendable (JSRuntimeNetworkPolicy) -> (any JSNetworkTransport)?)?
    /// The gate this bridge's `"v": 2` `eval_v1` calls queue on.
    var jsRuntimeGate = ProtectedJSRuntimeBridge.gate

    /// Queue-confined per-export buffers must not survive a cancellation, trap or account switch.
    func clearOperationState() {
        pendingNetResponseBytes = nil
        pendingWebviewResponseBytes = nil
        pendingScriptResponseBytes = nil
        pendingProtectedResponseBytes = nil
        pendingCookieResponseBytes = nil
        pendingVerificationResponseBytes = nil
        currentExport = nil
        reportedFailure = nil
    }

    /// True when no per-export buffer or failure tracking is left from an earlier call.
    var operationStateIsClear: Bool {
        pendingNetResponseBytes == nil && pendingWebviewResponseBytes == nil
            && pendingScriptResponseBytes == nil && pendingProtectedResponseBytes == nil
            && pendingCookieResponseBytes == nil && pendingVerificationResponseBytes == nil
            && currentExport == nil && reportedFailure == nil
    }

    public init() {}

    /// Starts tracking the failure the plugin reports while running `export`.
    func beginCall(_ export: String) {
        currentExport = export
        reportedFailure = nil
    }

    /// The failure the plugin reported since `beginCall(_:)`, if any. Clears it.
    func takeReportedFailure() -> String? {
        defer { reportedFailure = nil }
        return reportedFailure
    }

    /// The SDK prints its failure line right before an export returns 0, so the last print of a
    /// call decides: an SDK failure line for the running export sets the reason, anything else
    /// (the plugin's own logging) clears it.
    private func recordPrint(_ message: String) {
        guard let export = currentExport else { return }
        reportedFailure = Self.failureReason(printed: message, export: export)
    }

    /// The reason in a line the SDK prints before `export` returns 0:
    /// - "Error in <export>: <reason>" for a failed call (the reason is returned);
    /// - "Deserialization error: …", "Postcard decoding error in <export>: …" when the plugin
    ///   couldn't read its arguments, "Serialization error: …" when it couldn't encode its result
    ///   (the whole line is returned).
    static func failureReason(printed message: String, export: String) -> String? {
        let failurePrefix = "Error in \(export): "
        if message.hasPrefix(failurePrefix) {
            return String(message.dropFirst(failurePrefix.count))
        }
        if message.hasPrefix("Deserialization error: ")
            || message.hasPrefix("Serialization error: ")
            || message.hasPrefix("Postcard decoding error in \(export): ") {
            return message
        }
        return nil
    }

    /// How a failed webview host call reaches the caller: typed errors as they are, anything else
    /// as a webview host-module error.
    static func webviewError(_ error: Error) -> ItoError {
        if let error = error as? ItoError { return error }
        return .hostModuleError(domain: "webview", message: error.localizedDescription)
    }

    /// Whether a plugin's network call may start: the call it runs for, or the transport failure
    /// text it gets instead.
    private enum NetAdmission {
        case admitted(CallToken)
        case refused(String)
    }

    /// Checked before any network work starts, by a single request and by a batch alike.
    private func netAdmission() -> NetAdmission {
        guard let token = activeCallToken else { return .refused(Self.missingContextText) }
        if token.terminalOutcome != nil { return .refused(Self.admissionRefusedText) }
        return .admitted(token)
    }

    /// Runs a plugin's network request on the net module and waits for it. A failure, a
    /// cancelled call or a request past the watchdog deadline reaches the plugin as a 500
    /// response it handles like any server error, so its export finishes normally. A request past
    /// the deadline is also recorded on the call, which then reports `hostCallTimedOut(.net)`.
    func fetchForPlugin(_ request: NetRequest, label: String) -> NetResponse {
        let token: CallToken
        switch netAdmission() {
        case .refused(let failure):
            return Self.transportFailure(failure, label: label, includeBody: false)
        case .admitted(let admitted):
            token = admitted
        }
        let context = token.context
        let module = netModule
        let outcome = waitForHostWork(token: token, timeout: timeouts.net) { () async throws -> NetResponse in
            guard let module else {
                throw ItoError.hostModuleError(domain: "net", message: "NetModule not provided")
            }
            return try await module.fetch(request: request, context: context)
        }
        Self.record(outcome, on: token)
        return Self.netResponse(for: outcome, label: label)
    }

    /// Records on the call what an outcome decided: a policy refusal, or a watchdog deadline that
    /// settled the host call. A result that arrived first won the cell and records nothing.
    private static func record<Value>(_ outcome: HostCallOutcome<Value>, on token: CallToken) {
        switch outcome {
        case .failed(let error):
            if let policy = policyOutcome(error) { token.recordPolicyOutcome(policy) }
        case .timedOut:
            token.recordHostCallTimeout(.net)
        case .completed, .cancelled:
            break
        }
    }

    /// What the plugin sees for one request's outcome.
    private static func netResponse(for outcome: HostCallOutcome<NetResponse>, label: String) -> NetResponse {
        let failure: String
        switch outcome {
        case .completed(let response):
            return withoutTransportErrorHeader(response)
        case .failed(let error):
            failure = policyOutcome(error) != nil ? admissionRefusedText : guestFailureText(for: error)
        case .cancelled:
            failure = cancelledText
        case .timedOut:
            failure = timedOutText
        }
        return transportFailure(failure, label: label, includeBody: true)
    }

    /// The most requests one `fetch_batch` call carries. Part of the import's contract with the
    /// SDK, which chunks to this size.
    static let maxBatch = 4
    /// The most response body bytes one `fetch_batch` call returns, in total.
    static let batchResponseBudget = 32 * 1024 * 1024
    static let batchLabel = "net_fetch_batch"
    /// Methods a batch sends. Requests in a batch run concurrently, so only ones a retry or a
    /// reordering can't hurt are allowed.
    private static let batchMethods: Set<String> = ["GET", "HEAD", "OPTIONS"]

    static func isBatchMethod(_ method: String) -> Bool {
        batchMethods.contains(method.uppercased())
    }

    /// Runs a plugin's safe requests concurrently on the net module under one wait and one
    /// deadline, so the call's single cancel action cancels every one of them. Result `i` answers
    /// request `i`. Each request ends as `fetchForPlugin` would end it, except that a policy
    /// refusal is recorded by the request that met it as soon as it happens and cancels the rest,
    /// which then report the refusal too.
    func fetchBatchForPlugin(_ requests: [NetRequest]) -> [NetResponse] {
        let token: CallToken
        switch netAdmission() {
        case .refused(let failure):
            let response = Self.transportFailure(failure, label: Self.batchLabel, includeBody: false)
            return Array(repeating: response, count: requests.count)
        case .admitted(let admitted):
            token = admitted
        }
        let sent = requests.filter { Self.isBatchMethod($0.method) }
        guard !sent.isEmpty else {
            return Self.batchResponses(for: requests, outcomes: [])
        }
        let context = token.context
        let module = netModule
        let outcome = waitForHostWork(token: token, timeout: timeouts.net) {
            () async -> [HostCallOutcome<NetResponse>] in
            guard let module else {
                let missing = ItoError.hostModuleError(domain: "net", message: "NetModule not provided")
                return Array(repeating: .failed(missing), count: sent.count)
            }
            return await withTaskGroup(of: (Int, HostCallOutcome<NetResponse>).self) { group in
                for (index, request) in sent.enumerated() {
                    group.addTask {
                        do {
                            return (index, .completed(try await module.fetch(request: request, context: context)))
                        } catch is CancellationError {
                            return (index, .cancelled)
                        } catch {
                            if let policy = Self.policyOutcome(error) { token.recordPolicyOutcome(policy) }
                            return (index, .failed(error))
                        }
                    }
                }
                var results = [HostCallOutcome<NetResponse>?](repeating: nil, count: sent.count)
                for await (index, result) in group {
                    results[index] = result
                    if case .failed(let error) = result, Self.policyOutcome(error) != nil {
                        group.cancelAll()
                    }
                }
                return results.map { $0 ?? .cancelled }
            }
        }
        Self.record(outcome, on: token)
        let outcomes: [HostCallOutcome<NetResponse>]
        switch outcome {
        case .completed(let results): outcomes = results
        case .failed(let error): outcomes = Array(repeating: .failed(error), count: sent.count)
        case .cancelled: outcomes = Array(repeating: .cancelled, count: sent.count)
        case .timedOut: outcomes = Array(repeating: .timedOut, count: sent.count)
        }
        return Self.batchResponses(for: requests, outcomes: outcomes)
    }

    /// The plugin's answers to a batch. `outcomes` are the outcomes of the requests that were
    /// sent, in order; the rest were refused for their method and get a transport failure. After
    /// a policy refusal every request that didn't complete reports it, however it ended. Bodies
    /// are admitted in request order up to `budget`: a response that would pass it becomes a
    /// transport failure the SDK retries on its own.
    static func batchResponses(
        for requests: [NetRequest], outcomes: [HostCallOutcome<NetResponse>],
        budget: Int = batchResponseBudget
    ) -> [NetResponse] {
        let refused = outcomes.contains { outcome in
            if case .failed(let error) = outcome { return policyOutcome(error) != nil }
            return false
        }
        var remaining = outcomes.makeIterator()
        var admitted = 0
        return requests.map { request in
            guard isBatchMethod(request.method), let outcome = remaining.next() else {
                return transportFailure(unsafeMethodText, label: batchLabel, includeBody: true)
            }
            let response: NetResponse
            if refused, !outcome.isCompleted {
                response = transportFailure(admissionRefusedText, label: batchLabel, includeBody: true)
            } else {
                response = netResponse(for: outcome, label: batchLabel)
            }
            guard response.body.count <= budget - admitted else {
                return transportFailure(batchBudgetText, label: batchLabel, includeBody: true)
            }
            admitted += response.body.count
            return response
        }
    }

    /// The length a net import returns for `count` payload bytes, or nil when it doesn't fit the
    /// positive `Int32` range the plugin reads it in.
    static func returnedLength(count: Int) -> UInt32? {
        guard count > 0, count <= Int(Int32.max) else { return nil }
        return UInt32(count)
    }

    /// Encodes one response for `fetch_read` and returns the length to give the plugin. A response
    /// too large to report becomes a transport failure instead.
    private func publish(_ response: NetResponse, label: String) throws -> UInt32 {
        var bytes = try postcardEncoder.encode(response)
        var length = Self.returnedLength(count: bytes.count)
        if length == nil {
            let failure = Self.transportFailure(Self.responseTooLargeText, label: label, includeBody: true)
            bytes = try postcardEncoder.encode(failure)
            length = Self.returnedLength(count: bytes.count)
        }
        guard let length else { throw ItoError.wasmTrap("Failed to serialize NetResponse: empty payload") }
        pendingNetResponseBytes = bytes
        return length
    }

    /// Encodes a batch's responses for `fetch_read` and returns the length to give the plugin. A
    /// batch too large to report is answered with the budget failure for every request.
    private func publish(batch responses: [NetResponse]) throws -> UInt32 {
        var bytes = try postcardEncoder.encode(responses)
        var length = Self.returnedLength(count: bytes.count)
        if length == nil {
            let failure = Self.transportFailure(Self.batchBudgetText, label: Self.batchLabel, includeBody: true)
            bytes = try postcardEncoder.encode(Array(repeating: failure, count: responses.count))
            length = Self.returnedLength(count: bytes.count)
        }
        guard let length else { throw ItoError.wasmTrap("Failed to serialize NetResponse: empty payload") }
        pendingNetResponseBytes = bytes
        return length
    }

    // Everything below reaches guest memory. Fixed ASCII English only: never localized, never
    // derived from host error text, which can carry URLs, tokens or cookies.
    static let missingContextText = "Missing host context"
    static let admissionRefusedText = "Host admission refused"
    static let genericFailureText = "Host network request failed."
    static let cancelledText = "The request was cancelled."
    static let timedOutText = "The request timed out."
    static let unsafeMethodText = "Only GET, HEAD and OPTIONS requests can be batched."
    /// The reason the SDK looks for to retry a batch element on its own. Never change it.
    static let batchBudgetText = "batch response budget exceeded"
    static let responseTooLargeText = "The response was too large."

    /// Specific guest texts for the `URLError` codes a plugin can usefully distinguish.
    static let urlErrorTexts: [URLError.Code: String] = [
        .notConnectedToInternet: "No network connection.",
        .cannotFindHost: "Cannot find the host.",
        .dnsLookupFailed: "Cannot find the host.",
        .cannotConnectToHost: "Cannot connect to the host.",
        .secureConnectionFailed: "Secure connection failed.",
        .serverCertificateUntrusted: "Secure connection failed.",
        .serverCertificateHasBadDate: "Secure connection failed.",
        .serverCertificateHasUnknownRoot: "Secure connection failed.",
        .serverCertificateNotYetValid: "Secure connection failed.",
        .timedOut: timedOutText,
        .cancelled: cancelledText
    ]

    /// The guest text for a host failure: a fixed text for an allowlisted `URLError`, otherwise the
    /// generic one.
    static func guestFailureText(for error: any Error) -> String {
        guard let code = (error as? URLError)?.code else { return genericFailureText }
        return urlErrorTexts[code] ?? genericFailureText
    }

    private static func transportFailure(_ failure: String, label: String, includeBody: Bool) -> NetResponse {
        // Plugins from before the header see the same 500 as always; newer SDKs read the header
        // to tell "couldn't reach the server" from a server error.
        NetResponse(
            status: 500,
            headers: [
                "Content-Type": "text/plain",
                transportErrorHeader: failure
            ],
            body: includeBody ? Array("FFI Error in \(label): \(failure)".utf8) : []
        )
    }

    private static func policyOutcome(_ error: any Error) -> HostNetworkPolicyOutcome? {
        if let outcome = error as? HostNetworkPolicyOutcome { return outcome }
        if let error = error as? ItoError, case .networkPolicy(let outcome) = error { return outcome }
        return nil
    }

    /// The header a host's 500 response carries when the request never reached the server
    /// (no connection, cancelled, timed out). Only the host sets it: a server's own is removed.
    public static let transportErrorHeader = "X-Ito-Transport-Error"

    /// `response` without a transport-error header a server sent, which would make the plugin
    /// think its request never arrived.
    private static func withoutTransportErrorHeader(_ response: NetResponse) -> NetResponse {
        let spoofed = response.headers.keys.filter {
            $0.caseInsensitiveCompare(transportErrorHeader) == .orderedSame
        }
        guard !spoofed.isEmpty else { return response }
        var headers = response.headers
        spoofed.forEach { headers[$0] = nil }
        return NetResponse(status: response.status, headers: headers, body: response.body)
    }

    /// The length a web view import returns when there is no result (the call was cancelled).
    /// Negative as the plugin reads it, so a zero length can mean an empty result: a script that
    /// evaluates to nothing. SDK versions before 0.2.1 treat zero as no result too.
    static let noWebviewResult = UInt32(bitPattern: -1)

    /// Runs a web view operation and waits for it. Returns nil when the call was cancelled, the
    /// host refused it by policy or it outlived the watchdog deadline: the plugin then gets
    /// `noWebviewResult` it handles as an error and unwinds normally, where a thrown error would
    /// abort it mid-call. The outer caller still receives the recorded outcome. Throws on failure.
    func webviewForPlugin<Value: Sendable>(
        _ work: @escaping @Sendable (any WebviewModule, NetworkOperationContext) async throws -> Value
    ) throws -> Value? {
        guard let token = activeCallToken else {
            throw ItoError.hostModuleError(domain: "webview", message: Self.missingContextText)
        }
        if token.terminalOutcome != nil { return nil }
        let context = token.context
        let module = webviewModule
        let outcome = waitForHostWork(token: token, timeout: timeouts.webview) { () async throws -> Value in
            guard let module else {
                throw ItoError.hostModuleError(domain: "webview", message: "WebviewModule not provided")
            }
            return try await work(module, context)
        }
        switch outcome {
        case .completed(let value):
            return value
        case .failed(let error):
            if let policy = Self.policyOutcome(error) {
                token.recordPolicyOutcome(policy)
                return nil
            }
            throw Self.webviewError(error)
        case .cancelled:
            return nil
        case .timedOut:
            token.recordHostCallTimeout(.webview)
            return nil
        }
    }


    private func checkedGuestBytes(memory: Memory, pointer: UInt32, length: UInt32, maximum: Int) throws -> [UInt8] {
        guard Int(length) <= maximum else {
            throw ItoError.wasmTrap("Invalid protected-source memory range")
        }
        return try Self.guestBytes(memory: memory, pointer: pointer, length: length)
    }

    /// Validates a guest `(pointer, length)` range against the current size of the plugin's linear
    /// memory. Every import reads or writes guest memory through these helpers, so an out-of-range
    /// pointer or length traps the call before any host-side copy. WasmKit's raw buffer accessor
    /// does not bounds-check, so the check must happen here.
    private static func guestRange(memory: Memory, pointer: UInt32, length: Int) throws -> Range<Int> {
        let offset = Int(pointer), size = memory.data.count
        guard offset <= size, length <= size - offset else {
            throw ItoError.wasmTrap("Invalid guest memory range")
        }
        return offset..<(offset + length)
    }

    private static func guestBytes(memory: Memory, pointer: UInt32, length: UInt32) throws -> [UInt8] {
        let range = try guestRange(memory: memory, pointer: pointer, length: Int(length))
        return memory.withUnsafeMutableBufferPointer(offset: UInt(range.lowerBound), count: range.count) { Array($0) }
    }

    private static func guestString(memory: Memory, pointer: UInt32, length: UInt32) throws -> String {
        let range = try guestRange(memory: memory, pointer: pointer, length: Int(length))
        return memory.withUnsafeMutableBufferPointer(offset: UInt(range.lowerBound), count: range.count) {
            String(decoding: $0, as: UTF8.self)
        }
    }

    private static func writeGuest(_ bytes: [UInt8], memory: Memory, pointer: UInt32) throws {
        let range = try guestRange(memory: memory, pointer: pointer, length: bytes.count)
        memory.withUnsafeMutableBufferPointer(offset: UInt(range.lowerBound), count: range.count) { buffer in
            bytes.withUnsafeBytes { buffer.copyMemory(from: $0) }
        }
    }

    private static func writePending(
        _ pending: [UInt8]?, memory: Memory, destination: UInt32, capacity: UInt32
    ) throws -> (Int32, [UInt8]?) {
        guard capacity <= UInt32(Int32.max) else {
            throw ItoError.wasmTrap("Invalid guest memory range")
        }
        _ = try guestRange(memory: memory, pointer: destination, length: Int(capacity))
        guard let bytes = pending else { return (-1, nil) }
        guard Int(capacity) >= bytes.count else { return (-2, bytes) }
        try writeGuest(bytes, memory: memory, pointer: destination)
        return (Int32(bytes.count), nil)
    }

    func protectedCall(_ input: [UInt8]) -> [UInt8] {
        do {
            let request = try ProtectedSourceWire.decodeRequest(input)
            guard let token = activeCallToken else {
                return try ProtectedSourceWire.encodeFailure(ProtectedSourceError(code: .missingContext))
            }
            guard token.terminalOutcome == nil else {
                return try ProtectedSourceWire.encodeFailure(ProtectedSourceError(code: .cancelled))
            }
            let response: ProtectedValueV1
            if case .capabilities = request {
                if let module = protectedSourceModule {
                    let outcome = waitForHostWork(token: token, timeout: timeouts.protectedSource) {
                        try await module.call(request: request, context: token.context)
                    }
                    switch outcome {
                    case .completed(let value): response = value
                    case .failed(let error as ProtectedSourceError): throw error
                    case .failed(let error):
                        if let policy = Self.policyOutcome(error) { token.recordPolicyOutcome(policy) }
                        throw ProtectedSourceError(code: error is CancellationError ? .cancelled : .capabilityUnavailable)
                    case .cancelled: throw ProtectedSourceError(code: .cancelled)
                    case .timedOut:
                        token.recordHostCallTimeout(.protectedSource)
                        throw ProtectedSourceError(code: .deadlineExceeded)
                    }
                } else {
                    response = .capabilities(features: [])
                }
                guard case .capabilities(let appFeatures) = response else {
                    throw ProtectedSourceError(code: .invalidResult)
                }
                var features = appFeatures.filter { $0 == .derivedCacheV1 }
                if scriptEvaluationAvailable() { features.append(.scriptEvalV1) }
                if jsRuntimeAvailable() { features.append(.jsRuntimeV1) }
                if profiledNetModule != nil { features.append(.netV3) }
                if cookieQueryModule != nil { features.append(.cookieQueryV1) }
                if verificationModule != nil { features.append(.verificationV1) }
                features += [.clockV1, .syncV1, .actionsV1, .pagesV1, .actionInputsV1, .actionHostStepsV1, .syncCategoriesScopedV1]
                if let capabilities = profiledNetModule as? any ProfiledNetCapabilities {
                    if capabilities.supportsPacing { features.append(.pacingV1) }
                    if capabilities.supportsRequestProfiles { features.append(.requestProfileV1) }
                }
                return try ProtectedSourceWire.encodeSuccess(.capabilities(features: features))
            }
            guard let module = protectedSourceModule else {
                throw ProtectedSourceError(code: .capabilityUnavailable)
            }
            let outcome = waitForHostWork(token: token, timeout: timeouts.protectedSource) {
                try await module.call(request: request, context: token.context)
            }
            switch outcome {
            case .completed(let value): response = value
            case .failed(let error as ProtectedSourceError): throw error
            case .failed(let error):
                if let policy = Self.policyOutcome(error) { token.recordPolicyOutcome(policy) }
                throw ProtectedSourceError(code: error is CancellationError ? .cancelled : .invalidRequest)
            case .cancelled: throw ProtectedSourceError(code: .cancelled)
            case .timedOut:
                token.recordHostCallTimeout(.protectedSource)
                throw ProtectedSourceError(code: .deadlineExceeded)
            }
            return try ProtectedSourceWire.encodeSuccess(response)
        } catch let error as ProtectedSourceError {
            return (try? ProtectedSourceWire.encodeFailure(error)) ?? []
        } catch {
            return (try? ProtectedSourceWire.encodeFailure(ProtectedSourceError(code: .invalidResult))) ?? []
        }
    }
    func cookieCall(_ input: [UInt8]) -> [UInt8] {
        let module = cookieQueryModule
        return jsonCapabilityCall(timeout: timeouts.protectedSource, kind: .protectedSource) { token in
            let request = try CookieQueryWire.decodeRequest(input)
            guard let module else { throw ProtectedSourceError(code: .capabilityUnavailable) }
            return try CookieQueryWire.encodeSuccess(
                try await module.contains(url: request.url, name: request.name, context: token.context))
        }
    }

    func verificationCall(_ input: [UInt8]) -> [UInt8] {
        let module = verificationModule
        return jsonCapabilityCall(timeout: timeouts.verification, kind: .webview) { token in
            let request = try VerificationWire.decodeRequest(input)
            guard let module else { throw ProtectedSourceError(code: .capabilityUnavailable) }
            do {
                return try VerificationWire.encodeSuccess(
                    try await module.call(request: request, context: token.context), request: request)
            } catch let error as ProtectedSourceError {
                if error.code == .foregroundRequired { token.recordPolicyOutcome(.foregroundPermissionRequired) }
                throw error
            }
        }
    }

    private func jsonCapabilityCall(
        timeout: TimeInterval, kind: HostCallKind,
        work: @escaping @Sendable (CallToken) async throws -> [UInt8]
    ) -> [UInt8] {
        do {
            guard let token = activeCallToken else { throw ProtectedSourceError(code: .missingContext) }
            guard token.terminalOutcome == nil else { throw ProtectedSourceError(code: .cancelled) }
            switch waitForHostWork(token: token, timeout: timeout, { try await work(token) }) {
            case .completed(let bytes): return bytes
            case .failed(let error as ProtectedSourceError): throw error
            case .failed(let error):
                if let policy = Self.policyOutcome(error) {
                    token.recordPolicyOutcome(policy)
                    if policy == .foregroundPermissionRequired { throw ProtectedSourceError(code: .foregroundRequired) }
                }
                throw ProtectedSourceError(code: error is CancellationError ? .cancelled : .invalidRequest)
            case .cancelled: throw ProtectedSourceError(code: .cancelled)
            case .timedOut:
                token.recordHostCallTimeout(kind)
                throw ProtectedSourceError(code: .deadlineExceeded)
            }
        } catch let error as ProtectedSourceError {
            return (try? ProtectedSourceWire.encodeFailure(error)) ?? []
        } catch {
            return (try? ProtectedSourceWire.encodeFailure(.init(code: .invalidResult))) ?? []
        }
    }

    func profileFailure(_ request: NetRequestV3) -> NetFailureV3? {
        let policy = request.policy
        let capabilities = profiledNetModule as? any ProfiledNetCapabilities
        if let pacing = policy.pacing {
            guard capabilities?.supportsPacing == true else { return .pacingUnavailable }
            guard (1...10).contains(pacing.permits), (100...60000).contains(pacing.windowMs),
                  pacing.minGapMs <= 60000, pacing.jitterMs <= 60000,
                  pacing.maxQueueWaitMs <= 60000 else { return .invalidRequest }
        }
        if policy.fetchKind != .none || policy.initiator != nil || policy.referrerPolicy != .browserDefault {
            guard capabilities?.supportsRequestProfiles == true else { return .invalidRequest }
            if let initiator = policy.initiator, !ProtectedSourceWire.validHTTPSURL(initiator) { return .invalidRequest }
        }
        guard policy.maxRedirects <= RequestPolicyV3.maximumRedirects,
              (1...AllowanceV3.maximumTransmissions).contains(policy.allowance.transmissions),
              policy.allowance.rateLimitRetries <= AllowanceV3.maximumRateLimitRetries,
              policy.allowance.challengeRecoveries <= AllowanceV3.maximumChallengeRecoveries else {
            return .invalidRequest
        }
        return nil
    }

    func fetchProfiled(_ request: NetRequestV3) -> NetResponseV3 {
        guard let token = activeCallToken else { return .failed(.admissionRefused) }
        guard token.terminalOutcome == nil else { return Self.profiledTerminalResponse(token) }
        if let failure = profileFailure(request) { return .failed(failure) }
        guard let module = profiledNetModule else { return .failed(.network) }
        let outcome = waitForHostWork(token: token, timeout: timeouts.net) {
            try await module.fetch(request: request, context: token.context)
        }
        if case .timedOut = outcome { token.recordHostCallTimeout(.net) }
        switch outcome {
        case .completed(let response): return Self.validatedProfiledResponse(response)
        case .failed(let error):
            return Self.profiledFailure(error, token: token)
        case .cancelled: return .failed(.cancelled)
        case .timedOut: return .failed(.timedOut)
        }
    }

    private static func profiledFailure(_ error: any Error, token: CallToken) -> NetResponseV3 {
        let wrapper = error as? ProfiledNetTransportError
        let underlying = wrapper?.underlying ?? error
        let meta = wrapper?.meta ?? .none
        if let policy = policyOutcome(underlying) {
            token.recordPolicyOutcome(policy)
            return .failed(policy == .foregroundPermissionRequired ? .foregroundRequired : .admissionRefused, meta: meta)
        }
        if underlying is CancellationError {
            // Cancellation is claimed only when the caller cancelled. A watchdog timeout or a sibling's
            // policy refusal already decided the job, and must not be overwritten here.
            if token.isCancelled { token.recordCancellationOutcome() }
            return .failed(.cancelled, meta: meta)
        }
        let failure: NetFailureV3 = (underlying as? URLError)?.code == .timedOut ? .timedOut : .network
        return .failed(failure, meta: meta)
    }

    private static func profiledTerminalResponse(_ token: CallToken) -> NetResponseV3 {
        switch token.terminalOutcome {
        case .policy(let policy)?:
            return .failed(policy == .foregroundPermissionRequired ? .foregroundRequired : .admissionRefused)
        case .hostCallTimedOut?, .exportTimedOut?:
            return .failed(.timedOut)
        case .cancelled?:
            return .failed(.cancelled)
        case nil:
            return .failed(token.isCancelled ? .cancelled : .admissionRefused)
        }
    }

    private static func validatedProfiledResponse(_ response: NetResponseV3) -> NetResponseV3 {
        if let failure = response.failure {
            return .failed(failure, meta: response.meta)
        }
        guard !response.finalURL.isEmpty,
              let url = URL(string: response.finalURL), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil,
              url.user == nil, url.password == nil, url.fragment == nil else {
            return .failed(.network, meta: response.meta)
        }
        return response
    }

    /// What a batch's elements have reported so far, and the handle that cancels the module's work.
    private final class BatchProgress: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [Result<NetResponseV3, any Error>?]
        private var live = true
        private var cancelRequested = false
        private var task: Task<[Result<NetResponseV3, any Error>], any Error>?

        init(count: Int) { results = Array(repeating: nil, count: count) }

        /// Stores an element's result. Returns false for an out-of-range index or after the batch ended.
        func record(_ index: Int, _ result: Result<NetResponseV3, any Error>) -> Bool {
            lock.withLock {
                guard live, results.indices.contains(index) else { return false }
                if results[index] == nil { results[index] = result }
                return true
            }
        }
        func attach(_ task: Task<[Result<NetResponseV3, any Error>], any Error>) {
            let cancelNow = lock.withLock { () -> Bool in
                self.task = task
                return cancelRequested
            }
            if cancelNow { task.cancel() }
        }
        func cancel() {
            let task = lock.withLock { () -> Task<[Result<NetResponseV3, any Error>], any Error>? in
                cancelRequested = true
                return self.task
            }
            task?.cancel()
        }
        func close() { lock.withLock { live = false } }
        func snapshot() -> [Result<NetResponseV3, any Error>?] { lock.withLock { results } }
    }

    func fetchProfiledBatch(_ requests: [NetRequestV3]) -> [NetResponseV3] {
        guard (1...Self.maxBatch).contains(requests.count) else {
            return Array(repeating: .failed(.invalidRequest), count: requests.count)
        }
        guard requests.allSatisfy({ $0.request.method.uppercased() == "GET" && $0.request.body == nil }) else {
            return Array(repeating: .failed(.invalidRequest), count: requests.count)
        }
        let failures = requests.compactMap(profileFailure)
        guard failures.isEmpty else {
            return Array(repeating: .failed(failures[0]), count: requests.count)
        }
        guard requests.reduce(UInt64(0), { $0 + UInt64($1.policy.pacing?.maxQueueWaitMs ?? 0) }) <= 90000 else {
            return Array(repeating: .failed(.invalidRequest), count: requests.count)
        }
        guard let token = activeCallToken else {
            return Array(repeating: .failed(.admissionRefused), count: requests.count)
        }
        guard token.terminalOutcome == nil else {
            return Array(repeating: Self.profiledTerminalResponse(token), count: requests.count)
        }
        guard let module = profiledNetModule else {
            return Array(repeating: .failed(.network), count: requests.count)
        }
        let context = token.context
        let progress = BatchProgress(count: requests.count)
        let cell = HostCallCell<[HostCallOutcome<NetResponseV3>]>(timeout: (token, .net))
        let outcome = waitForHostWork(token: token, timeout: timeouts.net, cell: cell) {
            () async throws -> [HostCallOutcome<NetResponseV3>] in
            let inner = Task {
                try await module.fetchBatch(requests: requests, context: context) { index, result in
                    guard progress.record(index, result), case .failure(let error) = result else { return }
                    // A policy refusal decides the job the moment it is reported, ahead of whatever the
                    // module does next: siblings are cancelled and the invocation's observers fire now.
                    let underlying = (error as? ProfiledNetTransportError)?.underlying ?? error
                    if let policy = Self.policyOutcome(underlying), cell.recordPolicyIfPending(policy, token: token) {
                        progress.cancel()
                    }
                }
            }
            progress.attach(inner)
            let results = try await withTaskCancellationHandler { try await inner.value } onCancel: { inner.cancel() }
            guard results.count == requests.count else {
                return Array(repeating: HostCallOutcome<NetResponseV3>.completed(.failed(.network)), count: requests.count)
            }
            return results.map {
                switch $0 {
                case .success(let response): return HostCallOutcome.completed(response)
                case .failure(let error): return HostCallOutcome.failed(error)
                }
            }
        }
        progress.close()
        if case .timedOut = outcome { token.recordHostCallTimeout(.net) }
        let outcomes: [HostCallOutcome<NetResponseV3>]
        switch outcome {
        case .completed(let results): outcomes = results
        case .failed(let error):
            // The module threw as a whole: keep what each element already reported.
            outcomes = progress.snapshot().map { reported in
                switch reported {
                case .success(let response)?: return .completed(response)
                case .failure(let elementError)?: return .failed(elementError)
                case nil: return .failed(error)
                }
            }
        case .cancelled: outcomes = Array(repeating: .cancelled, count: requests.count)
        case .timedOut: outcomes = Array(repeating: .timedOut, count: requests.count)
        }
        var responses = outcomes.map { outcome -> NetResponseV3 in
            switch outcome {
            case .completed(let response): return Self.validatedProfiledResponse(response)
            case .failed(let error):
                return Self.profiledFailure(error, token: token)
            case .cancelled: return .failed(.cancelled)
            case .timedOut: return .failed(.timedOut)
            }
        }
        var remaining = Self.batchResponseBudget
        for index in responses.indices {
            let size = responses[index].body.count
            if size > remaining {
                responses[index] = .failed(.responseTooLarge, meta: responses[index].meta)
            } else {
                remaining -= size
            }
        }
        return responses
    }

    private func publishProfiled(_ response: NetResponseV3) throws -> UInt32 {
        var bytes = try postcardEncoder.encode(response)
        var length = Self.returnedLength(count: bytes.count)
        if length == nil {
            bytes = try postcardEncoder.encode(NetResponseV3.failed(.responseTooLarge))
            length = Self.returnedLength(count: bytes.count)
        }
        guard let length else { throw ItoError.wasmTrap("Failed to serialize NetResponseV3") }
        pendingNetResponseBytes = bytes
        return length
    }

    private func publishProfiled(batch responses: [NetResponseV3]) throws -> UInt32 {
        var bytes = try postcardEncoder.encode(responses)
        var length = Self.returnedLength(count: bytes.count)
        if length == nil {
            let failures = Array(repeating: NetResponseV3.failed(.responseTooLarge), count: responses.count)
            bytes = try postcardEncoder.encode(failures)
            length = Self.returnedLength(count: bytes.count)
        }
        guard let length else { throw ItoError.wasmTrap("Failed to serialize NetResponseV3 batch") }
        pendingNetResponseBytes = bytes
        return length
    }
    // MARK: - Imports Registration

    /// The host functions a plugin can import.
    func buildImports(store: Store) -> Imports {
        Self.imports(from: buildImportTable(store: store))
    }

    static func imports(from table: [String: [String: Function]]) -> Imports {
        var imports = Imports()
        for (module, functions) in table {
            for (name, function) in functions {
                imports.define(module: module, name: name, function)
            }
        }
        return imports
    }

    /// The host functions a plugin can import, by module and name. The one list of what this
    /// host provides: imports are built from it and plugins are checked against it.
    func buildImportTable(store: Store) -> [String: [String: Function]] {
        // --- ito:core/net ---
        let netFetch = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let requestPtr = args[0].i32
            let requestLen = args[1].i32

            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }

            let requestBytes = try Self.guestBytes(memory: memory, pointer: requestPtr, length: requestLen)

            let request: NetRequest
            do {
                request = try self.postcardDecoder.decode(NetRequest.self, from: requestBytes)
            } catch {
                throw ItoError.wasmTrap("Failed to decode NetRequest: \(error)")
            }
            let response = self.fetchForPlugin(request, label: "net_fetch")
            do {
                return [.i32(try self.publish(response, label: "net_fetch"))]
            } catch {
                throw ItoError.wasmTrap("Failed to serialize NetResponse: \(error)")
            }
        }

        // The options argument is reserved (the SDK's `NetOptions`): no host acts on it, so it is
        // not read.
        let netFetchV2 = Function(store: store, parameters: [.i32, .i32, .i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let requestPtr = args[0].i32
            let requestLen = args[1].i32

            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }

            let requestBytes = try Self.guestBytes(memory: memory, pointer: requestPtr, length: requestLen)

            let request: NetRequest
            do {
                request = try self.postcardDecoder.decode(NetRequest.self, from: requestBytes)
            } catch {
                throw ItoError.wasmTrap("Failed to decode NetRequest: \(error)")
            }
            let response = self.fetchForPlugin(request, label: "net_fetch_v2")
            do {
                return [.i32(try self.publish(response, label: "net_fetch_v2"))]
            } catch {
                throw ItoError.wasmTrap("Failed to serialize NetResponse: \(error)")
            }
        }

        // Up to `maxBatch` safe requests run concurrently. The plugin reads the postcard
        // `Vec<NetResponse>` with `fetch_read`, as for `fetch_v2`; result `i` answers request `i`.
        let netFetchBatch = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let requestPtr = args[0].i32
            let requestLen = args[1].i32

            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }

            let requestBytes = try Self.guestBytes(memory: memory, pointer: requestPtr, length: requestLen)

            let requests: [NetRequest]
            do {
                requests = try self.postcardDecoder.decode([NetRequest].self, from: requestBytes)
            } catch {
                throw ItoError.wasmTrap("Failed to decode NetRequest batch: \(error)")
            }
            guard (1...Self.maxBatch).contains(requests.count) else {
                throw ItoError.wasmTrap("fetch_batch takes 1 to \(Self.maxBatch) requests, got \(requests.count)")
            }
            let responses = self.fetchBatchForPlugin(requests)
            do {
                return [.i32(try self.publish(batch: responses))]
            } catch {
                throw ItoError.wasmTrap("Failed to serialize NetResponse: \(error)")
            }
        }

        let netFetchV3 = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self, let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }
            self.pendingNetResponseBytes = nil
            let bytes = try self.checkedGuestBytes(
                memory: memory, pointer: args[0].i32, length: args[1].i32,
                maximum: Int(Int32.max))
            let request: NetRequestV3
            do {
                request = try self.postcardDecoder.decode(NetRequestV3.self, from: bytes)
            } catch {
                return [.i32(try self.publishProfiled(.failed(.invalidRequest)))]
            }
            return [.i32(try self.publishProfiled(self.fetchProfiled(request)))]
        }

        let netFetchBatchV3 = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self, let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }
            self.pendingNetResponseBytes = nil
            let bytes = try self.checkedGuestBytes(
                memory: memory, pointer: args[0].i32, length: args[1].i32,
                maximum: Int(Int32.max))
            // A batch answer carries one response per request, so an undecodable or out-of-range batch has
            // no response shape to report. Single v3 returns an `invalidRequest` failure instead; batch
            // traps the call, the same as the legacy batch imports.
            let requests: [NetRequestV3]
            do {
                requests = try self.postcardDecoder.decode([NetRequestV3].self, from: bytes)
            } catch {
                throw ItoError.wasmTrap("Failed to decode NetRequestV3 batch")
            }
            guard (1...Self.maxBatch).contains(requests.count) else {
                throw ItoError.wasmTrap("fetch_batch_v3 requires 1 to \(Self.maxBatch) requests")
            }
            return [.i32(try self.publishProfiled(batch: self.fetchProfiledBatch(requests)))]
        }

        let netFetchRead = Function(store: store, parameters: [.i32], results: []) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let destPtr = args[0].i32

            guard let bytes = self.pendingNetResponseBytes else {
                throw ItoError.wasmTrap("fetch_read called but no pending response bytes exist")
            }
            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }

            try Self.writeGuest(bytes, memory: memory, pointer: destPtr)

            self.pendingNetResponseBytes = nil
            return []
        }

        let htmlParse = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let requestPtr = args[0].i32
            let requestLen = args[1].i32

            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }

            let htmlString = try Self.guestString(memory: memory, pointer: requestPtr, length: requestLen)

            guard let module = self.htmlModule else {
                throw ItoError.hostModuleError(domain: "html", message: "HtmlModule not provided")
            }

            let elementId = try module.parse(html: htmlString)
            // RunnerLogger.bridge.debug("WasmBridge HtmlParse returning: \(elementId)")
            return [.i32(elementId)]
        }

        let htmlSelect = Function(store: store, parameters: [.i32, .i32, .i32], results: [.i64]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let elementId = args[0].i32
            let requestPtr = args[1].i32
            let requestLen = args[2].i32

            guard let memory = caller.instance?.exports[memory: "memory"],
                let alloc = caller.instance?.exports[function: "alloc"]
            else {
                throw ItoError.wasmTrap("Plugin must export memory and alloc")
            }

            let selectorString = try Self.guestString(memory: memory, pointer: requestPtr, length: requestLen)

            guard let module = self.htmlModule else {
                throw ItoError.hostModuleError(domain: "html", message: "HtmlModule not provided")
            }

            // RunnerLogger.bridge.debug("\("WasmBridge HtmlSelect(id: \(elementId)"), selector: '\(selectorString)')")
            let resultIds = try module.select(elementId: elementId, selector: selectorString)
            let resultInt32s = resultIds.map { Int32(bitPattern: $0) }
            let responseBytes = try self.postcardEncoder.encode(resultInt32s)

            let allocResult = try alloc([.i32(UInt32(responseBytes.count))])
            let responsePtr = allocResult[0].i32

            guard let refetchedMemory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Memory lost after alloc")
            }

            try Self.writeGuest(responseBytes, memory: refetchedMemory, pointer: responsePtr)

            let packed = (UInt64(responsePtr) << 32) | UInt64(UInt32(responseBytes.count))
            return [.i64(packed)]
        }

        let htmlText = Function(store: store, parameters: [.i32], results: [.i64]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let elementId = args[0].i32

            guard let alloc = caller.instance?.exports[function: "alloc"]
            else {
                throw ItoError.wasmTrap("Plugin must export alloc")
            }

            guard let module = self.htmlModule else {
                throw ItoError.hostModuleError(domain: "html", message: "HtmlModule not provided")
            }

            // RunnerLogger.bridge.debug("\("WasmBridge HtmlText(id: \(elementId)"))")
            let text = try module.text(elementId: elementId)
            let responseBytes = try self.postcardEncoder.encode(text)

            let allocResult = try alloc([.i32(UInt32(responseBytes.count))])
            let responsePtr = allocResult[0].i32

            guard let refetchedMemory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Memory lost after alloc")
            }

            try Self.writeGuest(responseBytes, memory: refetchedMemory, pointer: responsePtr)

            let packed = (UInt64(responsePtr) << 32) | UInt64(UInt32(responseBytes.count))
            return [.i64(packed)]
        }

        let htmlAttr = Function(store: store, parameters: [.i32, .i32, .i32], results: [.i64]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let elementId = args[0].i32
            let requestPtr = args[1].i32
            let requestLen = args[2].i32

            guard let memory = caller.instance?.exports[memory: "memory"],
                let alloc = caller.instance?.exports[function: "alloc"]
            else {
                throw ItoError.wasmTrap("Plugin must export memory and alloc")
            }

            let attrName = try Self.guestString(memory: memory, pointer: requestPtr, length: requestLen)

            guard let module = self.htmlModule else {
                throw ItoError.hostModuleError(domain: "html", message: "HtmlModule not provided")
            }

            // RunnerLogger.bridge.debug("\("WasmBridge HtmlAttr(id: \(elementId)"), name: '\(attrName)')")
            let attrVal = try module.attr(elementId: elementId, name: attrName)
            var responseBytes: [UInt8] = []
            if let val = attrVal {
                responseBytes.append(1)  // Option::Some
                responseBytes.append(contentsOf: try self.postcardEncoder.encode(val))
            } else {
                responseBytes.append(0)  // Option::None
            }

            let allocResult = try alloc([.i32(UInt32(responseBytes.count))])
            let responsePtr = allocResult[0].i32

            guard let refetchedMemory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Memory lost after alloc")
            }

            try Self.writeGuest(responseBytes, memory: refetchedMemory, pointer: responsePtr)

            let packed = (UInt64(responsePtr) << 32) | UInt64(UInt32(responseBytes.count))
            return [.i64(packed)]
        }

        let htmlFree = Function(store: store, parameters: [.i32], results: []) {
            [weak self] _, args in
            guard let self = self else { return [] }
            let elementId = args[0].i32

            guard let module = self.htmlModule else {
                throw ItoError.hostModuleError(domain: "html", message: "HtmlModule not provided")
            }

            // RunnerLogger.bridge.debug("\("WasmBridge HtmlFree(id: \(elementId)"))")
            module.free(elementId: elementId)
            return []
        }

        let htmlOwnText = Function(store: store, parameters: [.i32], results: [.i64]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let elementId = args[0].i32

            guard let alloc = caller.instance?.exports[function: "alloc"] else { throw ItoError.wasmTrap("Plugin must export alloc") }
            guard let module = self.htmlModule else { throw ItoError.hostModuleError(domain: "html", message: "HtmlModule not provided") }

            let text = try module.ownText(elementId: elementId)
            let responseBytes = try self.postcardEncoder.encode(text)
            let allocResult = try alloc([.i32(UInt32(responseBytes.count))])
            let responsePtr = allocResult[0].i32

            guard let refetchedMemory = caller.instance?.exports[memory: "memory"] else { throw ItoError.wasmTrap("Memory lost after alloc") }
            try Self.writeGuest(responseBytes, memory: refetchedMemory, pointer: responsePtr)
            return [.i64((UInt64(responsePtr) << 32) | UInt64(UInt32(responseBytes.count)))]
        }

        let htmlHtmlContent = Function(store: store, parameters: [.i32], results: [.i64]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let elementId = args[0].i32

            guard let alloc = caller.instance?.exports[function: "alloc"] else { throw ItoError.wasmTrap("Plugin must export alloc") }
            guard let module = self.htmlModule else { throw ItoError.hostModuleError(domain: "html", message: "HtmlModule not provided") }

            let text = try module.html(elementId: elementId)
            let responseBytes = try self.postcardEncoder.encode(text)
            let allocResult = try alloc([.i32(UInt32(responseBytes.count))])
            let responsePtr = allocResult[0].i32

            guard let refetchedMemory = caller.instance?.exports[memory: "memory"] else { throw ItoError.wasmTrap("Memory lost after alloc") }
            try Self.writeGuest(responseBytes, memory: refetchedMemory, pointer: responsePtr)
            return [.i64((UInt64(responsePtr) << 32) | UInt64(UInt32(responseBytes.count)))]
        }

        let htmlOuterHtml = Function(store: store, parameters: [.i32], results: [.i64]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let elementId = args[0].i32

            guard let alloc = caller.instance?.exports[function: "alloc"] else { throw ItoError.wasmTrap("Plugin must export alloc") }
            guard let module = self.htmlModule else { throw ItoError.hostModuleError(domain: "html", message: "HtmlModule not provided") }

            let text = try module.outerHtml(elementId: elementId)
            let responseBytes = try self.postcardEncoder.encode(text)
            let allocResult = try alloc([.i32(UInt32(responseBytes.count))])
            let responsePtr = allocResult[0].i32

            guard let refetchedMemory = caller.instance?.exports[memory: "memory"] else { throw ItoError.wasmTrap("Memory lost after alloc") }
            try Self.writeGuest(responseBytes, memory: refetchedMemory, pointer: responsePtr)
            return [.i64((UInt64(responsePtr) << 32) | UInt64(UInt32(responseBytes.count)))]
        }

        let stdprint = Function(store: store, parameters: [.i32, .i32], results: []) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let requestPtr = args[0].i32
            let requestLen = args[1].i32

            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export memory")
            }

            let string = try Self.guestString(memory: memory, pointer: requestPtr, length: requestLen)

            self.recordPrint(string)

            guard let module = self.stdModule else {
                throw ItoError.hostModuleError(domain: "std", message: "StdModule not provided")
            }

            module.print(message: string)
            return []
        }

        let defaultsSet = defaultsWrite(store: store) { module, key, value in
            module.set(key: key, value: value)
        }
        let defaultsSetSecret = defaultsWrite(store: store) { module, key, value in
            module.setSecret(key: key, value: value)
        }

        let defaultsGet = Function(store: store, parameters: [.i32, .i32], results: [.i64]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let keyPtr = args[0].i32
            let keyLen = args[1].i32

            guard let memory = caller.instance?.exports[memory: "memory"],
                let alloc = caller.instance?.exports[function: "alloc"]
            else {
                throw ItoError.wasmTrap("Plugin must export memory and alloc")
            }

            let key = try Self.guestString(memory: memory, pointer: keyPtr, length: keyLen)

            guard let module = self.defaultsModule else {
                throw ItoError.hostModuleError(
                    domain: "defaults", message: "DefaultsModule not provided")
            }

            let val = module.get(key: key)
            var responseBytes: [UInt8] = []
            if let v = val {
                responseBytes.append(1)  // Option::Some
                responseBytes.append(contentsOf: try self.postcardEncoder.encode(v))
            } else {
                responseBytes.append(0)  // Option::None
            }

            let allocResult = try alloc([.i32(UInt32(responseBytes.count))])
            let responsePtr = allocResult[0].i32

            guard let refetchedMemory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Memory lost after alloc")
            }

            try Self.writeGuest(responseBytes, memory: refetchedMemory, pointer: responsePtr)

            let packed = (UInt64(responsePtr) << 32) | UInt64(UInt32(responseBytes.count))
            return [.i64(packed)]
        }

        let defaultsRemove = Function(store: store, parameters: [.i32, .i32], results: []) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let keyPtr = args[0].i32
            let keyLen = args[1].i32

            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export memory")
            }

            let key = try Self.guestString(memory: memory, pointer: keyPtr, length: keyLen)

            guard let module = self.defaultsModule else {
                throw ItoError.hostModuleError(
                    domain: "defaults", message: "DefaultsModule not provided")
            }

            module.remove(key: key)
            return []
        }

        let envGetLanguages = Function(store: store, parameters: [], results: [.i64]) {
            [weak self] caller, _ in
            guard let self = self else { return [] }

            guard let alloc = caller.instance?.exports[function: "alloc"]
            else {
                throw ItoError.wasmTrap("Plugin must export alloc")
            }

            let langs = self.envModule?.getLanguages() ?? ["en"]
            let responseBytes = try self.postcardEncoder.encode(langs)

            let allocResult = try alloc([.i32(UInt32(responseBytes.count))])
            let responsePtr = allocResult[0].i32

            guard let refetchedMemory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Memory lost after alloc")
            }

            try Self.writeGuest(responseBytes, memory: refetchedMemory, pointer: responsePtr)

            let packed = (UInt64(responsePtr) << 32) | UInt64(UInt32(responseBytes.count))
            return [.i64(packed)]
        }

        let webviewLoadUrl = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let requestPtr = args[0].i32
            let requestLen = args[1].i32

            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }

            let requestBytes = try Self.guestBytes(memory: memory, pointer: requestPtr, length: requestLen)

            let request: WebviewRequest
            do {
                request = try self.postcardDecoder.decode(WebviewRequest.self, from: requestBytes)
            } catch {
                throw ItoError.wasmTrap("Failed to decode WebviewRequest: \(error)")
            }

            guard let response = try self.webviewForPlugin({ module, context in
                try await module.loadUrl(request: request, context: context)
            }) else { return [.i32(Self.noWebviewResult)] }
            let responseBytes = try self.postcardEncoder.encode(response)
            self.pendingWebviewResponseBytes = responseBytes
            return [.i32(UInt32(responseBytes.count))]
        }

        let webviewExecuteJs = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let requestPtr = args[0].i32
            let requestLen = args[1].i32

            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }

            let scriptString = try Self.guestString(memory: memory, pointer: requestPtr, length: requestLen)

            guard let result = try self.webviewForPlugin({ module, context in
                try await module.executeJs(script: scriptString, context: context)
            }) else { return [.i32(Self.noWebviewResult)] }
            let responseBytes = Array(result.utf8)
            self.pendingWebviewResponseBytes = responseBytes
            return [.i32(UInt32(responseBytes.count))]
        }

        let webviewReadResult = Function(store: store, parameters: [.i32], results: []) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            let destPtr = args[0].i32

            guard let bytes = self.pendingWebviewResponseBytes else {
                throw ItoError.wasmTrap("webview_read_result called but no pending response bytes exist")
            }
            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }

            try Self.writeGuest(bytes, memory: memory, pointer: destPtr)

            self.pendingWebviewResponseBytes = nil
            return []
        }

        let protectedCallV1 = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self, let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }
            self.pendingProtectedResponseBytes = nil
            let input = try self.checkedGuestBytes(
                memory: memory, pointer: args[0].i32, length: args[1].i32,
                maximum: ProtectedSourceWire.maximumRequestBytes)
            let output = self.protectedCall(input)
            guard !output.isEmpty, output.count <= Int(Int32.max) else {
                throw ItoError.wasmTrap("Protected-source response could not be encoded")
            }
            self.pendingProtectedResponseBytes = output
            return [.i32(UInt32(output.count))]
        }
        let protectedReadV1 = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self, let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }
            let (length, pending) = try Self.writePending(
                self.pendingProtectedResponseBytes, memory: memory,
                destination: args[0].i32, capacity: args[1].i32)
            self.pendingProtectedResponseBytes = pending
            return [.i32(UInt32(bitPattern: length))]
        }
        let scriptEvalV1 = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self, let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }
            self.pendingScriptResponseBytes = nil
            // An invalid range traps whether or not the engine is available.
            let input = try self.checkedGuestBytes(
                memory: memory, pointer: args[0].i32, length: args[1].i32,
                maximum: ProtectedSourceWire.maximumRequestBytes)
            // A "v": 2 request needs the native runtime; every other request the bounded engine.
            let wantsRuntime = ProtectedScriptBridge.isRuntimeRequest(input)
            guard wantsRuntime ? self.jsRuntimeAvailable() : self.scriptEvaluationAvailable() else {
                self.pendingScriptResponseBytes = try ProtectedSourceWire.encodeFailure(
                    ProtectedSourceError(code: .capabilityUnavailable), version: wantsRuntime ? 2 : 1)
                return [.i32(UInt32(self.pendingScriptResponseBytes?.count ?? 0))]
            }
            guard let token = self.activeCallToken else {
                self.pendingScriptResponseBytes = try ProtectedSourceWire.encodeFailure(
                    ProtectedSourceError(code: .missingContext))
                return [.i32(UInt32(self.pendingScriptResponseBytes?.count ?? 0))]
            }
            let cancellation = ScriptCancellation()
            let gate = self.scriptGate
            let observer = token.addCancellationObserver {
                cancellation.cancel()
                gate.wakeWaiters()
            }
            defer { token.removeCancellationObserver(observer) }
            do {
                self.pendingScriptResponseBytes = try ProtectedScriptBridge.evaluate(
                    input, cancellation: cancellation, gate: gate, jsRuntime: self.jsRuntimeHost(token: token))
            } catch let error as ProtectedSourceError {
                self.pendingScriptResponseBytes = try ProtectedSourceWire.encodeFailure(error)
            } catch {
                self.pendingScriptResponseBytes = try ProtectedSourceWire.encodeFailure(
                    ProtectedSourceError(code: .invalidResult))
            }
            guard let outputCount = self.pendingScriptResponseBytes?.count,
                  outputCount <= Int(Int32.max) else {
                throw ItoError.wasmTrap("Script response could not be encoded")
            }
            return [.i32(UInt32(outputCount))]
        }
        let scriptReadV1 = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self, let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }
            let (length, pending) = try Self.writePending(
                self.pendingScriptResponseBytes, memory: memory,
                destination: args[0].i32, capacity: args[1].i32)
            self.pendingScriptResponseBytes = pending
            return [.i32(UInt32(bitPattern: length))]
        }
        let cookieCallV1 = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self, let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }
            self.pendingCookieResponseBytes = nil
            let input = try self.checkedGuestBytes(memory: memory, pointer: args[0].i32,
                length: args[1].i32, maximum: ProtectedSourceWire.maximumRequestBytes)
            let output = self.cookieCall(input)
            guard !output.isEmpty else { throw ItoError.wasmTrap("Cookie response could not be encoded") }
            self.pendingCookieResponseBytes = output
            return [.i32(UInt32(output.count))]
        }
        let cookieReadV1 = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self, let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }
            let (length, pending) = try Self.writePending(self.pendingCookieResponseBytes,
                memory: memory, destination: args[0].i32, capacity: args[1].i32)
            self.pendingCookieResponseBytes = pending
            return [.i32(UInt32(bitPattern: length))]
        }
        let verificationCallV1 = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self, let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }
            self.pendingVerificationResponseBytes = nil
            let input = try self.checkedGuestBytes(memory: memory, pointer: args[0].i32,
                length: args[1].i32, maximum: ProtectedSourceWire.maximumRequestBytes)
            let output = self.verificationCall(input)
            guard !output.isEmpty else { throw ItoError.wasmTrap("Verification response could not be encoded") }
            self.pendingVerificationResponseBytes = output
            return [.i32(UInt32(output.count))]
        }
        let verificationReadV1 = Function(store: store, parameters: [.i32, .i32], results: [.i32]) {
            [weak self] caller, args in
            guard let self, let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export linear memory")
            }
            let (length, pending) = try Self.writePending(self.pendingVerificationResponseBytes,
                memory: memory, destination: args[0].i32, capacity: args[1].i32)
            self.pendingVerificationResponseBytes = pending
            return [.i32(UInt32(bitPattern: length))]
        }
        // Reads no memory and does no host work, so it needs no watchdog and no call token.
        let clockNowV1 = Function(store: store, parameters: [], results: [.i64]) { [weak self] _, _ in
            [.i64(UInt64(bitPattern: self?.clockModule.nowMilliseconds() ?? 0))]
        }
        return [
            "ito:core/clock": ["now_v1": clockNowV1],
            "ito:core/cookies": ["call_v1": cookieCallV1, "read_v1": cookieReadV1],
            "ito:core/verify": ["call_v1": verificationCallV1, "read_v1": verificationReadV1],
            "ito:core/script": [
                "eval_v1": scriptEvalV1,
                "read_v1": scriptReadV1
            ],
            "ito:core/protected": [
                "call_v1": protectedCallV1,
                "read_v1": protectedReadV1
            ],
            "ito:core/net": [
                "fetch": netFetch,
                "fetch_v2": netFetchV2,
                "fetch_batch": netFetchBatch,
                "fetch_v3": netFetchV3,
                "fetch_batch_v3": netFetchBatchV3,
                "fetch_read": netFetchRead
            ],
            "ito:core/html": [
                "parse": htmlParse,
                "select": htmlSelect,
                "text": htmlText,
                "attr": htmlAttr,
                "free": htmlFree,
                "own_text": htmlOwnText,
                "html_content": htmlHtmlContent,
                "outer_html": htmlOuterHtml
            ],
            "ito:core/std": ["print": stdprint],
            "ito:core/defaults": [
                "set": defaultsSet,
                "get": defaultsGet,
                "remove": defaultsRemove,
                "set_secret": defaultsSetSecret
            ],
            "ito:core/env": [
                "get_languages": envGetLanguages
            ],
            "ito:core/webview": [
                "webview_load_url": webviewLoadUrl,
                "webview_execute_js": webviewExecuteJs,
                "webview_read_result": webviewReadResult
            ]
        ]
    }

    /// A `(key, value)` defaults import: reads both strings from the plugin's memory and hands
    /// them to `write` with the defaults module.
    private func defaultsWrite(
        store: Store,
        _ write: @escaping (any DefaultsModule, String, String) -> Void
    ) -> Function {
        Function(store: store, parameters: [.i32, .i32, .i32, .i32], results: []) {
            [weak self] caller, args in
            guard let self = self else { return [] }
            guard let memory = caller.instance?.exports[memory: "memory"] else {
                throw ItoError.wasmTrap("Plugin must export memory")
            }
            let key = try Self.guestString(memory: memory, pointer: args[0].i32, length: args[1].i32)
            let value = try Self.guestString(memory: memory, pointer: args[2].i32, length: args[3].i32)
            guard let module = self.defaultsModule else {
                throw ItoError.hostModuleError(
                    domain: "defaults", message: "DefaultsModule not provided")
            }
            write(module, key, value)
            return []
        }
    }
}
