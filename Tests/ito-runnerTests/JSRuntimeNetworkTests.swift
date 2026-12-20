import Foundation
import Testing
@testable import ito_runner

/// The runtime's fetch, XMLHttpRequest and https imports run entirely through an injected transport, so
/// none of these tests touches the network.
@Suite(.serialized)
struct JSRuntimeNetworkTests {
    @Test func fetchResolvesRelativeURLsAndCarriesMethodHeadersAndBody() async throws {
        try await offCooperativePool {
            let transport = FakeJSTransport(FakeJSTransport.ok("pong", status: 201, headers: [("x-seen", "yes"), ("content-type", "text/plain")]))
            let out = try runJS("""
                const r = await fetch('/api/ping?x=1', { method: 'POST', headers: { 'X-Token': 'abc', 'content-type': 'text/plain' }, body: 'payload' });
                [r.status, r.url, r.headers.get('x-seen'), await r.text()].join('|')
                """, origin: "https://site.example/app/", transport: transport)
            #expect(out == "201|https://site.example/api/ping?x=1|yes|pong")
            let request = try #require(transport.requests.first)
            #expect(transport.requests.count == 1)
            #expect(request.method == "POST")
            #expect(request.url == "https://site.example/api/ping?x=1")
            #expect(request.body == Data("payload".utf8))
            #expect(request.kind == .xhr)
            #expect(request.redirect == .follow)
            #expect(request.headers.contains { $0.name.lowercased() == "x-token" && $0.value == "abc" })
        }
    }

    @Test func redirectModesReachTheTransport() async throws {
        try await offCooperativePool {
            let transport = FakeJSTransport(FakeJSTransport.ok("", status: 302, headers: [("location", "/next")]))
            let out = try runJS("""
                const m = await fetch('https://a.example/x', { redirect: 'manual' });
                let errored = 'no';
                try { await fetch('https://a.example/y', { redirect: 'error' }); } catch { errored = 'yes'; }
                const f = await fetch('https://a.example/z');
                [m.status, m.headers.get('location'), errored, f.status].join()
                """, transport: transport)
            #expect(out == "302,/next,yes,302")
            #expect(transport.requests.map(\.redirect) == [.manual, .manual, .follow])
        }
    }

    @Test func xmlHttpRequestAndHttpsModuleImportsUseTheTransport() async throws {
        try await offCooperativePool {
            let transport = FakeJSTransport { request in
                let body = request.url.hasSuffix(".js") ? "export default 'imported';" : "xhr-body"
                return JSHTTPResponse(status: 200, finalURL: request.url, headers: [], body: Data(body.utf8))
            }
            let out = try runJS("""
                const xhr = await new Promise((resolve, reject) => {
                  const x = new XMLHttpRequest();
                  x.open('GET', '/data');
                  x.onload = () => resolve(x.status + ':' + x.responseText);
                  x.onerror = () => reject(new Error('xhr'));
                  x.send();
                });
                const mod = await import('https://cdn.example/lib/m.js');
                xhr + '|' + mod.default
                """, origin: "https://site.example/", transport: transport)
            #expect(out == "200:xhr-body|imported")
            #expect(transport.requests.map(\.url) == ["https://site.example/data", "https://cdn.example/lib/m.js"])
            #expect(transport.requests.map(\.kind) == [.xhr, .script])
        }
    }

