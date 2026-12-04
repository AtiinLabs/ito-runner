import CryptoKit
import Foundation
import WasmKit

/// Stable, sanitized failures from the compute-only JavaScript interpreter.
/// These codes never contain source text or JavaScript exception descriptions.
public enum BoundedScriptError: String, Error, Sendable {
    case invalidRequest = "invalid_request"
    case syntax
    case exception
    case timedOut = "timed_out"
    case cancelled
    case memoryLimit = "memory_limit"
    case stackLimit = "stack_limit"
    case outputLimit = "output_limit"
    case nonString = "non_string"
}

/// Compute-only QuickJS execution inside a separate, bounded WasmKit instance.
///
/// Call synchronously on the runner's serialized execution queue, not MainActor.
/// Every evaluation destroys its own store and linear memory before returning.
/// No network, filesystem, DOM, timers, OS bindings, or import loader is exposed.
/// Independent outer-VM fuel and epoch checks cover the engine, compiler, native
/// intrinsics, allocator and serialization, even if guest engine state is corrupt.
/// Wall deadlines are cooperative rather than a hard realtime guarantee.
public enum BoundedScriptExecutor {
    static var isAvailable: Bool { guestBytes != nil }

    /// Outer-VM fuel for one evaluation, covering guest initialization, compilation,
    /// execution and serialization together.
    ///
    /// WasmKit prices every straight-line region once, up front. QuickJS runs its
    /// bytecode in one very large dispatch loop, so each interpreted branch costs the
    /// size of that loop: measured ~1.4e5 fuel per branch, not one unit per bytecode.
    /// Fuel therefore tracks guest work rather than wall time. Measured on Apple
    /// silicon, release build: a spinning loop burns ~1e12 fuel/s, the 179 KB site
    /// signing program ~1.4e8 fuel/ms (1.21e11 fuel in ~0.86 s, direct threading). Other release
    /// measurements (token threading): runtime start-up 4.9e6; compile and run a 282 KB source 3.8e9; 1 KiB SHA-256 in JS
    /// 6.2e9; 16 KiB SHA-256 8.8e10. Debug builds run ~100x slower per fuel unit,
    /// so only the wall deadline fires there.
    /// 3e11 is ~2.5x the signing program's measured use. Fuel is the bound on runaway code
    /// (an unbounded interpreter loop ends after ~0.3 s here); the wall deadline, up to
    /// `maxTimeoutMilliseconds`, only caps how long a slower device may take on real work.
    static let outerFuelCeiling: UInt64 = 300_000_000_000
    /// The longest deadline a request may ask for: the real signing program takes ~0.9 s in a
    /// release build on an M-series Mac, and older phones run it several times slower.
    static let maxTimeoutMilliseconds: UInt32 = 10_000
    /// Executes at most 512 KiB of UTF-8 source with a 32 MiB engine heap,
    /// a 256 KiB QuickJS stack guard inside a 512 KiB guest C stack, a 512 KiB
    /// VM stack, and 64 MiB maximum enclosing linear memory.
    /// The completion value must already be a primitive string, never coerced.
    /// Cancellation immediately signals the enclosing VM; terminal failures cannot
    /// be recovered by JavaScript catch blocks. Bounds outside the stated maxima
    /// are rejected, not silently raised. The guest has no clock: `Date` reads the single
    /// fixed instant `epochMilliseconds` (default: the host wall clock when evaluation
    /// starts), so time never advances while a script runs.
    public static func evaluate(
        source: String,
        timeoutMilliseconds: UInt32 = 2_000,
        maxOutputBytes: UInt32 = 65_536,
        epochMilliseconds: Int64? = nil,
        cancellation: ScriptCancellation
    ) throws -> String {
        try evaluate(
            source: source, timeoutMilliseconds: timeoutMilliseconds,
            maxOutputBytes: maxOutputBytes, epochMilliseconds: epochMilliseconds,
            onGuestPoll: nil, cancellation: cancellation
        )
    }

