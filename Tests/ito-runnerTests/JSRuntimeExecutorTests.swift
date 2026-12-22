import Foundation
import Testing
@testable import ito_runner

@Suite(.serialized)
struct JSRuntimeExecutorTests {
    // MARK: language and web platform

    @Test func runtimeIsAvailable() {
        #expect(JSRuntimeExecutor.isAvailable)
        #expect(!JSRuntimeExecutor.runtimeVersion.isEmpty)
    }

    @Test func hmacAndAesGcmThroughWebCrypto() throws {
        let hmac = try runJS("""
            const key = await crypto.subtle.importKey('raw', new Uint8Array(32), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
            const mac = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode('x'));
            [...new Uint8Array(mac)].map(b => b.toString(16).padStart(2, '0')).join('')
            """)
        // openssl dgst -sha256 -mac HMAC -macopt hexkey:00…00 of "x"
        #expect(hmac == "4cbc96099a6467ce002461f10549b4898265ebe6188b45efacc44293516e62c4")

        let roundTrip = try runJS("""
            const key = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, true, ['encrypt', 'decrypt']);
            const iv = new Uint8Array(12);
            const sealed = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, new TextEncoder().encode('secret'));
            const opened = await crypto.subtle.decrypt({ name: 'AES-GCM', iv }, key, sealed);
            let tampered = 'accepted';
            try {
              const bad = new Uint8Array(sealed); bad[0] ^= 1;
              await crypto.subtle.decrypt({ name: 'AES-GCM', iv }, key, bad);
            } catch { tampered = 'rejected'; }
            new TextDecoder().decode(opened) + ':' + sealed.byteLength + ':' + tampered
            """)
        #expect(roundTrip == "secret:22:rejected")
    }

