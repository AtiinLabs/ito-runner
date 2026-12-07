import Foundation
import Testing
import WAT
import WasmKit
@testable import ito_runner

private final class EpochCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

extension ItoRunner {
    fileprivate func deadlineProbe() async throws {
        try await performSerialized(context: .test, deadline: ("probe", 0)) {
            _ = try self.executeExport("probe")
        }
    }

    fileprivate func expirePendingEnvelope() {
        guard let token = bridge?.activeCallToken else { return }
        let watchdog = ExportWatchdog(token: token, name: "get_management_v1", seconds: 3600) {}
        watchdog.expire()
        watchdog.finish()
    }
}

@Suite("Ito 1.9 overall export watchdog")
struct Ito19WatchdogTests {
    struct PendingNet: NetModule {
        let entered: AsyncStream<Void>.Continuation
        let cancelled: AsyncStream<Void>.Continuation
        func fetch(request: NetRequest, context: NetworkOperationContext) async throws -> NetResponse {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            defer { continuation.finish(); cancelled.yield() }
            entered.yield()
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
            throw CancellationError()
        }
    }

    @Test func overallExpiryCancelsPendingNetworkAndCannotClaimRemoteRollback() async throws {
        let (entered, didEnter) = AsyncStream<Void>.makeStream()
        let (cancelled, didCancel) = AsyncStream<Void>.makeStream()
        let request = try ItoPostcardEncoder(abiVersion: 3).encode(
            NetRequest(url: "https://example.test/", method: "POST", headers: [:], body: nil))
        let escaped = request.map { String(format: "\\%02x", $0) }.joined()
        let bytes = try wat2wasm("""
            (module
              (import "ito:core/net" "fetch" (func $fetch (param i32 i32) (result i32)))
              (memory (export "memory") 1) \(abi3Prelude())
              (data (i32.const 64) "\(escaped)")
              (func (export "get_management_v1") (result i64)
                i32.const 64 i32.const \(request.count) call $fetch drop i64.const 0))
            """)
        let runner = ItoRunner()
        await runner.setNetModule(PendingNet(entered: didEnter, cancelled: didCancel))
        try await runner.loadPlugin(fromBytes: bytes)
        let call = Task { try await runner.getManagementIndex(context: .test) }
        var started = entered.makeAsyncIterator()
        _ = await started.next()
        await runner.expirePendingEnvelope()
        await #expect(throws: ItoError.exportTimedOut(function: "get_management_v1")) { try await call.value }
        var cancellation = cancelled.makeAsyncIterator()
        _ = await cancellation.next()
        #expect(!ItoError.exportTimedOut(function: "get_management_v1").localizedDescription.contains("rolled back"))
    }
    @Test func expiredWatchdogCannotOverwritePolicyAndCompletedWatchdogCannotInterruptNextCall() {
        let token = CallToken(context: .test)
        let counter = EpochCounter()
        let watchdog = ExportWatchdog(token: token, name: "probe", seconds: 3600) { counter.increment() }
        let id = token.addCancellationObserver { watchdog.interrupt() }
        watchdog.expire()
        #expect(token.terminalOutcome == .exportTimedOut("probe"))
        #expect(counter.value == 1)
        watchdog.finish()
        watchdog.expire()
        watchdog.interrupt()
        #expect(counter.value == 1)
        token.removeCancellationObserver(id)

        let policyToken = CallToken(context: .test)
        policyToken.recordCancellationOutcome()
        let late = ExportWatchdog(token: policyToken, name: "late", seconds: 3600) {}
        late.expire()
        #expect(policyToken.terminalOutcome == .cancelled)
        late.finish()
    }

    @Test func pureGuestLoopIsActuallyInterruptedAndInstanceRetired() async throws {
        let bytes = try wat2wasm("""
            (module (memory (export "memory") 1) \(abi3Prelude())
              (func (export "probe") (loop $spin br $spin)))
            """)
        let runner = ItoRunner()
        try await runner.loadPlugin(fromBytes: bytes)
        await #expect(throws: ItoError.exportTimedOut(function: "probe")) { try await runner.deadlineProbe() }
        // A guest whose execution was interrupted is not reused; no second loop runs.
        do { try await runner.deadlineProbe(); Issue.record("Interrupted instance was reused") }
        catch let error as ItoError { #expect(error.isCrash) }
    }
}