    // A guest-boundary hook makes cancellation ordering deterministic in tests.
    static func evaluate(
        source: String,
        timeoutMilliseconds: UInt32 = 2_000,
        maxOutputBytes: UInt32 = 65_536,
        epochMilliseconds: Int64? = nil,
        fuel: UInt64 = outerFuelCeiling,
        onGuestPoll: (@Sendable () -> Void)?,
        cancellation: ScriptCancellation
    ) throws -> String {
        let sourceLength = source.utf8.count
        guard sourceLength <= 512 * 1_024,
              (1...maxTimeoutMilliseconds).contains(timeoutMilliseconds),
              (1...65_536).contains(maxOutputBytes) else {
            throw BoundedScriptError.invalidRequest
        }
        // The guest has no clock of its own: Date reads this one fixed instant, which
        // defaults to the host's wall clock when the evaluation starts.
        let epochMilliseconds = epochMilliseconds ?? Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down))
        guard (0...8_640_000_000_000_000).contains(epochMilliseconds) else {
            throw BoundedScriptError.invalidRequest
        }
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMilliseconds) * 1_000_000
        let engine = Engine(configuration: EngineConfiguration(
            threadingModel: .direct, stackSize: 512 * 1_024,
            fuelMetering: true, epochInterruption: true
        ))
        let ticker = engine.epochTicker
        let store = Store(engine: engine)
        // Arm the outer limit before binding an already-cancelled token.
        store.fuel = Fuel(remaining: fuel)
        store.setEpochDeadline(ticksBeyondCurrent: 1)
        let budget = ScriptExecutionBudget(
            deadline: deadline, cancellation: cancellation,
            interrupt: { ticker.increment() }
        )
        defer { budget.finish() }
        try budget.check()
        do {
            guard let bytes = guestBytes else { throw BoundedScriptError.exception }
            let module = try parseWasm(bytes: bytes)
            let poll = Function(store: store, parameters: [], results: [.i32]) { _, _ in
                onGuestPoll?()
                try budget.check()
                return [.i32(0)]
            }
            guard module.imports.count == 1,
                  let imported = module.imports.first,
                  imported.module == "ito_control", imported.name == "poll",
                  case .function(let typeIndex) = imported.descriptor,
                  module.types.indices.contains(Int(typeIndex)),
                  module.types[Int(typeIndex)] == poll.type else {
                throw BoundedScriptError.exception
            }
            let instance = try module.instantiate(store: store, imports: ["ito_control": ["poll": poll]])
            guard case .memory(let memory)? = instance.exports["memory"],
                  memory.type.max == 1_024, !memory.type.isMemory64 else {
                throw BoundedScriptError.exception
            }
            try budget.check()
            _ = try function("_initialize", in: instance, parameters: [], results: [])([])
            let allocate = try function("ito_alloc", in: instance, parameters: [.i32], results: [.i32])
            let pointer = try i32(allocate([.i32(UInt32(sourceLength + 1))]))
            guard pointer != 0 else { throw BoundedScriptError.memoryLimit }
            try validateRange(pointer: pointer, length: sourceLength + 1, memory: memory)
            source.withCString { sourceBytes in
                memory.withUnsafeMutableBufferPointer(offset: UInt(pointer), count: sourceLength + 1) { destination in
                    destination.copyMemory(from: UnsafeRawBufferPointer(start: sourceBytes, count: sourceLength + 1))
                }
            }
            try budget.check()
            let run = try function("ito_evaluate", in: instance, parameters: [.i32, .i32, .i32, .i64], results: [.i32])
            let status = try i32(run([.i32(pointer), .i32(UInt32(sourceLength)), .i32(maxOutputBytes), .i64(UInt64(epochMilliseconds))]))
            try budget.check()
            try checkStatus(status)
            let outputPointer = try i32(function("ito_output_pointer", in: instance, parameters: [], results: [.i32])([]))
            let outputLength = try i32(function("ito_output_length", in: instance, parameters: [], results: [.i32])([]))
            guard outputLength <= maxOutputBytes else { throw BoundedScriptError.outputLimit }
            try validateRange(pointer: outputPointer, length: Int(outputLength), memory: memory)
            let result = memory.withUnsafeMutableBufferPointer(offset: UInt(outputPointer), count: Int(outputLength)) { buffer in
                String(bytes: buffer, encoding: .utf8)
            }
            guard let result else { throw BoundedScriptError.exception }
            try budget.complete()
            return result
        } catch {
            // A latched deadline/cancellation always wins over guest return values.
            try budget.check()
            if let failure = error as? BoundedScriptError { throw failure }
            if let trap = error as? Trap, trap.isOutOfFuel || trap.isEpochDeadlineReached {
                throw BoundedScriptError.timedOut
            }
            if let trap = error as? Trap, trap.isCallStackExhausted {
                throw BoundedScriptError.stackLimit
            }
            throw BoundedScriptError.exception
        }
    }

    private static let guestBytes: [UInt8]? = {
        let expectedDigest: [UInt8] = [
            0x0f, 0x7a, 0x73, 0x1b, 0x36, 0x8b, 0xe4, 0x19,
            0xef, 0xa2, 0xd4, 0xba, 0x7b, 0x89, 0x71, 0x19,
            0x00, 0xc4, 0x67, 0xc7, 0x9f, 0xf2, 0xde, 0x98,
            0xb7, 0x5d, 0x14, 0x67, 0x25, 0x4a, 0xcc, 0xd8
        ]
        guard let url = Bundle.module.url(forResource: "QuickJS", withExtension: "wasm"),
              let data = try? Data(contentsOf: url),
              SHA256.hash(data: data).elementsEqual(expectedDigest) else { return nil }
        return Array(data)
    }()

    private static func function(
        _ name: String, in instance: Instance,
        parameters: [ValueType], results: [ValueType]
    ) throws -> Function {
        guard case .function(let function)? = instance.exports[name],
              function.type.parameters == parameters, function.type.results == results else {
            throw BoundedScriptError.exception
        }
        return function
    }

    private static func i32(_ values: [Value]) throws -> UInt32 {
        guard values.count == 1, case .i32(let value) = values[0] else {
            throw BoundedScriptError.exception
        }
        return value
    }

    private static func validateRange(pointer: UInt32, length: Int, memory: Memory) throws {
        let size = memory.data.count
        let offset = Int(pointer)
        guard length >= 0, offset <= size, length <= size - offset else {
            throw BoundedScriptError.exception
        }
    }

    private static func checkStatus(_ status: UInt32) throws {
        switch status {
        case 0: return
        case 1: throw BoundedScriptError.invalidRequest
        case 2: throw BoundedScriptError.syntax
        case 3: throw BoundedScriptError.exception
        case 4: throw BoundedScriptError.timedOut
        case 5: throw BoundedScriptError.cancelled
        case 6: throw BoundedScriptError.memoryLimit
        case 7: throw BoundedScriptError.stackLimit
        case 8: throw BoundedScriptError.outputLimit
        case 9: throw BoundedScriptError.nonString
        default: throw BoundedScriptError.exception
        }
    }
}

