import Foundation
import Testing
@testable import ito_runner

@Suite(.serialized)
struct BoundedScriptExecutorTests {
    @Test func primitiveStringAndFreshContext() throws {
        #expect(try evaluate("globalThis.privateValue = 42; 'first'") == "first")
        #expect(try evaluate("typeof privateValue") == "undefined")
        #expect(try evaluate("'a\\u0000b'") == "a\0b")
        #expect(try evaluate("JSON.stringify([1, 2].map(x => x * 2))") == "[2,4]")
    }

    @Test func noAmbientHostCapabilities() throws {
        #expect(try evaluate("""
            JSON.stringify([typeof fetch, typeof XMLHttpRequest, typeof WebSocket,
              typeof require, typeof process, typeof std, typeof os, typeof document,
              typeof window, typeof setTimeout, typeof setInterval, typeof console,
              typeof SharedArrayBuffer, typeof Atomics])
            """) == "[" + Array(repeating: "\"undefined\"", count: 14).joined(separator: ",") + "]")
        // No Promise intrinsic and no module loader exist. A dynamic import expression
        // only requests a load that never runs: the completion value is unaffected.
        #expect(try evaluate("typeof Promise") == "undefined")
        #expect(try evaluate("import('file:///not-available'); 'no'") == "no")
    }

    @Test func hostFixedClockAndPureIntrinsics() throws {
        let instant: Int64 = 1_700_000_000_123
        func at(_ source: String) throws -> String {
            try BoundedScriptExecutor.evaluate(
                source: source, epochMilliseconds: instant, cancellation: ScriptCancellation())
        }
        #expect(try at("String(Date.now())") == "1700000000123")
        #expect(try at("new Date().toISOString()") == "2023-11-14T22:13:20.123Z")
        #expect(try at("String(new Date().getTimezoneOffset())") == "0")
        // Time never advances inside one evaluation, however much work runs.
        #expect(try at("var a = Date.now(); for (var i = 0; i < 2000; i++) {} String(Date.now() === a)") == "true")
        #expect(try at("""
            JSON.stringify([new Proxy({}, { get: () => 7 }).x, new Uint32Array([1, 2]).length,
              new DataView(new ArrayBuffer(4)).byteLength, typeof SharedArrayBuffer, typeof Atomics])
            """) == "[7,2,4,\"undefined\",\"undefined\"]")
        let fallback = try BoundedScriptExecutor.evaluate(source: "String(Date.now())", cancellation: ScriptCancellation())
        #expect(abs((Int64(fallback) ?? 0) - Int64(Date().timeIntervalSince1970 * 1_000)) < 60_000)
        for invalid: Int64 in [-1, 8_640_000_000_000_001] {
            #expect(throws: BoundedScriptError.invalidRequest) {
                try BoundedScriptExecutor.evaluate(source: "''", epochMilliseconds: invalid, cancellation: ScriptCancellation())
            }
        }
    }

    @Test func sanitizedErrorsAndNoObjectCoercion() throws {
        #expect(throws: BoundedScriptError.syntax) { try evaluate("const private_marker = ;") }
        #expect(throws: BoundedScriptError.exception) { try evaluate("throw new Error('private_marker')") }
        #expect(throws: BoundedScriptError.nonString) {
            try evaluate("({toString(){ for (;;) {} }})")
        }
        #expect(throws: BoundedScriptError.nonString) { try evaluate("42") }
        #expect(try evaluate("'clean after failure'") == "clean after failure")
    }

    @Test func requestedOutputByteLimit() throws {
        #expect(try evaluate("'x'.repeat(65536)").utf8.count == 65_536)
        #expect(throws: BoundedScriptError.outputLimit) { try evaluate("'x'.repeat(65537)") }
        #expect(try BoundedScriptExecutor.evaluate(source: "'é'", maxOutputBytes: 2, cancellation: ScriptCancellation()) == "é")
        #expect(throws: BoundedScriptError.outputLimit) {
            try BoundedScriptExecutor.evaluate(source: "'é'", maxOutputBytes: 1, cancellation: ScriptCancellation())
        }
    }

    @Test func invalidLimitsAndOversizedSource() {
        #expect(throws: BoundedScriptError.invalidRequest) {
            try BoundedScriptExecutor.evaluate(source: String(repeating: " ", count: 512 * 1_024 + 1), cancellation: ScriptCancellation())
        }
        for timeout: UInt32 in [0, BoundedScriptExecutor.maxTimeoutMilliseconds + 1] {
            #expect(throws: BoundedScriptError.invalidRequest) {
                try BoundedScriptExecutor.evaluate(source: "''", timeoutMilliseconds: timeout, cancellation: ScriptCancellation())
            }
        }
        for limit: UInt32 in [0, 65_537] {
            #expect(throws: BoundedScriptError.invalidRequest) {
                try BoundedScriptExecutor.evaluate(source: "''", maxOutputBytes: limit, cancellation: ScriptCancellation())
            }
        }
    }

    @Test func cancellationBeforeAndDuringExecutionIsIrreversible() throws {
        let alreadyCancelled = ScriptCancellation()
        alreadyCancelled.cancel()
        #expect(throws: BoundedScriptError.cancelled) {
            try BoundedScriptExecutor.evaluate(source: "'never runs'", cancellation: alreadyCancelled)
        }
        // Poll 1 is the fixed boundary just before evaluation; poll 2 is the interpreter's
        // first interrupt check. Neither depends on how much fuel or time the loop would use.
        for cancelAtPoll in [1, 2] {
            let cancellation = GuestCancellation(cancelAtPoll: cancelAtPoll)
            #expect(throws: BoundedScriptError.cancelled) {
                try BoundedScriptExecutor.evaluate(
                    source: "try { for (;;) {} } catch (_) {} ; 'must not succeed'",
                    onGuestPoll: { cancellation.guestPoll() },
                    cancellation: cancellation.token
                )
            }
            #expect(cancellation.pollCount == cancelAtPoll)
        }
        #expect(try evaluate("'fresh after cancellation'") == "fresh after cancellation")
    }

    @Test func infiniteLoopHasWallDeadline() throws {
        // The fuel budget is far beyond what any machine burns in 30 ms, so only the
        // wall timer can end this run.
        let started = DispatchTime.now().uptimeNanoseconds
        #expect(throws: BoundedScriptError.timedOut) {
            try BoundedScriptExecutor.evaluate(
                source: "try { for (;;) {} } catch (_) {} ; 'must not succeed'",
                timeoutMilliseconds: 30, fuel: 1_000_000_000_000_000,
                onGuestPoll: nil, cancellation: ScriptCancellation()
            )
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - started
        #expect(elapsed >= 30_000_000)
        #expect(try evaluate("'fresh after timeout'") == "fresh after timeout")
    }

    @Test func fuelEndsRunawayCodeBeforeTheWallDeadline() throws {
        // Enough fuel to start the engine, far too little for an endless loop.
        let started = DispatchTime.now().uptimeNanoseconds
        #expect(throws: BoundedScriptError.timedOut) {
            try BoundedScriptExecutor.evaluate(
                source: "try { for (;;) {} } catch (_) {} ; 'must not succeed'",
                timeoutMilliseconds: 2_000, fuel: 50_000_000,
                onGuestPoll: nil, cancellation: ScriptCancellation()
            )
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - started
        #expect(elapsed < 1_500_000_000)
    }

    @Test func recursionAndCaughtAllocationLimit() throws {
        #expect(throws: BoundedScriptError.stackLimit) {
            try evaluate("function recurse() { recurse(); } recurse(); 'no'")
        }
        #expect(throws: BoundedScriptError.memoryLimit) {
            try evaluate("try { 'x'.repeat(40 * 1024 * 1024) } catch (_) {}; 'must not succeed'")
        }
        #expect(try evaluate("'fresh after resource failure'") == "fresh after resource failure")
    }

    @Test func caughtStackFailureCannotReturnSuccess() {
        #expect(throws: BoundedScriptError.stackLimit) {
            try evaluate("function recurse(){ recurse() }; try { recurse() } catch (_) {}; 'must not succeed'")
        }
    }

    @Test func nativeHeavyPathsAndCompilerAreBounded() {
        let nativeSources = [
            "Array.prototype.sort.call({length: 9007199254740991}); 'no'",
            "/(a+)+$/.test('a'.repeat(100) + '!'); 'no'",
            "('a'.repeat(1000000) + 'b').lastIndexOf('a'.repeat(500000) + 'c'); 'no'"
        ]
        for source in nativeSources {
            #expect(throws: BoundedScriptError.timedOut) {
                try BoundedScriptExecutor.evaluate(source: source, timeoutMilliseconds: 30, cancellation: ScriptCancellation())
            }
        }
        let compileSource = String(repeating: "var x = 0;", count: 40_000)
        #expect(throws: BoundedScriptError.timedOut) {
            try BoundedScriptExecutor.evaluate(source: compileSource, timeoutMilliseconds: 1, cancellation: ScriptCancellation())
        }
    }

    private func evaluate(_ source: String) throws -> String {
        try BoundedScriptExecutor.evaluate(source: source, cancellation: ScriptCancellation())
    }
}

private final class GuestCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var polls = 0
    private let cancelAtPoll: Int
    let token = ScriptCancellation()

    init(cancelAtPoll: Int) { self.cancelAtPoll = cancelAtPoll }

    func guestPoll() {
        lock.lock()
        polls += 1
        let shouldCancel = polls >= cancelAtPoll
        lock.unlock()
        if shouldCancel { token.cancel() }
    }

    var pollCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return polls
    }
}
