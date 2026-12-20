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

    private static func stuck(_ ledger: JSRuntimeAbandonment, owner: String, spinMilliseconds: UInt32) -> JSRuntimeFailure? {
        var request = JSRuntimeRequest(
            kind: .script, source: "for (;;) {}",
            limits: JSRuntimeLimits(wallMilliseconds: 5_000, cpuMilliseconds: spinMilliseconds))
        request.owner = owner
        do {
            _ = try JSRuntimeExecutor.run(request, cancellation: ScriptCancellation(), watchdogGraceMilliseconds: -4_800, ledger: ledger)
            return nil
        } catch { return error as? JSRuntimeFailure }
    }

    private static func quick(_ ledger: JSRuntimeAbandonment, owner: String) -> JSRuntimeFailure? {
        var request = JSRuntimeRequest(kind: .script, source: "'ok'")
        request.owner = owner
        do { _ = try JSRuntimeExecutor.run(request, cancellation: ScriptCancellation(), watchdogGraceMilliseconds: 2_000, ledger: ledger); return nil }
        catch { return error as? JSRuntimeFailure }
    }

    @Test func abandonedThreadsAreCountedPerPluginAndTooManyRefuseThatPluginsWork() async throws {
        let ledger = JSRuntimeAbandonment(maxAlive: 1, maxTotal: 2)
        try await offCooperativePool { () throws -> Void in
            // One thread of plugin "a" is abandoned and still spinning: a second run of "a" is refused rather
            // than piling up, and plugin "b" is not affected.
            #expect(Self.stuck(ledger, owner: "a", spinMilliseconds: 1_500) == .timedOut)
            #expect(ledger.alive(owner: "a") == 1 && ledger.total(owner: "a") == 1)
            #expect(Self.quick(ledger, owner: "a") == .capacityExceeded)
            #expect(Self.quick(ledger, owner: "b") == nil)
        }
        for _ in 0..<100 where ledger.alive(owner: "a") > 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(ledger.alive(owner: "a") == 0)
        try await offCooperativePool { () throws -> Void in
            #expect(Self.quick(ledger, owner: "a") == nil)
            // The second abandonment reaches the lifetime cap: "a" is unavailable until relaunch, even with
            // nothing of it stuck. Everyone else keeps the runtime.
            #expect(Self.stuck(ledger, owner: "a", spinMilliseconds: 300) == .timedOut)
            #expect(ledger.isDisabled(owner: "a") && !ledger.isDisabled(owner: "b"))
        }
        for _ in 0..<100 where ledger.alive(owner: "a") > 0 { try await Task.sleep(for: .milliseconds(100)) }
        try await offCooperativePool { () throws -> Void in
            #expect(Self.quick(ledger, owner: "a") == .unavailable)
            #expect(Self.quick(ledger, owner: "b") == nil)
        }
    }

    @Test func aGlobalCapOnStuckThreadsProtectsMemoryWhoeverOwnsThem() async throws {
        let ledger = JSRuntimeAbandonment(maxAlive: 2, maxTotal: 3, maxAliveAnywhere: 1)
        try await offCooperativePool { () throws -> Void in
            #expect(Self.stuck(ledger, owner: "a", spinMilliseconds: 1_500) == .timedOut)
            #expect(ledger.aliveAnywhere == 1)
            // "b" has nothing stuck, but the process is at its limit.
            #expect(Self.quick(ledger, owner: "b") == .capacityExceeded)
        }
        for _ in 0..<100 where ledger.aliveAnywhere > 0 { try await Task.sleep(for: .milliseconds(100)) }
        try await offCooperativePool { () throws -> Void in
            #expect(Self.quick(ledger, owner: "b") == nil)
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

    private func runQuota(_ source: String, root: URL, quota: UInt64 = 64 * 1024) throws -> String {
        var request = JSRuntimeRequest(kind: .script, source: source, filesystemRoot: root, filesystemQuotaBytes: quota)
        request.limits = JSRuntimeLimits()
        return try JSRuntimeExecutor.run(request, cancellation: ScriptCancellation()).text
    }

    @Test func aFailedExclusiveOpenOfAnExistingFileGivesNothingBack() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(count: 40 * 1024).write(to: root.appendingPathComponent("existing.bin"))
        // Each 'wx' open fails (the file exists) and must not credit the 40 KiB it would have truncated.
        #expect(try runQuota("""
            const codes = [];
            for (let i = 0; i < 5; i++) {
              try { await tjs.open('existing.bin', 'wx'); codes.push('opened'); } catch (e) { codes.push(e.code); }
            }
            try { await tjs.writeFile('more.bin', new Uint8Array(30 * 1024)); codes.push('ok'); } catch (e) { codes.push(e.code); }
            codes.join()
            """, root: root) == "EEXIST,EEXIST,EEXIST,EEXIST,EEXIST,ENOSPC")
        #expect(try Data(contentsOf: root.appendingPathComponent("existing.bin")).count == 40 * 1024)
    }

    @Test func writesToAnAppendDescriptorAreChargedTheirFullLength() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(count: 40 * 1024).write(to: root.appendingPathComponent("existing.bin"))
        // Whether a positioned write to an append descriptor lands at the end is up to the platform (Linux appends,
        // Darwin honours the position), so the charge must not depend on it.
        #expect(try runQuota("""
            const codes = [];
            const f = await tjs.open('log.bin', 'a');
            for (let i = 0; i < 4; i++) {
              try { await f.write(new Uint8Array(10 * 1024), 0); codes.push('ok'); } catch (e) { codes.push(e.code); }
            }
            await f.close();
            codes.join()
            """, root: root) == "ok,ok,ENOSPC,ENOSPC")
    }

    @Test func aFileThatIsStillOpenCannotBeUnlinkedToWinBackItsQuota() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try runQuota("""
            const out = [];
            const f = await tjs.open('open.bin', 'w+');
            await f.write(new Uint8Array(40 * 1024));
            // Refused while the handle is open: the bytes stay on disk and the handle can still grow them.
            try { await tjs.remove('open.bin'); out.push('removed'); } catch (e) { out.push(e.code); }
            try { await tjs.writeFile('other.bin', new Uint8Array(30 * 1024)); out.push('ok'); } catch (e) { out.push(e.code); }
            // Once the last handle is closed the unlink succeeds and the credit comes back, once.
            await f.close();
            await tjs.remove('open.bin');
            await tjs.writeFile('other.bin', new Uint8Array(30 * 1024)); out.push('after');
            try { await tjs.writeFile('third.bin', new Uint8Array(40 * 1024)); out.push('ok'); } catch (e) { out.push(e.code); }
            out.join()
            """, root: root) == "EBUSY,ENOSPC,after,ENOSPC")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("open.bin").path))
    }

    @Test func theEntryLimitIsEnforcedAtTheStartAndWhileRunning() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let limit = 10_000
        // 9,998 files in nested directories (scanning is recursive) plus two directories.
        for dir in 0..<2 { try FileManager.default.createDirectory(at: root.appendingPathComponent("d\(dir)"), withIntermediateDirectories: true) }
        for index in 0..<(limit - 2) {
            let path = root.appendingPathComponent("d\(index % 2)/f\(index)")
            #expect(FileManager.default.createFile(atPath: path.path, contents: nil))
        }
        // Exactly at the limit: allowed, and nothing more can be created, whichever way.
        let outcome = try runQuota("""
            const codes = [];
            try { await tjs.writeFile('d0/new.bin', new Uint8Array(1)); codes.push('ok'); } catch (e) { codes.push(e.code); }
            try { await tjs.makeDir('newdir'); codes.push('ok'); } catch (e) { codes.push(e.code); }
            try { await tjs.copyFile('d0/f0', 'copy.bin'); codes.push('ok'); } catch (e) { codes.push(e.code); }
            try { await tjs.makeTempFile('tmpXXXXXX'); codes.push('ok'); } catch (e) { codes.push(e.code); }
            // Removing one makes room for exactly one.
            await tjs.remove('d0/f0');
            try { await tjs.writeFile('d0/new.bin', new Uint8Array(1)); codes.push('ok'); } catch (e) { codes.push(e.code); }
            try { await tjs.writeFile('d0/new2.bin', new Uint8Array(1)); codes.push('ok'); } catch (e) { codes.push(e.code); }
            // Overwriting an existing file adds nothing.
            await tjs.writeFile('d0/new.bin', new Uint8Array(2)); codes.push('rewritten');
            codes.join()
            """, root: root)
        #expect(outcome == "ENOSPC,ENOSPC,ENOSPC,ENOSPC,ok,ENOSPC,rewritten", "\(outcome)")

        // Over the limit the run is not refused: the quota counts as full, so the script can only clean up.
        #expect(FileManager.default.createFile(atPath: root.appendingPathComponent("d1/one-too-many").path, contents: nil))
        #expect(FileManager.default.createFile(atPath: root.appendingPathComponent("d1/one-too-many-2").path, contents: nil))
        let full = try runQuota("""
            const codes = [];
            try { await tjs.writeFile('fresh.bin', new Uint8Array(1)); codes.push('ok'); } catch (e) { codes.push(e.code); }
            try { await tjs.writeFile('d1/one-too-many', new Uint8Array(1)); codes.push('ok'); } catch (e) { codes.push(e.code); }
            try { await tjs.makeDir('newdir'); codes.push('ok'); } catch (e) { codes.push(e.code); }
            await tjs.remove('d1/one-too-many');
            await tjs.remove('d1/one-too-many-2');
            codes.push('removed');
            // Back under the limit on disk, but the run keeps its measurement: still nothing is added.
            try { await tjs.writeFile('fresh.bin', new Uint8Array(1)); codes.push('ok'); } catch (e) { codes.push(e.code); }
            codes.join()
            """, root: root)
        #expect(full == "ENOSPC,ENOSPC,ENOSPC,removed,ENOSPC", "\(full)")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("d1/one-too-many").path))
        // The next run measures again: the directory is back at the limit, and with one entry fewer it has room.
        try FileManager.default.removeItem(at: root.appendingPathComponent("d0/new.bin"))
        #expect(try runQuota("await tjs.writeFile('fresh.bin', new Uint8Array(1)); 'written'", root: root) == "written")
    }

    // MARK: file modes

    @Test func scriptsCannotChangeModesAndCannotLockThemselvesOut() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try runQuota("""
            const f = await tjs.open('f.bin', 'w', 0);
            const out = [typeof tjs.chmod, typeof f.chmod, typeof tjs.chown];
            await f.write(new Uint8Array([1, 2, 3]));
            await f.close();
            await tjs.makeDir('d', { mode: 0 });
            await tjs.makeDir('deep/er', { mode: 0, recursive: true });
            await tjs.writeFile('d/x.bin', new Uint8Array([4]));
            await tjs.writeFile('deep/er/y.bin', new Uint8Array([5]));
            const tmp = await tjs.makeTempDir('tmp-XXXXXX');
            await tjs.writeFile(tmp + '/z.bin', new Uint8Array([6]));
            const handle = await tjs.makeTempFile('tf-XXXXXX');
            await handle.write(new Uint8Array([7]));
            await handle.close();
            out.push((await tjs.readFile('f.bin')).length, (await tjs.readFile('d/x.bin')).length);
            for await (const entry of await tjs.readDir('d')) out.push(entry.name);
            out.join()
            """, root: root) == "undefined,undefined,undefined,3,1,x.bin")
        func mode(_ name: String) throws -> Int {
            try (FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(name).path)[.posixPermissions] as? Int) ?? -1
        }
        #expect(try mode("f.bin") & 0o600 == 0o600)
        #expect(try mode("d") & 0o700 == 0o700)
        #expect(try mode("deep/er") & 0o700 == 0o700)
    }

    @Test func aDirectoryLeftWithoutOwnerAccessDoesNotLockThePluginOut() throws {
        let root = try makeTemporaryDirectory()
        defer {
            // Whatever the test left, the tree must be removable.
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("locked").path)
            try? FileManager.default.removeItem(at: root)
        }
        let locked = root.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked.appendingPathComponent("inner"), withIntermediateDirectories: true)
        try Data([1, 2]).write(to: locked.appendingPathComponent("a.bin"))
        try Data([3]).write(to: locked.appendingPathComponent("inner/b.bin"))
        try Data([9]).write(to: root.appendingPathComponent("mute.bin"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.appendingPathComponent("inner").path)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.appendingPathComponent("mute.bin").path)
        #expect(try runQuota("""
            const out = [];
            out.push((await tjs.readFile('locked/a.bin')).length, (await tjs.readFile('locked/inner/b.bin')).length);
            out.push((await tjs.readFile('mute.bin')).length);
            await tjs.writeFile('locked/new.bin', new Uint8Array(1));
            await tjs.remove('locked/inner/b.bin');
            out.push('cleaned');
            out.join()
            """, root: root) == "2,1,1,cleaned")
    }

    // MARK: descriptors

    private static func openDescriptorCount() throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
    }

    @Test func failingToWrapAnOpenFileClosesItsDescriptor() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([1]).write(to: root.appendingPathComponent("f.bin"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dir"), withIntermediateDirectories: true)
        let before = try Self.openDescriptorCount()
        // Each run fills the 8 MiB heap, gives back `margin` of the smallest blocks, shifts the edge by `pad`
        // bytes and opens a file and a directory listing over and over. Wrapping the handle in a JS object needs
        // memory; where it is missing the request must not leave the descriptor open (without the fix about one
        // descriptor per run in the `margin == 1` band stays open). Results are counted in typed arrays only.
        var runs = 0
        for margin in 0...2 {
            for pad in 0..<40 {
                let source = """
                    const keep = [];
                    const seen = new Int32Array(2);
                    for (const size of [100, 1]) {
                      try { for (;;) keep.push(new Array(size).fill(1)); } catch {}
                    }
                    for (let i = 0; i < \(margin); i++) keep.pop();
                    const pad = 'x'.repeat(\(pad));
                    for (let i = 0; i < 40; i++) {
                      try { await tjs.open('f.bin', 'r'); seen[0]++; } catch { seen[1]++; }
                      try { await tjs.readDir('dir'); } catch {}
                    }
                    keep.length = 0;
                    'done'
                    """
                var request = JSRuntimeRequest(kind: .script, source: source, filesystemRoot: root)
                request.limits = JSRuntimeLimits(heapBytes: 8 << 20)
                do { _ = try JSRuntimeExecutor.run(request, cancellation: ScriptCancellation()) }
                catch let failure as JSRuntimeFailure { #expect([.heapLimit, .exception].contains(failure), "\(failure)") }
                runs += 1
            }
        }
        let after = try Self.openDescriptorCount()
        #expect(runs == 120)
        #expect(after - before < 8, "descriptors \(before) -> \(after)")
    }
}