// Timer state contains no store, instance, guest memory or pointers. Stopping an
// evaluation invalidates the state under the same lock used to publish failure.
private final class ScriptExecutionBudget: @unchecked Sendable {
    private let lock = NSLock()
    private let deadline: UInt64
    private let cancellation: ScriptCancellation
    private let interrupt: @Sendable () -> Void
    private let timer: DispatchSourceTimer
    private var registration: UUID?
    private var failure: BoundedScriptError?
    private var active = true

    init(
        deadline: UInt64, cancellation: ScriptCancellation,
        interrupt: @escaping @Sendable () -> Void
    ) {
        self.deadline = deadline
        self.cancellation = cancellation
        self.interrupt = interrupt
        timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: DispatchTime(uptimeNanoseconds: deadline))
        timer.setEventHandler { [weak self] in self?.publish(.timedOut) }
        registration = cancellation.register { [weak self] in self?.publish(.cancelled) }
        timer.resume()
    }

    func check() throws {
        if cancellation.isCancelled { publish(.cancelled) }
        if DispatchTime.now().uptimeNanoseconds >= deadline { publish(.timedOut) }
        lock.lock()
        let failure = failure
        lock.unlock()
        if let failure { throw failure }
    }

    private func publish(_ candidate: BoundedScriptError) {
        lock.lock()
        let shouldInterrupt = active && failure == nil
        if shouldInterrupt { failure = candidate }
        lock.unlock()
        if shouldInterrupt { interrupt() }
    }

    // Detach and sample cancellation under its lock while success is committed.
    // A callback already extracted by cancel() cannot race a successful return.
    func complete() throws {
        lock.lock()
        let cancelled = cancellation.unregister(registration)
        if failure == nil {
            if cancelled { failure = .cancelled }
            else if DispatchTime.now().uptimeNanoseconds >= deadline { failure = .timedOut }
        }
        active = false
        let failure = failure
        lock.unlock()
        timer.cancel()
        if let failure { throw failure }
    }

    func finish() {
        lock.lock()
        active = false
        lock.unlock()
        cancellation.unregister(registration)
        timer.cancel()
    }
}
