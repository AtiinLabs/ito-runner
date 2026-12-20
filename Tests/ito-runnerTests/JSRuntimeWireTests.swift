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
            #"{"v":2,"kind":"script","source":"1","timeout_ms":2000,"max_output_bytes":100,"net":{"max_requests":0}}"#,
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
        try await offCooperativePool {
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
