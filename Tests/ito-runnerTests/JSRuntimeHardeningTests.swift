import Foundation
import Testing
@testable import ito_runner

/// Failure modes a hostile script could use against the process: aborts, unbounded native work, stuck
/// threads and the filesystem quota.
@Suite(.serialized)
struct JSRuntimeHardeningTests {
    // MARK: heap exhaustion never aborts

    @Test func importingABuiltinWithAFullHeapIsAnErrorNotACrash() throws {
        // The heap is filled until allocation fails (that failure is catchable), then `margin` of the smallest
        // blocks are given back and a builtin is imported: loading its bytecode allocates, and somewhere in the
        // sweep the allocation fails inside the loader. That must come back as an error; it used to abort the
        // process (`CHECK` after `JS_ReadObject`). The outcomes are only observed through a typed array, since
        // nothing else can be allocated at the edge.
        var failedImports = 0
        for margin in 0...48 {
            let source = """
                const keep = [];
                const outcome = new Int32Array(1);
                for (const size of [100, 1]) {
                  try { for (;;) keep.push(new Array(size).fill(1)); } catch {}
                }
                for (let i = 0; i < \(margin); i++) keep.pop();
                try { await import('tjs:assert'); outcome[0] = 1; } catch { outcome[0] = 2; }
                keep.length = 0;
                'outcome ' + outcome[0]
                """
            do {
                let text = try runJS(source, limits: JSRuntimeLimits(heapBytes: 8 << 20))
                if text == "outcome 2" { failedImports += 1 }
                #expect(text == "outcome 1" || text == "outcome 2", "margin \(margin): \(text)")
            } catch let failure as JSRuntimeFailure {
                // Running out of memory outside the import (the result string, say) is the script's own failure.
                #expect([.heapLimit, .exception].contains(failure), "margin \(margin): \(failure)")
            }
        }
        // The sweep crossed the edge: some imports did fail for want of memory, and none aborted.
        #expect(failedImports > 0)
        #expect(try runJS("'alive'") == "alive")
    }

    // MARK: crypto work is bounded

    @Test func pbkdf2IterationsAndRsaModulusAreCapped() throws {
        let out = try runJS("""
            const base = await crypto.subtle.importKey('raw', new Uint8Array(8), 'PBKDF2', false, ['deriveBits']);
            const derive = (iterations) => crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt: new Uint8Array(8), iterations }, base, 256);
            const names = [];
            for (const iterations of [1000, 1000000, 1000001, 4294967295]) {
              try { await derive(iterations); names.push('ok'); } catch (e) { names.push(e.name); }
            }
            try { await crypto.subtle.generateKey({ name: 'RSA-PSS', modulusLength: 8192, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' }, true, ['sign']); names.push('ok'); }
            catch (e) { names.push(e.name); }
            names.join()
            """, limits: JSRuntimeLimits(wallMilliseconds: 30_000, cpuMilliseconds: 15_000))
        #expect(out == "ok,ok,OperationError,OperationError,OperationError")
    }

    @Test func commonKeyAlgorithmsStillWork() throws {
        let out = try runJS("""
            const results = [];
            const ec = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
            const data = new TextEncoder().encode('m');
            const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, ec.privateKey, data);
            results.push(await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, ec.publicKey, sig, data));
            const rsa = await crypto.subtle.generateKey({ name: 'RSA-PSS', modulusLength: 1024, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' }, true, ['sign', 'verify']);
            const rsig = await crypto.subtle.sign({ name: 'RSA-PSS', saltLength: 16 }, rsa.privateKey, data);
            results.push(await crypto.subtle.verify({ name: 'RSA-PSS', saltLength: 16 }, rsa.publicKey, rsig, data));
            const base = await crypto.subtle.importKey('raw', new Uint8Array(8), 'PBKDF2', false, ['deriveBits']);
            results.push((await crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt: new Uint8Array(8), iterations: 10 }, base, 128)).byteLength);
            results.join()
            """, limits: JSRuntimeLimits(wallMilliseconds: 30_000, cpuMilliseconds: 15_000))
        #expect(out == "true,true,16")
    }

