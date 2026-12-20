import Foundation
import Testing
@testable import ito_runner

private func object(_ bytes: [UInt8]) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any])
}

private func errorCode(_ bytes: [UInt8]) throws -> (version: Int, code: String) {
    let o = try object(bytes)
    #expect(o["ok"] as? Bool == false)
    let error = try #require(o["error"] as? [String: Any])
    return (o["v"] as? Int ?? -1, try #require(error["code"] as? String))
}

/// A v1 failure is thrown; the bridge encodes it as a v1 answer.
private func v1ErrorCode(_ json: String) throws -> String {
    do { _ = try evaluate(json); return "none" } catch let error as ProtectedSourceError { return error.code.rawValue }
}

private func evaluate(_ json: String, host: JSRuntimeHost = JSRuntimeHost()) throws -> [UInt8] {
    try ProtectedScriptBridge.evaluate(Array(json.utf8), cancellation: ScriptCancellation(), jsRuntime: host)
}

@Suite(.serialized)
struct JSRuntimeWireTests {
    @Test func aVersionTwoRequestRunsOnTheNativeRuntime() throws {
        let answer = try object(evaluate(#"{"v":2,"kind":"script","source":"typeof Promise + ':' + (await 1)","timeout_ms":5000,"max_output_bytes":100}"#))
        #expect(answer["v"] as? Int == 2)
        #expect(answer["ok"] as? Bool == true)
        let value = try #require(answer["value"] as? [String: Any])
        #expect(value["kind"] as? String == "script_result")
        #expect(value["text"] as? String == "function:1")
        let stats = try #require(value["stats"] as? [String: Any])
        #expect(Set(stats.keys) == ["wall_ms", "cpu_ms", "requests"])
        #expect(stats["requests"] as? Int == 0)

        let module = try object(evaluate(#"{"v":2,"kind":"module","source":"import {x} from 'ito:m'; export default String(x)","timeout_ms":5000,"max_output_bytes":10,"modules":{"ito:m":"export const x = 7;"}}"#))
        #expect((module["value"] as? [String: Any])?["text"] as? String == "7")
    }

    @Test func versionOneStaysOnTheBoundedEngine() throws {
        // The bounded engine has no Promise; the native runtime has. Same key set as always.
        let answer = try object(evaluate(#"{"v":1,"source":"typeof Promise","timeout_ms":2000,"max_output_bytes":100}"#))
        #expect(answer["v"] as? Int == 1)
        #expect((answer["value"] as? [String: Any])?["text"] as? String == "undefined")
        #expect((answer["value"] as? [String: Any])?["stats"] == nil)
        // v1 still demands exactly its four keys and its own version.
        #expect(try v1ErrorCode(#"{"v":1,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100}"#) == "invalid_request")
        #expect(try v1ErrorCode(#"{"v":0,"source":"1","timeout_ms":2000,"max_output_bytes":100}"#) == "unsupported_version")
        #expect(try v1ErrorCode(#"{"v":3,"source":"1","timeout_ms":2000,"max_output_bytes":100}"#) == "unsupported_version")
        // A v1 request is untouched by an unavailable native runtime.
        var host = JSRuntimeHost()
        host.isAvailable = { false }
        #expect(try object(evaluate(#"{"v":1,"source":"'ok'","timeout_ms":2000,"max_output_bytes":100}"#, host: host))["ok"] as? Bool == true)
    }

    @Test func malformedVersionTwoRequestsAreRejectedAsVersionTwoFailures() throws {
        let bad = [
            #"{"v":2,"source":"1","timeout_ms":2000,"max_output_bytes":100}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000}"#,
            #"{"v":2,"kind":"worker","source":"1","timeout_ms":2000,"max_output_bytes":100}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"extra":1}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":"2000","max_output_bytes":100}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000.5,"max_output_bytes":100}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":0,"max_output_bytes":100}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":60001,"max_output_bytes":100}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"cpu_ms":15001}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"heap_bytes":1}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"net":{"max_requests":65}}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"net":{"max_requests":1,"redirect":"any"}}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"net":[]}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"net":{"max_requests":1,"surprise":true}}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"net":{"max_requests":1,"allowance":{"transmissions":1}}}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"origin":"file:///etc"}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"modules":{"":"x"}}"#,
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"modules":{"a":1}}"#
        ]
        for json in bad {
            let result = try errorCode(evaluate(json))
            #expect(result == (2, "invalid_request"), "\(json)")
        }
    }

    @Test func onlyTheExactIntegerTwoSelectsTheRuntime() throws {
        for version in ["2.5", "2.0", "true", "\"2\"", "3", "1.9999999"] {
            let json = #"{"v":\#(version),"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100}"#
            // Anything else is a v1 request, and not a well-formed one.
            let code = try v1ErrorCode(json)
            #expect(code == "invalid_request" || code == "unsupported_version", "\(version)")
        }
    }

    /// Request bytes exactly as ito-rs `encode_request_v2` produces them (`Fixtures/V2Requests`).
    @Test func everyItoRsGoldenRequestIsAccepted() async throws {
        let directory = try #require(Bundle.module.url(forResource: "V2Requests", withExtension: nil, subdirectory: "Fixtures"))
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        #expect(files.count == 5)
        for file in files {
            let bytes = Array(try Data(contentsOf: file))
            let name = file.lastPathComponent
            try await offCooperativePool { () throws -> Void in
                var host = JSRuntimeHost()
                host.transport = { _ in FakeJSTransport(FakeJSTransport.ok("")) }
                let answer = try object(ProtectedScriptBridge.evaluate(bytes, cancellation: ScriptCancellation(), jsRuntime: host))
                #expect(answer["v"] as? Int == 2, "\(name)")
                if name == "module_in_memory_modules.json" {
                    #expect(answer["ok"] as? Bool == true, "\(name)")
                    #expect((answer["value"] as? [String: Any])?["text"] as? String == "1", "\(name)")
                } else {
                    // The scripts return the number 1: a well-formed request whose result is not a string.
                    #expect((answer["error"] as? [String: Any])?["code"] as? String == "invalid_result", "\(name)")
                }
            }
        }
    }

    @Test func aZeroRequestBudgetAdmitsNoRequestAndNeedsNoTransport() async throws {
        let json = #"{"v":2,"kind":"script","source":"await fetch('https://a.example/')","origin":"https://example.site/","timeout_ms":10000,"cpu_ms":5000,"heap_bytes":33554432,"max_output_bytes":65536,"net":{"max_requests":0,"redirect":"within_site","allowance":{"transmissions":1,"rate_limit_retries":0,"challenge_recoveries":0},"pacing":null},"modules":{}}"#
        try await offCooperativePool { () throws -> Void in
            #expect(try errorCode(evaluate(json)) == (2, "network_refused"))
        }
    }

    @Test func availabilityAndNetworkGating() throws {
        var host = JSRuntimeHost()
        host.isAvailable = { false }
        #expect(try errorCode(evaluate(#"{"v":2,"kind":"script","source":"'x'","timeout_ms":2000,"max_output_bytes":100}"#, host: host)) == (2, "capability_unavailable"))
        // A request that asks for the network when the host has no transport.
        #expect(try errorCode(evaluate(#"{"v":2,"kind":"script","source":"'x'","timeout_ms":2000,"max_output_bytes":100,"net":{"max_requests":2}}"#)) == (2, "capability_unavailable"))
        // Without `net` there is no network at all.
        #expect(try errorCode(evaluate(#"{"v":2,"kind":"script","source":"await fetch('https://a.example/')","timeout_ms":2000,"max_output_bytes":100}"#)) == (2, "network_refused"))
        let big = String(repeating: "a", count: ProtectedSourceWire.maximumSourceBytes + 1)
        #expect(try errorCode(evaluate(#"{"v":2,"kind":"script","source":"\#(big)","timeout_ms":2000,"max_output_bytes":100}"#)) == (2, "source_limit"))
    }

    @Test func netTermsReachTheTransportFactory() async throws {
        try await offCooperativePool { () throws -> Void in
            final class Captured: @unchecked Sendable { var policy: JSRuntimeNetworkPolicy? }
            let captured = Captured()
            var host = JSRuntimeHost()
            host.transport = { policy in
                captured.policy = policy
                return FakeJSTransport(FakeJSTransport.ok("net-ok"))
            }
            let json = #"""
            {"v":2,"kind":"script","origin":"https://s.example/","source":"await (await fetch('/x')).text()","timeout_ms":5000,"max_output_bytes":100,
             "net":{"max_requests":3,"allowance":{"transmissions":2,"rate_limit_retries":1,"challenge_recoveries":0},
                    "pacing":{"permits":1,"window_ms":1000,"min_gap_ms":10,"jitter_ms":0,"max_queue_wait_ms":500}}}
            """#
            let answer = try object(evaluate(json, host: host))
            #expect((answer["value"] as? [String: Any])?["text"] as? String == "net-ok")
            let policy = try #require(captured.policy)
            #expect(policy.maxRequests == 3)
            #expect(policy.origin == "https://s.example/")
            #expect(policy.allowance == AllowanceV3(transmissions: 2, rateLimitRetries: 1, challengeRecoveries: 0))
            #expect(policy.pacing == PacingV3(permits: 1, windowMs: 1000, minGapMs: 10, jitterMs: 0, maxQueueWaitMs: 500))
            let stats = try #require((answer["value"] as? [String: Any])?["stats"] as? [String: Any])
            #expect(stats["requests"] as? Int == 1)
        }
    }

    @Test func everyFailureHasItsWireCode() throws {
        let expected: [(JSRuntimeFailure, String)] = [
            (.invalidRequest, "invalid_request"), (.unavailable, "capability_unavailable"), (.syntax, "script_syntax"),
            (.exception, "script_exception"), (.timedOut, "deadline_exceeded"), (.cpuLimit, "cpu_limit"),
            (.cancelled, "cancelled"), (.heapLimit, "heap_limit"), (.stackLimit, "stack_limit"),
            (.outputLimit, "output_limit"), (.nonString, "invalid_result"), (.unsettled, "unsettled"),
            (.moduleLoadFailed, "module_load_failed"), (.requestLimit, "request_limit"), (.networkRefused, "network_refused")
        ]
        for (failure, code) in expected {
            var host = JSRuntimeHost()
            host.execute = { _, _ in throw failure }
            let result = try errorCode(evaluate(#"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100}"#, host: host))
            #expect(result == (2, code))
        }
    }

    @Test func aCancelledV2WaiterWakesAndAnswersAV2Failure() async throws {
        let waiting = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        nonisolated(unsafe) let bridge = WasmBridge()
        bridge.jsRuntimeGate = ScriptEvaluationGate(willWait: { waiting.signal() })
        bridge.jsRuntimeExecuteOverride = { _, _ in
            entered.signal()
            release.wait()
            return JSRuntimeOutput(text: "held", wallMilliseconds: 0, cpuMilliseconds: 0, requests: 0)
        }
        let request = Array(#"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100}"#.utf8)
        let holderToken = CallToken(context: .test)
        let waiterToken = CallToken(context: .test)
        let holder = OffPool { try bridge.evaluateScript(request, token: holderToken) }
        await waitSignal(entered)
        let waiter = OffPool { try bridge.evaluateScript(request, token: waiterToken) }
        await waitSignal(waiting)
        // The waiter is queued behind the holder; cancelling its call must end the wait, not the holder.
        waiterToken.cancel()
        let answer = try object(try await waiter.value())
        #expect(answer["v"] as? Int == 2)
        #expect((answer["error"] as? [String: Any])?["code"] as? String == "cancelled")
        release.signal()
        #expect((try object(try await holder.value())["ok"] as? Bool) == true)
    }

    @Test func aMissingContextAndEarlyFailuresAnswerInTheRequestsVersion() throws {
        let bridge = WasmBridge()
        let v2 = Array(#"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100}"#.utf8)
        #expect(try errorCode(bridge.evaluateScript(v2, token: nil)) == (2, "missing_context"))
        let v1 = Array(#"{"v":1,"source":"1","timeout_ms":2000,"max_output_bytes":100}"#.utf8)
        #expect(try errorCode(bridge.evaluateScript(v1, token: nil)) == (1, "missing_context"))
        // Failures found before the request is parsed (ill-formed UTF-8, a repeated key) are v2 failures too.
        let badUTF8 = Array(#"{"v":2,"kind":"script","source":"1"#.utf8) + [0xFF] + Array(#"","timeout_ms":2000,"max_output_bytes":100}"#.utf8)
        #expect(try errorCode(bridge.evaluateScript(badUTF8, token: CallToken(context: .test))) == (2, "invalid_request"))
        let repeated = Array(#"{"v":2,"kind":"script","source":"1","source":"2","timeout_ms":2000,"max_output_bytes":100}"#.utf8)
        #expect(try errorCode(bridge.evaluateScript(repeated, token: CallToken(context: .test))) == (2, "invalid_request"))
        // A malformed v2 body reaches the bridge's own check and is answered as v2.
        let bad = Array(#"{"v":2,"kind":"script","source":"1"}"#.utf8)
        #expect(try errorCode(bridge.evaluateScript(bad, token: CallToken(context: .test))) == (2, "invalid_request"))
    }

    @Test func theCapabilityIsAdvertisedOnlyWhenTheRuntimeIsAvailable() throws {
        func features(available: Bool) throws -> Set<String> {
            let bridge = WasmBridge()
            bridge.activeCallToken = CallToken(context: .test)
            bridge.jsRuntimeAvailable = { available }
            let answer = try object(bridge.protectedCall(Array(#"{"v":1,"op":"capabilities"}"#.utf8)))
            let value = try #require(answer["value"] as? [String: Any])
            return Set(try #require(value["features"] as? [String]))
        }
        #expect(try features(available: true).contains("js_runtime_v1"))
        #expect(try features(available: true).contains("script_eval_v1"))
        #expect(try !features(available: false).contains("js_runtime_v1"))
        #expect(try features(available: false).contains("script_eval_v1"))
    }
}
