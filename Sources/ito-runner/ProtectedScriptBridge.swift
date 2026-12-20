import Foundation

/// Validates the v1 script request and maps bounded-engine failures to stable wire codes.
enum ProtectedScriptBridge {
    private struct Request: Decodable {
        let version: Int
        let source: String
        let timeoutMS: UInt32
        let maxOutputBytes: UInt32
        enum CodingKeys: String, CodingKey, CaseIterable {
            case version = "v", source, timeoutMS = "timeout_ms", maxOutputBytes = "max_output_bytes"
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard Set(c.allKeys) == Set(CodingKeys.allCases) else { throw ProtectedSourceError(code: .invalidRequest) }
            version = try c.decode(Int.self, forKey: .version)
            source = try c.decode(String.self, forKey: .source)
            timeoutMS = try c.decode(UInt32.self, forKey: .timeoutMS)
            maxOutputBytes = try c.decode(UInt32.self, forKey: .maxOutputBytes)
        }
    }

    /// Whether the request is a `"v": 2` envelope, which the native runtime serves instead of the bounded engine.
    /// Only the version is read, so ill-formed UTF-8 elsewhere in the request does not hide it: the caller then
    /// answers the request's own validation failure in the envelope of the version it asked for.
    static func isRuntimeRequest(_ bytes: [UInt8]) -> Bool {
        guard bytes.count <= ProtectedSourceWire.maximumRequestBytes,
              let object = try? JSONSerialization.jsonObject(
                  with: Data(String(decoding: bytes, as: UTF8.self).utf8)) as? [String: Any],
              let version = object["v"] as? NSNumber, CFGetTypeID(version) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(version) else { return false }
        // Only the exact integer 2 selects the runtime: 2.5, 2.0 and `true` do not.
        return version.int64Value == 2
    }

    /// The one gate every runner's evaluations share.
    static let gate = ScriptEvaluationGate()

    static func evaluate(
        _ bytes: [UInt8], cancellation: ScriptCancellation, gate: ScriptEvaluationGate = ProtectedScriptBridge.gate,
        jsRuntime: JSRuntimeHost = JSRuntimeHost()
    ) throws -> [UInt8] {
        guard bytes.count <= ProtectedSourceWire.maximumRequestBytes,
              String(bytes: bytes, encoding: .utf8) != nil else { throw ProtectedSourceError(code: .invalidRequest) }
        try ProtectedSourceWire.validateUniqueJSONKeys(bytes)
        // `"v": 2` selects the native runtime (js_runtime_v1); everything else is the bounded v1 engine.
        if isRuntimeRequest(bytes) {
            return try ProtectedJSRuntimeBridge.evaluate(bytes, cancellation: cancellation, host: jsRuntime)
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
              Set(object.keys) == Set(["v", "source", "timeout_ms", "max_output_bytes"]) else {
            throw ProtectedSourceError(code: .invalidRequest)
        }
        let request: Request
        do { request = try JSONDecoder().decode(Request.self, from: Data(bytes)) }
        catch let error as ProtectedSourceError { throw error }
        catch { throw ProtectedSourceError(code: .invalidRequest) }
        guard request.version == 1 else { throw ProtectedSourceError(code: .unsupportedVersion) }
        guard request.source.utf8.count <= ProtectedSourceWire.maximumSourceBytes else {
            throw ProtectedSourceError(code: .sourceLimit)
        }
        return try gate.withPermit(cancellation: cancellation) {
            do {
                let text = try BoundedScriptExecutor.evaluate(
                    source: request.source, timeoutMilliseconds: request.timeoutMS,
                    maxOutputBytes: request.maxOutputBytes, cancellation: cancellation)
                let data = try JSONSerialization.data(withJSONObject: [
                    "v": 1, "ok": true, "value": ["kind": "script_result", "text": text]
                ], options: [.sortedKeys])
                guard data.count <= ProtectedSourceWire.maximumResponseBytes else {
                    throw ProtectedSourceError(code: .outputLimit)
                }
                return Array(data)
            } catch let error as BoundedScriptError {
                let code: ProtectedSourceErrorCode
                switch error {
                case .invalidRequest: code = .invalidRequest
                case .syntax: code = .scriptSyntax
                case .exception: code = .scriptException
                case .timedOut: code = .deadlineExceeded
                case .cancelled: code = .cancelled
                case .memoryLimit: code = .heapLimit
                case .stackLimit: code = .stackLimit
                case .outputLimit: code = .outputLimit
                case .nonString: code = .invalidResult
                }
                return try ProtectedSourceWire.encodeFailure(ProtectedSourceError(code: code))
            }
        }
    }
}

final class ScriptEvaluationGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var occupied = false
    /// Called, with the gate's lock held, right before a waiter blocks. Lets a test act only once a
    /// waiter is queued without observing it by timing.
    private let willWait: (@Sendable () -> Void)?

    init(willWait: (@Sendable () -> Void)? = nil) { self.willWait = willWait }

    /// Waits for the single permit. The wait ends when the holder releases it, or when the caller's
    /// cancellation is set and `wakeWaiters()` broadcasts; the call token's observer does both on
    /// cancellation or any terminal outcome. No host-call watchdog runs while waiting, so the wait
    /// otherwise lasts until the holder's script ends, which its `timeout_ms` bounds.
    func withPermit<T>(cancellation: ScriptCancellation, _ operation: () throws -> T) throws -> T {
        condition.lock()
        while occupied && !cancellation.isCancelled {
            willWait?()
            condition.wait()
        }
        guard !cancellation.isCancelled else {
            condition.unlock()
            throw ProtectedSourceError(code: .cancelled)
        }
        occupied = true
        condition.unlock()
        defer {
            condition.lock()
            occupied = false
            condition.broadcast()
            condition.unlock()
        }
        return try operation()
    }

    func wakeWaiters() {
        condition.lock()
        condition.broadcast()
        condition.unlock()
    }
}