    @Test func queuedThreadpoolWorkIsCancelledWhenTheEvaluationEnds() throws {
        let heavy = JSRuntimeLimits(wallMilliseconds: 60_000, cpuMilliseconds: 15_000)
        let single = ContinuousClock.now
        _ = try runJS("""
            const base = await crypto.subtle.importKey('raw', new Uint8Array(8), 'PBKDF2', false, ['deriveBits']);
            await crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-512', salt: new Uint8Array(8), iterations: 900000 }, base, 256); 'x'
            """, limits: heavy)
        let one = ContinuousClock.now - single

        // Sixty of them are queued on the four-thread pool and the script returns at once. The ones that have
        // not started are dropped at teardown, so only the running ones are waited for.
        let start = ContinuousClock.now
        #expect(try runJS("""
            const base = await crypto.subtle.importKey('raw', new Uint8Array(8), 'PBKDF2', false, ['deriveBits']);
            for (let i = 0; i < 60; i++) {
              crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-512', salt: new Uint8Array(8), iterations: 900000 }, base, 256).catch(() => {});
            }
            'queued'
            """, limits: heavy) == "queued")
        let elapsed = ContinuousClock.now - start
        // Without cancelling, 60 jobs on 4 threads take about 15 of `one`.
        #expect(elapsed < one * 6 + .seconds(1), "\(elapsed) vs one job \(one)")
    }

    // MARK: stuck threads

    private static func stuck(_ ledger: JSRuntimeAbandonment, spinMilliseconds: UInt32) -> JSRuntimeFailure? {
        let request = JSRuntimeRequest(
            kind: .script, source: "for (;;) {}",
            limits: JSRuntimeLimits(wallMilliseconds: 5_000, cpuMilliseconds: spinMilliseconds))
        do {
            _ = try JSRuntimeExecutor.run(request, cancellation: ScriptCancellation(), watchdogGraceMilliseconds: -4_800, ledger: ledger)
            return nil
        } catch { return error as? JSRuntimeFailure }
    }

    @Test func abandonedThreadsAreCountedAndTooManyRefuseNewWork() async throws {
        let ledger = JSRuntimeAbandonment(maxAlive: 1, maxTotal: 2)
        let run: @Sendable (JSRuntimeAbandonment) -> JSRuntimeFailure? = { ledger in
            let request = JSRuntimeRequest(kind: .script, source: "'ok'")
            do { _ = try JSRuntimeExecutor.run(request, cancellation: ScriptCancellation(), watchdogGraceMilliseconds: 2_000, ledger: ledger); return nil }
            catch { return error as? JSRuntimeFailure }
        }
        try await offCooperativePool { () throws -> Void in
            // One thread is abandoned and still spinning: a second run is refused rather than piling up.
            #expect(Self.stuck(ledger, spinMilliseconds: 1_500) == .timedOut)
            #expect(ledger.alive == 1 && ledger.total == 1)
            #expect(run(ledger) == .capacityExceeded)
        }
        for _ in 0..<100 where ledger.alive > 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(ledger.alive == 0)
        try await offCooperativePool { () throws -> Void in
            #expect(run(ledger) == nil)
            // The second abandonment reaches the lifetime cap: unavailable until relaunch, even with nothing stuck.
            #expect(Self.stuck(ledger, spinMilliseconds: 300) == .timedOut)
            #expect(ledger.isDisabled)
        }
        for _ in 0..<100 where ledger.alive > 0 { try await Task.sleep(for: .milliseconds(100)) }
        try await offCooperativePool { () throws -> Void in
            #expect(run(ledger) == .unavailable)
        }
    }

    // MARK: no process-wide side effects

    @Test func runningScriptsDoesNotChangeSigpipeHandling() throws {
        func disposition() -> UInt {
            var action = sigaction()
            sigaction(SIGPIPE, nil, &action)
            return UInt(bitPattern: unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self))
        }
        let before = disposition()
        _ = try runJS("'x'")
        #expect(disposition() == before)
    }

    // MARK: filesystem quota

    @Test func theDirectoryQuotaStopsGrowthAndCountsWhatWasThereBefore() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(count: 40 * 1024).write(to: root.appendingPathComponent("existing.bin"))
        func run(_ source: String) throws -> String {
            var request = JSRuntimeRequest(kind: .script, source: source, filesystemRoot: root, filesystemQuotaBytes: 64 * 1024)
            request.limits = JSRuntimeLimits()
            return try JSRuntimeExecutor.run(request, cancellation: ScriptCancellation()).text
        }
        // 40 KiB already there, 24 KiB of room.
        #expect(try run("""
            const codes = [];
            const attempt = async (name, size) => { try { await tjs.writeFile(name, new Uint8Array(size)); codes.push('ok'); } catch (e) { codes.push(e.code); } };
            await attempt('a.bin', 20 * 1024);
            await attempt('b.bin', 20 * 1024);
            codes.join()
            """) == "ok,ENOSPC")
        // Rewriting a file does not exhaust the quota: truncating on open gives the old bytes back.
        #expect(try run("""
            for (let i = 0; i < 10; i++) await tjs.writeFile('c.bin', new Uint8Array(4 * 1024));
            'rewritten'
            """) == "rewritten")
        // Deleting frees room; copying and growing by truncate are charged.
        #expect(try run("""
            const codes = [];
            await tjs.remove('a.bin');
            await tjs.writeFile('d.bin', new Uint8Array(8 * 1024));
            try { await tjs.copyFile('existing.bin', 'copy.bin'); codes.push('ok'); } catch (e) { codes.push(e.code); }
            const f = await tjs.open('grow.bin', 'w');
            try { await f.truncate(1024 * 1024); codes.push('ok'); } catch (e) { codes.push(e.code); }
            await f.close();
            codes.join()
            """) == "ENOSPC,ENOSPC")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("copy.bin").path))
    }
}
