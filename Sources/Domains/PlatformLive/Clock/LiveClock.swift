import Foundation

/// Live system monotonic clock backed by `ContinuousClock`, plus live wall-clock access
/// (only `Live` modules touch `Date()`).
public struct LiveClock: Clock, Sendable {
    private let base = ContinuousClock()

    public init() {}

    public var now: ContinuousClock.Instant { base.now }
    public var minimumResolution: Duration { base.minimumResolution }

    public func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
        try await base.sleep(until: deadline, tolerance: tolerance)
    }

    public static func currentDate() -> Date {
        Date()
    }
}
