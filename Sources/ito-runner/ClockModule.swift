import Foundation

/// The wall clock a plugin reads through `ito:core/clock.now_v1`. A host injects its own to make
/// time deterministic in tests; every runner has `SystemClockModule` until it is replaced.
public protocol ClockModule: Sendable {
    /// Milliseconds since 1970-01-01 UTC. Never blocks.
    func nowMilliseconds() -> Int64
}

/// The system's wall clock.
public struct SystemClockModule: ClockModule {
    public init() {}

    public func nowMilliseconds() -> Int64 {
        let seconds = Date().timeIntervalSince1970
        guard seconds.isFinite else { return 0 }
        return Int64(seconds * 1000)
    }
}