    @Test func asyncAwaitAndTopLevelAwaitModule() throws {
        #expect(try runJS("""
            const wait = (ms) => new Promise(r => setTimeout(r, ms));
            async function f() { await wait(5); return 20; }
            String((await f()) + 22)
            """) == "42")
        #expect(try runJS("""
            const v = await Promise.resolve(41);
            export default String(v + 1);
            """, kind: .module) == "42")
        // A default export that is a promise is awaited.
        #expect(try runJS("export default (async () => 'late')();", kind: .module) == "late")
    }

    @Test func dataAndInMemoryModuleImports() throws {
        #expect(try runJS("""
            const m = await import('data:text/javascript,export default 2');
            const b = await import('data:text/javascript;base64,ZXhwb3J0IGRlZmF1bHQgNDA7');
            String(m.default + b.default)
            """) == "42")
        #expect(try runJS("""
            import { x } from 'ito:app/helpers.js';
            import twice from './twice.js';
            export default String(twice(x));
            """, kind: .module, modules: [
                "ito:app/helpers.js": "export const x = 21;",
                "ito:main/twice.js": "export default (n) => n * 2;"
            ]) == "42")
        #expect(jsFailure { try runJS("import './missing.js'; export default 'a'", kind: .module) } == .moduleLoadFailed)
        #expect(jsFailure { try runJS("export default 1;", kind: .module) } == .nonString)
    }

    @Test func browserSurfaceAndBuiltinGlobals() throws {
        let surface = try runJS("""
            JSON.stringify([typeof fetch, typeof XMLHttpRequest, typeof URL, typeof TextEncoder, typeof AbortController,
              typeof structuredClone, typeof queueMicrotask, typeof window, typeof SubtleCrypto, typeof Blob,
              location.href, new URL('../a?b=1', 'https://x.test/p/q').href])
            """, origin: "https://example.test/dir/")
        #expect(surface == #"["function","function","function","function","function","function","function","object","function","function","https://example.test/dir/","https://x.test/a?b=1"]"#)
    }

    @Test func consoleOutputDoesNotLeakAndEmptyScriptIsNonString() {
        #expect(jsFailure { try runJS("console.log('hi'); console.error('x'); undefined") } == .nonString)
    }

    @Test func syntaxErrorsAndExceptionsAreCodesOnly() {
        #expect(jsFailure { try runJS("var = ;") } == .syntax)
        #expect(jsFailure { try runJS("throw new Error('secret-token')") } == .exception)
        #expect(jsFailure { try runJS("await Promise.reject(new Error('secret-token'))") } == .exception)
        #expect(jsFailure { try runJS("export default (() => { throw 1 })()", kind: .module) } == .exception)
    }

    @Test func unhandledRejectionsDoNotEndTheEvaluation() throws {
        #expect(try runJS("Promise.reject(new Error('stray')); await new Promise(r => setTimeout(r, 20)); 'alive'") == "alive")
    }

    @Test func evaluationsShareNothing() throws {
        #expect(try runJS("globalThis.leak = 1; 'first'") == "first")
        #expect(try runJS("typeof leak") == "undefined")
    }

    @Test func deepRecursionIsStackLimit() {
        #expect(jsFailure { try runJS("function f() { return f() + 1 } f()") } == .stackLimit)
    }

    // MARK: limits

    @Test func cpuLimitStopsABusyLoopThatCannotBeCaught() {
        var limits = JSRuntimeLimits(wallMilliseconds: 10_000, cpuMilliseconds: 200)
        limits.heapBytes = 32 << 20
        let start = ContinuousClock.now
        #expect(jsFailure { try runJS("for(;;){}", limits: limits) } == .cpuLimit)
        #expect(jsFailure { try runJS("try { for(;;){} } catch {} 'escaped'", limits: limits) } == .cpuLimit)
        #expect(jsFailure { try runJS("await 0; for(;;){}", limits: limits) } == .cpuLimit)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func wallLimitStopsAPendingTimerWhereCpuLimitCannot() {
        let limits = JSRuntimeLimits(wallMilliseconds: 300, cpuMilliseconds: 5_000)
        let start = ContinuousClock.now
        #expect(jsFailure { try runJS("await new Promise(r => setTimeout(r, 60000)); 'late'", limits: limits) } == .timedOut)
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func aNeverSettlingPromiseWithNoPendingWorkIsUnsettled() {
        #expect(jsFailure { try runJS("await new Promise(() => {}); 'x'") } == .unsettled)
    }

    @Test func heapLimit() {
        let limits = JSRuntimeLimits(heapBytes: 8 << 20)
        #expect(jsFailure { try runJS("const a = []; for (;;) a.push(new Array(100000).fill(1));", limits: limits) } == .heapLimit)
        #expect(jsFailure { try runJS("new ArrayBuffer(64 * 1024 * 1024).byteLength + ''", limits: limits) } == .heapLimit)
        // A script well inside the limit is unaffected.
        #expect((try? runJS("'ok'", limits: limits)) == "ok")
    }

    /// The error object itself may not fit in the heap that is left, whatever the size of the
    /// allocation that hit the limit; every case still reports the limit.
    @Test(arguments: ["{}", "[]", "'x' + a.length", "new Uint8Array(40)", "new Uint8Array(1000)", "() => a"])
    func heapLimitIsReportedHoweverLittleIsLeft(_ element: String) {
        let limits = JSRuntimeLimits(heapBytes: 8 << 20)
        for padding in stride(from: 0, to: 512, by: 32) {
            let source = "const pad = new Uint8Array(\(padding)); const a = []; for (;;) a.push(\(element));"
            #expect(jsFailure { try runJS(source, limits: limits) } == .heapLimit, "padding \(padding)")
        }
    }

    @Test func thrownNullIsAnExceptionNotAHeapLimit() {
        #expect(jsFailure { try runJS("throw null") } == .exception)
        #expect(jsFailure { try runJS("throw new Error('out of memory')") } == .exception)
    }

    /// Reading a thrown error runs the script's getters, which must not escape the heap limit.
    @Test func errorGettersStayWithinTheHeapLimit() {
        let limits = JSRuntimeLimits(heapBytes: 8 << 20)
        for body in ["throw new E()", "await Promise.reject(new E())"] {
            let source = """
            class E extends Error { get name() { new ArrayBuffer(64 * 1024 * 1024); return 'SyntaxError'; } }
            \(body)
            """
            #expect(jsFailure { try runJS(source, limits: limits) } == .exception)
        }
    }

    @Test func outputCap() throws {
        var limits = JSRuntimeLimits()
        limits.maxOutputBytes = 100
        #expect(try runJS("'x'.repeat(100)", limits: limits).utf8.count == 100)
        #expect(jsFailure { try runJS("'x'.repeat(101)", limits: limits) } == .outputLimit)
        // The cap counts UTF-8 bytes, not code units.
        #expect(jsFailure { try runJS("'é'.repeat(60)", limits: limits) } == .outputLimit)
    }

    @Test func boundsAreRejectedNotClamped() {
        for limits in [
            JSRuntimeLimits(wallMilliseconds: 0), JSRuntimeLimits(wallMilliseconds: 60_001),
            JSRuntimeLimits(cpuMilliseconds: 0), JSRuntimeLimits(cpuMilliseconds: 15_001),
            JSRuntimeLimits(heapBytes: 1 << 20), JSRuntimeLimits(heapBytes: 65 << 20),
            JSRuntimeLimits(maxOutputBytes: 0), JSRuntimeLimits(maxOutputBytes: 65_537)
        ] {
            #expect(jsFailure { try runJS("'x'", limits: limits) } == .invalidRequest)
        }
        #expect(jsFailure { try runJS("'x'", origin: "ftp://nope") } == .invalidRequest)
        #expect(jsFailure { try runJS("'x'", transport: FakeJSTransport(FakeJSTransport.ok("")), maxRequests: 65) } == .invalidRequest)
    }

    // MARK: cancellation

    @Test func cancellationBeforeStartAndWhileWaiting() throws {
        let already = ScriptCancellation()
        already.cancel()
        #expect(jsFailure { try runJS("'x'", cancellation: already) } == .cancelled)

        let token = ScriptCancellation()
        let timer = DispatchQueue(label: "cancel")
        timer.asyncAfter(deadline: .now() + .milliseconds(150)) { token.cancel() }
        let start = ContinuousClock.now
        #expect(jsFailure { try runJS("await new Promise(r => setTimeout(r, 60000)); 'x'", cancellation: token) } == .cancelled)
        #expect(ContinuousClock.now - start < .seconds(3))

        let busy = ScriptCancellation()
        timer.asyncAfter(deadline: .now() + .milliseconds(150)) { busy.cancel() }
        #expect(jsFailure { try runJS("for(;;){}", cancellation: busy) } == .cancelled)
    }

    // MARK: filesystem

    @Test func filesystemIsConfinedToThePrivateDirectory() throws {
        let root = try makeTemporaryDirectory()
        let outside = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        try "outside-secret".write(to: outside.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("escape-file"), withDestinationURL: outside.appendingPathComponent("secret.txt"))

        let inside = try runJS("""
            await tjs.makeDir('dir/sub', { recursive: true });
            await tjs.writeFile('dir/sub/a.txt', 'hello');
            const text = new TextDecoder().decode(await tjs.readFile('dir/sub/a.txt'));
            const names = [];
            for await (const e of await tjs.readDir('dir')) names.push(e.name);
            await tjs.rename('dir/sub/a.txt', 'dir/b.txt');
            const st = await tjs.stat('dir/b.txt');
            await tjs.remove('dir/b.txt');
            text + ':' + names.join() + ':' + st.isFile + ':' + String(await tjs.realPath('dir'))
            """, root: root)
        #expect(inside == "hello:sub:true:dir")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("dir/sub").path))

        let attempts = try runJS("""
            const codes = [];
            const tries = [
              () => tjs.readFile('/etc/passwd'), () => tjs.readFile('../outside.txt'), () => tjs.readFile('dir/../../x'),
              () => tjs.readFile('..'), () => tjs.readFile('escape/secret.txt'), () => tjs.readFile('escape-file'),
              () => tjs.open('escape-file', 'w'), () => tjs.writeFile('/tmp/ito-js-escape', 'x'),
              () => tjs.makeDir('../made'), () => tjs.rename('dir', '/tmp/ito-js-moved'), () => tjs.copyFile('escape-file', 'copy'),
              () => tjs.readDir('escape'), () => tjs.stat('/'), () => tjs.makeTempDir('/tmp/ito-XXXXXX'), () => tjs.readFile('a\\u0000b')
            ];
            for (const t of tries) { try { await t(); codes.push('OK'); } catch (e) { codes.push(e.code ?? e.name); } }
            codes.join()
            """, root: root)
        let codes = attempts.split(separator: ",").map(String.init)
        #expect(codes.count == 15)
        #expect(!codes.contains("OK"))
        #expect(codes.filter { $0 == "EACCES" }.count >= 14)
        #expect(!FileManager.default.fileExists(atPath: outside.deletingLastPathComponent().appendingPathComponent("made").path))
        #expect(!FileManager.default.fileExists(atPath: "/tmp/ito-js-escape"))
        #expect(!FileManager.default.fileExists(atPath: "/tmp/ito-js-moved"))
        #expect(try String(contentsOf: outside.appendingPathComponent("secret.txt"), encoding: .utf8) == "outside-secret")
    }

    @Test func fileImportsAndFetchStayInsideTheDirectory() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try "export default 'from-file';".write(to: root.appendingPathComponent("m.mjs"), atomically: true, encoding: .utf8)
        try "file-body".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        #expect(try runJS("(await import('file:///m.mjs')).default", root: root) == "from-file")
        #expect(try runJS("await (await fetch('file:///f.txt')).text()", root: root) == "file-body")
        #expect(jsFailure { try runJS("(await import('file:///../etc/hosts')).default", root: root) } == .moduleLoadFailed)
        #expect(jsFailure { try runJS("(await import('file:///etc/hosts')).default", root: root) } == .moduleLoadFailed)
        #expect(jsFailure { try runJS("(await import('/etc/hosts')).default", root: root) } == .moduleLoadFailed)
        #expect(jsFailure { try runJS("await (await fetch('file:///../../etc/hosts')).text()", root: root) } == .exception)
        // No directory handed over: no filesystem at all.
        #expect(jsFailure { try runJS("(await import('file:///m.mjs')).default") } == .moduleLoadFailed)
        #expect(try runJS("try { await tjs.readFile('m.mjs'); 'open' } catch (e) { e.code }") == "EACCES")
    }

    // MARK: compiled-out modules

    @Test func processSocketWorkerWasmAndSqliteModulesAreAbsent() throws {
        let probe = try runJS("""
            const names = ['spawn', 'exec', 'exit', 'kill', 'chdir', 'cwd', 'env', 'pid', 'serve', 'listen', 'connect',
              'lookup', 'addSignalListener', 'stdin', 'stdout', 'stderr', 'engine', 'system', 'homeDir', 'hostName',
              'tmpDir', 'exePath', 'symlink', 'link', 'readLink', 'watch', 'statFs', 'chown', 'setImportMap'];
            const tjsPresent = names.filter(n => n in tjs);
            const globals = ['WebSocket', 'EventSource', 'Worker', 'WebAssembly', 'WebSocketStream', 'localStorage']
              .filter(n => typeof globalThis[n] !== 'undefined' && n !== 'localStorage');
            const imports = [];
            for (const m of ['tjs:ffi', 'tjs:sqlite', 'tjs:posix-socket', 'tjs:wasi', 'tjs:readline', 'tjs:internal/core']) {
              try { await import(m); imports.push(m); } catch {}
            }
            JSON.stringify({ tjsPresent, globals, imports })
            """)
        #expect(probe == #"{"tjsPresent":[],"globals":[],"imports":[]}"#)
        // Stock browser APIs that remain.
        #expect(try runJS("typeof tjs.readFile + typeof tjs.open + typeof tjs.version") == "functionfunctionstring")
    }

    // MARK: no network without a transport

    @Test func fetchWithoutNetworkIsRefused() {
        #expect(jsFailure { try runJS("await fetch('https://example.test/')") } == .networkRefused)
        #expect(jsFailure { try runJS("await import('https://example.test/m.js')") } == .networkRefused)
        // The script may handle the refusal itself.
        #expect((try? runJS("try { await fetch('https://example.test/') } catch { 'handled' }")) == "handled")
    }
}
