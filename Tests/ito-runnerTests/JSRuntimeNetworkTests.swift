import Foundation
import Testing
@testable import ito_runner

/// The runtime's fetch, XMLHttpRequest and https imports run entirely through an injected transport, so
/// none of these tests touches the network.
@Suite(.serialized)
struct JSRuntimeNetworkTests {
    @Test func fetchResolvesRelativeURLsAndCarriesMethodHeadersAndBody() async throws {
        try await offCooperativePool { () throws -> Void in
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
        try await offCooperativePool { () throws -> Void in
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
        try await offCooperativePool { () throws -> Void in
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
        try await offCooperativePool { () throws -> Void in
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
        try await offCooperativePool { () throws -> Void in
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
        try await offCooperativePool { () throws -> Void in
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
        try await offCooperativePool { () throws -> Void in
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
        try await offCooperativePool { () throws -> Void in
            let transport = FakeJSTransport(FakeJSTransport.hang)
            let limits = JSRuntimeLimits(wallMilliseconds: 300)
            #expect(jsFailure { try runJS("await fetch('https://a.example/slow'); 'x'", limits: limits, transport: transport) } == .timedOut)
            #expect(transport.cancelledSignal.wait(timeout: .now() + 5) == .success)
        }
    }

    @Test func settlingCancelsRequestsTheScriptNeverAwaited() async throws {
        try await offCooperativePool { () throws -> Void in
            let transport = FakeJSTransport(FakeJSTransport.hang)
            let out = try runJS("fetch('https://a.example/forgotten').catch(() => {}); await new Promise(r => setTimeout(r, 30)); 'finished'", transport: transport)
            #expect(out == "finished")
            #expect(transport.cancelledSignal.wait(timeout: .now() + 5) == .success)
        }
    }

    @Test func abortControllerAbortsTheRequest() async throws {
        try await offCooperativePool { () throws -> Void in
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
        try await offCooperativePool { () throws -> Void in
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

    // MARK: relative imports from a remote module

    @Test func relativeImportsFromAnHttpsModuleResolveAsURLs() async throws {
        try await offCooperativePool { () throws -> Void in
            let sources: [String: String] = [
                "https://site.example/lib/a/b.js":
                    "import u from '../x.js'; import v from './y.js?y=/z'; import w from '/root.js'; export default u + v + w;",
                "https://site.example/lib/x.js": "export default 'x';",
                "https://site.example/lib/a/y.js?y=/z": "export default 'y';",
                "https://site.example/root.js": "export default 'r';"
            ]
            let transport = FakeJSTransport { request in
                guard let body = sources[request.url] else { throw JSHTTPFailure.network }
                return JSHTTPResponse(status: 200, finalURL: request.url, headers: [], body: Data(body.utf8))
            }
            let out = try runJS("(await import('https://site.example/lib/a/b.js')).default", transport: transport)
            #expect(out == "xyr")
            #expect(Set(transport.requests.map(\.url)) == Set(sources.keys))
        }
    }
}


// MARK: - The production transport (profiled fetch)

/// A profiled net module that answers from a closure, counting how many calls are inside `fetch` right now.
final class ProbeProfiledNet: ProfiledNetModule, ProfiledNetCapabilities, @unchecked Sendable {
    let supportsPacing = false
    let supportsRequestProfiles: Bool
    private let lock = NSLock()
    private var seen: [NetRequestV3] = []
    private var running = 0
    private var cancelledCount = 0
    let started = DispatchSemaphore(value: 0)
    private let respond: @Sendable (NetRequestV3) async throws -> NetResponseV3

    init(profiles: Bool = true, respond: @escaping @Sendable (NetRequestV3) async throws -> NetResponseV3) {
        supportsRequestProfiles = profiles
        self.respond = respond
    }

    var requests: [NetRequestV3] { lock.withLock { seen } }
    var inFlight: Int { lock.withLock { running } }
    var cancelled: Int { lock.withLock { cancelledCount } }

    func fetch(request: NetRequestV3, context: NetworkOperationContext) async throws -> NetResponseV3 {
        lock.withLock { seen.append(request); running += 1 }
        started.signal()
        defer { lock.withLock { running -= 1 } }
        do { return try await respond(request) }
        catch {
            if Task.isCancelled { lock.withLock { cancelledCount += 1 } }
            throw error
        }
    }

    /// Never answers; only cancellation ends it.
    static let hang: @Sendable (NetRequestV3) async throws -> NetResponseV3 = { _ in
        try await Task.sleep(for: .seconds(120))
        return .failed(.network)
    }
}

private let meta = MetaV3.none

private func makeTransport(
    net: ProbeProfiledNet, token: CallToken = CallToken(context: .test), timeout: TimeInterval = 30,
    origin: String? = "https://site.example/"
) -> ProfiledJSNetworkTransport {
    ProfiledJSNetworkTransport(
        module: net, token: token, timeout: timeout, supportsPacing: false,
        supportsRequestProfiles: net.supportsRequestProfiles,
        policy: JSRuntimeNetworkPolicy(
            origin: origin, allowance: AllowanceV3(transmissions: 2, rateLimitRetries: 1, challengeRecoveries: 0),
            pacing: nil, maxRequests: 4))
}

private func httpRequest(
    _ url: String = "https://site.example/a", kind: JSHTTPRequest.Kind = .xhr, redirect: JSHTTPRequest.Redirect = .follow,
    headers: [(name: String, value: String)] = []
) -> JSHTTPRequest {
    JSHTTPRequest(id: 1, kind: kind, method: "get", url: url, headers: headers, body: nil, redirect: redirect, timeoutMilliseconds: 0)
}

@Suite(.serialized)
struct JSRuntimeProfiledTransportTests {
    @Test func requestsCarryTheHostPolicyAndNotTheScriptsIdentityHeaders() async throws {
        let net = ProbeProfiledNet { _ in
            NetResponseV3(status: 200, headers: ["Set-Cookie": "sid=1", "X-Seen": "1", "set-cookie2": "x"],
                          body: [104, 105], finalURL: "https://site.example/final", meta: meta)
        }
        let transport = makeTransport(net: net)
        let response = try await transport.perform(httpRequest(
            kind: .script, headers: [("X-Ok", "1"), ("x-ok", "2"), ("Cookie", "stolen=1"), ("User-Agent", "evil"),
                                     ("Sec-Fetch-Mode", "x"), ("Proxy-Authorization", "x"), ("Origin", "https://evil"),
                                     ("Referer", "x"), ("Transfer-Encoding", "chunked"), ("TE", "trailers"), ("Upgrade", "h2c"),
                                     ("Keep-Alive", "1"), ("Expect", "100-continue"), ("Via", "x"), ("Trailer", "x"),
                                     ("Access-Control-Request-Method", "PUT"), ("Connection", "close"), ("Host", "evil")]))
        #expect(response.status == 200)
        #expect(response.finalURL == "https://site.example/final")
        #expect(response.body == Data("hi".utf8))
        #expect(Set(response.headers.map { $0.name.lowercased() }) == ["x-seen"])

        let sent = try #require(net.requests.first)
        #expect(sent.request.method == "GET")
        // Names that differ only in case are one header.
        #expect(sent.request.headers == ["X-Ok": "1, 2"])
        #expect(sent.policy.fetchKind == .script)
        #expect(sent.policy.initiator == "https://site.example/")
        #expect(sent.policy.redirect == .followWithinSite)
        #expect(sent.policy.maxRedirects == 5)
        #expect(sent.policy.allowance == AllowanceV3(transmissions: 2, rateLimitRetries: 1, challengeRecoveries: 0))

        _ = try await transport.perform(httpRequest(redirect: .manual))
        #expect(net.requests[1].policy.redirect == .refuse)
        #expect(net.requests[1].policy.maxRedirects == 0)
        #expect(net.requests[1].policy.fetchKind == .xhr)
    }

    @Test func aHostWithoutRequestProfilesGetsNoProfileFields() async throws {
        let net = ProbeProfiledNet(profiles: false) { _ in
            NetResponseV3(status: 204, headers: [:], body: [], finalURL: "https://site.example/a", meta: meta)
        }
        _ = try await makeTransport(net: net).perform(httpRequest())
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
            let net = ProbeProfiledNet { _ in .failed(host) }
            do { _ = try await makeTransport(net: net).perform(httpRequest()); Issue.record("expected \(expected)") }
            catch { #expect(error as? JSHTTPFailure == expected, "\(host)") }
        }
    }

    @Test func aPolicyRefusalIsRecordedOnTheTokenWhileTheEvaluationIsLive() async {
        let token = CallToken(context: .test)
        let net = ProbeProfiledNet { _ in throw HostNetworkPolicyOutcome.foregroundPermissionRequired }
        let transport = makeTransport(net: net, token: token)
        do { _ = try await transport.perform(httpRequest()); Issue.record("expected a refusal") }
        catch { #expect(error as? JSHTTPFailure == .refused) }
        #expect(token.policyOutcome == .foregroundPermissionRequired)
    }

    @Test func nothingReachesTheTokenOnceTheEvaluationEnded() async {
        let token = CallToken(context: .test)
        let net = ProbeProfiledNet { _ in throw HostNetworkPolicyOutcome.foregroundPermissionRequired }
        let transport = makeTransport(net: net, token: token)
        transport.evaluationDidEnd()
        do { _ = try await transport.perform(httpRequest()); Issue.record("expected a refusal") }
        catch { #expect(error as? JSHTTPFailure == .cancelled) }
        #expect(net.requests.isEmpty)
        #expect(token.terminalOutcome == nil)

        // A request that was already in flight when the evaluation ended cannot decide the export either.
        let release = DispatchSemaphore(value: 0)
        let slow = ProbeProfiledNet { _ in
            await waitSignal(release)
            throw HostNetworkPolicyOutcome.foregroundPermissionRequired
        }
        let other = CallToken(context: .test)
        let late = makeTransport(net: slow, token: other)
        async let result: Void = {
            _ = try? await late.perform(httpRequest())
        }()
        await waitSignal(slow.started)
        late.evaluationDidEnd()
        release.signal()
        await result
        #expect(other.terminalOutcome == nil)
    }

    @Test func theNetWatchdogCancelsTheFetchAndRecordsTheTimeout() async {
        let token = CallToken(context: .test)
        let net = ProbeProfiledNet(respond: ProbeProfiledNet.hang)
        let transport = makeTransport(net: net, token: token, timeout: 0.1)
        do { _ = try await transport.perform(httpRequest()); Issue.record("expected a timeout") }
        catch { #expect(error as? JSHTTPFailure == .timedOut) }
        #expect(net.cancelled == 1)
        #expect(net.inFlight == 0)
        if case .hostCallTimedOut(.net)? = token.terminalOutcome {} else { Issue.record("timeout not recorded") }
    }

    @Test func aScriptFetchRunsThroughTheBridgesProfiledNet() async throws {
        let net = ProbeProfiledNet { request in
            NetResponseV3(status: 200, headers: ["set-cookie": "a=b", "content-type": "text/plain"],
                          body: Array("via-host".utf8), finalURL: request.request.url, meta: meta)
        }
        let bridge = WasmBridge()
        let token = CallToken(context: .test)
        bridge.activeCallToken = token
        bridge.profiledNetModule = net
        let host = bridge.jsRuntimeHost(token: token)
        let policy = JSRuntimeNetworkPolicy(origin: "https://site.example/", allowance: AllowanceV3(transmissions: 1, rateLimitRetries: 0, challengeRecoveries: 0), pacing: nil, maxRequests: 2)
        let produced = try #require(host.transport(policy))
        try await offCooperativePool { () throws -> Void in
            let out = try runJS("""
                const r = await fetch('/ep', { headers: { Cookie: 'x=1' } });
                (await r.text()) + '|' + r.headers.get('content-type') + '|' + r.headers.get('set-cookie')
                """, origin: "https://site.example/", transport: produced)
            #expect(out == "via-host|text/plain|null")
        }
        #expect(net.requests.first?.request.headers["Cookie"] == nil)
        #expect(net.requests.first?.request.url == "https://site.example/ep")
    }

    @Test func aBridgeWithoutAProfiledNetOffersNoTransport() {
        let bridge = WasmBridge()
        let token = CallToken(context: .test)
        let policy = JSRuntimeNetworkPolicy(origin: nil, allowance: AllowanceV3(transmissions: 1, rateLimitRetries: 0, challengeRecoveries: 0), pacing: nil, maxRequests: 1)
        #expect(bridge.jsRuntimeHost(token: token).transport(policy) == nil)
    }

    // MARK: the evaluation never outlives its call

    @Test func cancellingTheCallCancelsEveryConcurrentRequestAndLeavesNoneRunning() async throws {
        let token = CallToken(context: .test)
        let net = ProbeProfiledNet(respond: ProbeProfiledNet.hang)
        let produced = makeTransport(net: net, token: token)
        let cancellation = ScriptCancellation()
        _ = token.addCancellationObserver { cancellation.cancel() }
        DispatchQueue.global().async {
            net.started.wait()
            net.started.wait()
            token.cancel()
        }
        try await offCooperativePool { () throws -> Void in
            #expect(jsFailure {
                try runJS("await Promise.all([fetch('https://site.example/1'), fetch('https://site.example/2')]); 'x'",
                          transport: produced, cancellation: cancellation)
            } == .cancelled)
            // Joined before `run` returned: nothing is inside the module any more.
            #expect(net.inFlight == 0)
        }
        #expect(net.cancelled == 2)
        #expect(net.requests.count == 2)
    }

    @Test func settlingEarlyLeavesNoRequestRunning() async throws {
        let net = ProbeProfiledNet(respond: ProbeProfiledNet.hang)
        let produced = makeTransport(net: net)
        try await offCooperativePool { () throws -> Void in
            #expect(try runJS("fetch('https://site.example/1').catch(() => {}); fetch('https://site.example/2').catch(() => {}); await new Promise(r => setTimeout(r, 30)); 'done'", transport: produced) == "done")
            #expect(net.inFlight == 0)
        }
        #expect(net.cancelled == 2)
    }

    @Test func aWatchdogAbandonmentStillStopsTheRequestsBeforeReturning() async throws {
        let net = ProbeProfiledNet(respond: ProbeProfiledNet.hang)
        let token = CallToken(context: .test)
        let produced = makeTransport(net: net, token: token)
        let ledger = JSRuntimeAbandonment(maxAlive: 2, maxTotal: 3)
        try await offCooperativePool { () throws -> Void in
            var request = JSRuntimeRequest(
                kind: .script, source: "fetch('https://site.example/1').catch(() => {}); for (;;) {}",
                limits: JSRuntimeLimits(wallMilliseconds: 2_000, cpuMilliseconds: 500),
                network: JSRuntimeNetwork(maxRequests: 2, transport: produced))
            request.limits.cpuMilliseconds = 500
            // The wait is cut to 200 ms while the script is allowed to spin for 500 ms of CPU time.
            do {
                _ = try JSRuntimeExecutor.run(request, cancellation: ScriptCancellation(), watchdogGraceMilliseconds: -1_800, ledger: ledger)
                Issue.record("expected the watchdog")
            } catch {
                #expect(error as? JSRuntimeFailure == .timedOut)
            }
            #expect(net.inFlight == 0)
            #expect(ledger.total() == 1)
        }
        // The stuck thread ends on its own (CPU limit) and gives its slot back.
        for _ in 0..<100 where ledger.alive() > 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(ledger.alive() == 0)
        // The abandoned evaluation could not touch the token after the caller returned.
        #expect(token.terminalOutcome == nil)
    }
}