    @Test func requestBudgetIsEnforcedAndCounted() async throws {
        try await offCooperativePool {
            let transport = FakeJSTransport(FakeJSTransport.ok("ok"))
            #expect(jsFailure {
                try runJS("await fetch('https://a.example/1'); await fetch('https://a.example/2'); await fetch('https://a.example/3'); 'done'",
                          transport: transport, maxRequests: 2)
            } == .requestLimit)
            #expect(transport.requests.count == 2)
            // A script that survives the refusal keeps its result; the count is reported.
            let request = JSRuntimeRequest(
                kind: .script, source: "await fetch('https://a.example/1'); let r = 'sent'; try { await fetch('https://a.example/2') } catch { r += '+refused' } r",
                network: JSRuntimeNetwork(maxRequests: 1, transport: FakeJSTransport(FakeJSTransport.ok(""))))
            let output = try JSRuntimeExecutor.run(request, cancellation: ScriptCancellation())
            #expect(output.text == "sent+refused")
            #expect(output.requests == 1)
        }
    }

    @Test func transportFailuresSurfaceAsNetworkErrorsAndPolicyRefusalsAsNetworkRefused() async throws {
        try await offCooperativePool {
            #expect(jsFailure {
                try runJS("await fetch('https://a.example/')", transport: FakeJSTransport { _ in throw JSHTTPFailure.refused })
            } == .exception)
            #expect((try? runJS("try { await fetch('https://a.example/') } catch (e) { e.name + ':' + (e instanceof TypeError) }",
                                transport: FakeJSTransport { _ in throw JSHTTPFailure.network })) == "TypeError:true")
            #expect((try? runJS("try { await fetch('https://a.example/') } catch (e) { e.message }",
                                transport: FakeJSTransport { _ in throw JSHTTPFailure.timedOut })) == "Network request timed out")
        }
    }

    @Test func aRefusedModuleImportIsNetworkRefused() async throws {
        try await offCooperativePool {
            #expect(jsFailure {
                try runJS("await import('https://a.example/m.js')", transport: FakeJSTransport { _ in throw JSHTTPFailure.refused })
            } == .networkRefused)
            #expect(jsFailure {
                try runJS("await import('https://a.example/m.js')", transport: FakeJSTransport(FakeJSTransport.ok("x", status: 404)))
            } == .moduleLoadFailed)
            #expect(jsFailure { try runJS("await import('ftp://a.example/m.js')", transport: FakeJSTransport(FakeJSTransport.ok(""))) } == .moduleLoadFailed)
        }
    }

    // MARK: cancellation reaches in-flight requests

    @Test func cancellingTheEvaluationCancelsTheInFlightRequest() async throws {
        try await offCooperativePool {
            let transport = FakeJSTransport(FakeJSTransport.hang)
            let cancellation = ScriptCancellation()
            DispatchQueue.global().async {
                transport.started.wait()
                cancellation.cancel()
            }
            #expect(jsFailure { try runJS("await fetch('https://a.example/slow'); 'x'", transport: transport, cancellation: cancellation) } == .cancelled)
            #expect(transport.cancelledSignal.wait(timeout: .now() + 5) == .success)
            #expect(transport.cancelled.count == 1)
        }
    }

    @Test func theWallDeadlineCancelsTheInFlightRequest() async throws {
        try await offCooperativePool {
            let transport = FakeJSTransport(FakeJSTransport.hang)
            let limits = JSRuntimeLimits(wallMilliseconds: 300)
            #expect(jsFailure { try runJS("await fetch('https://a.example/slow'); 'x'", limits: limits, transport: transport) } == .timedOut)
            #expect(transport.cancelledSignal.wait(timeout: .now() + 5) == .success)
        }
    }

    @Test func settlingCancelsRequestsTheScriptNeverAwaited() async throws {
        try await offCooperativePool {
            let transport = FakeJSTransport(FakeJSTransport.hang)
            let out = try runJS("fetch('https://a.example/forgotten').catch(() => {}); await new Promise(r => setTimeout(r, 30)); 'finished'", transport: transport)
            #expect(out == "finished")
            #expect(transport.cancelledSignal.wait(timeout: .now() + 5) == .success)
        }
    }

    @Test func abortControllerAbortsTheRequest() async throws {
        try await offCooperativePool {
            let transport = FakeJSTransport(FakeJSTransport.hang)
            let out = try runJS("""
                const c = new AbortController();
                const p = fetch('https://a.example/slow', { signal: c.signal });
                setTimeout(() => c.abort(), 20);
                try { await p; 'resolved' } catch (e) { e.name }
                """, transport: transport)
            #expect(out == "AbortError")
            #expect(transport.cancelledSignal.wait(timeout: .now() + 5) == .success)
        }
    }

    @Test func aBlockingHttpsImportIsCancellable() async throws {
        try await offCooperativePool {
            let transport = FakeJSTransport(FakeJSTransport.hang)
            let cancellation = ScriptCancellation()
            DispatchQueue.global().async {
                transport.started.wait()
                cancellation.cancel()
            }
            #expect(jsFailure { try runJS("await import('https://a.example/slow.js'); 'x'", transport: transport, cancellation: cancellation) } == .cancelled)
            #expect(transport.cancelledSignal.wait(timeout: .now() + 5) == .success)
        }
    }
}

// MARK: - The production transport (profiled fetch)

private final class RecordingProfiledNet: ProfiledNetModule, ProfiledNetCapabilities, @unchecked Sendable {
    let supportsPacing = false
    let supportsRequestProfiles: Bool
    private let lock = NSLock()
    private var seen: [NetRequestV3] = []
    private let respond: @Sendable (NetRequestV3) -> NetResponseV3

    init(profiles: Bool, respond: @escaping @Sendable (NetRequestV3) -> NetResponseV3) {
        supportsRequestProfiles = profiles
        self.respond = respond
    }

    var requests: [NetRequestV3] { lock.withLock { seen } }

    func fetch(request: NetRequestV3, context: NetworkOperationContext) async throws -> NetResponseV3 {
        lock.withLock { seen.append(request) }
        return respond(request)
    }
}

private let meta = MetaV3.none

@Suite(.serialized)
struct JSRuntimeProfiledTransportTests {
    private func transport(
        net: RecordingProfiledNet, origin: String? = "https://site.example/"
    ) -> (ProfiledJSNetworkTransport, WasmBridge) {
        let bridge = WasmBridge()
        bridge.activeCallToken = CallToken(context: .test)
        bridge.profiledNetModule = net
        let policy = JSRuntimeNetworkPolicy(
            origin: origin, allowance: AllowanceV3(transmissions: 2, rateLimitRetries: 1, challengeRecoveries: 0),
            pacing: nil, maxRequests: 4)
        return (ProfiledJSNetworkTransport(bridge: bridge, policy: policy), bridge)
    }

    private func request(
        _ url: String = "https://site.example/a", kind: JSHTTPRequest.Kind = .xhr, redirect: JSHTTPRequest.Redirect = .follow,
        headers: [(name: String, value: String)] = []
    ) -> JSHTTPRequest {
        JSHTTPRequest(id: 1, kind: kind, method: "get", url: url, headers: headers, body: nil, redirect: redirect, timeoutMilliseconds: 0)
    }

    @Test func requestsCarryTheHostPolicyAndNotTheScriptsIdentityHeaders() async throws {
        let net = RecordingProfiledNet(profiles: true) { request in
            NetResponseV3(status: 200, headers: ["Set-Cookie": "sid=1", "X-Seen": "1", "set-cookie2": "x"],
                          body: [104, 105], finalURL: "https://site.example/final", meta: meta)
        }
        let (transport, _) = transport(net: net)
        let response = try await transport.perform(request(
            kind: .script, headers: [("X-Ok", "1"), ("X-Ok", "2"), ("Cookie", "stolen=1"), ("User-Agent", "evil"),
                                     ("Sec-Fetch-Mode", "x"), ("Proxy-Authorization", "x"), ("Origin", "https://evil"), ("Referer", "x")]))
        #expect(response.status == 200)
        #expect(response.finalURL == "https://site.example/final")
        #expect(response.body == Data("hi".utf8))
        #expect(Set(response.headers.map { $0.name.lowercased() }) == ["x-seen"])

        let sent = try #require(net.requests.first)
        #expect(sent.request.method == "GET")
        #expect(sent.request.headers == ["X-Ok": "1, 2"])
        #expect(sent.policy.fetchKind == .script)
        #expect(sent.policy.initiator == "https://site.example/")
        #expect(sent.policy.redirect == .followWithinSite)
        #expect(sent.policy.maxRedirects == 5)
        #expect(sent.policy.allowance == AllowanceV3(transmissions: 2, rateLimitRetries: 1, challengeRecoveries: 0))

        _ = try await transport.perform(request(redirect: .manual))
        #expect(net.requests[1].policy.redirect == .refuse)
        #expect(net.requests[1].policy.maxRedirects == 0)
        #expect(net.requests[1].policy.fetchKind == .xhr)
    }

    @Test func aHostWithoutRequestProfilesGetsNoProfileFields() async throws {
        let net = RecordingProfiledNet(profiles: false) { _ in
            NetResponseV3(status: 204, headers: [:], body: [], finalURL: "https://site.example/a", meta: meta)
        }
        let (transport, _) = transport(net: net)
        _ = try await transport.perform(request())
        let policy = try #require(net.requests.first?.policy)
        #expect(policy.fetchKind == .none)
        #expect(policy.initiator == nil)
    }

    @Test func hostFailuresMapToTransportFailures() async {
        let cases: [(NetFailureV3, JSHTTPFailure)] = [
            (.admissionRefused, .refused), (.foregroundRequired, .refused), (.budgetExhausted, .refused),
            (.redirectRefused, .refused), (.pacingUnavailable, .refused), (.invalidRequest, .refused),
            (.timedOut, .timedOut), (.cancelled, .cancelled), (.responseTooLarge, .tooLarge), (.network, .network)
        ]
        for (host, expected) in cases {
            let net = RecordingProfiledNet(profiles: true) { _ in .failed(host) }
            let (transport, _) = transport(net: net)
            do { _ = try await transport.perform(request()); Issue.record("expected \(expected)") }
            catch { #expect(error as? JSHTTPFailure == expected, "\(host)") }
        }
    }

    @Test func aScriptFetchRunsThroughTheBridgesProfiledNet() throws {
        let net = RecordingProfiledNet(profiles: true) { request in
            NetResponseV3(status: 200, headers: ["set-cookie": "a=b", "content-type": "text/plain"],
                          body: Array("via-host".utf8), finalURL: request.request.url, meta: meta)
        }
        let (_, bridge) = transport(net: net)
        let host = bridge.jsRuntimeHost(token: bridge.activeCallToken!)
        let policy = JSRuntimeNetworkPolicy(origin: "https://site.example/", allowance: AllowanceV3(transmissions: 1, rateLimitRetries: 0, challengeRecoveries: 0), pacing: nil, maxRequests: 2)
        let produced = try #require(host.transport(policy))
        let out = try runJS("""
            const r = await fetch('/ep', { headers: { Cookie: 'x=1' } });
            (await r.text()) + '|' + r.headers.get('content-type') + '|' + r.headers.get('set-cookie')
            """, origin: "https://site.example/", transport: produced)
        #expect(out == "via-host|text/plain|null")
        #expect(net.requests.first?.request.headers["Cookie"] == nil)
        #expect(net.requests.first?.request.url == "https://site.example/ep")
    }

    @Test func aBridgeWithoutAProfiledNetOffersNoTransport() {
        let bridge = WasmBridge()
        bridge.activeCallToken = CallToken(context: .test)
        let policy = JSRuntimeNetworkPolicy(origin: nil, allowance: AllowanceV3(transmissions: 1, rateLimitRetries: 0, challengeRecoveries: 0), pacing: nil, maxRequests: 1)
        #expect(bridge.jsRuntimeHost(token: bridge.activeCallToken!).transport(policy) == nil)
    }
}
