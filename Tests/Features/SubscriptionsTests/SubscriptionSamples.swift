import Foundation
import Profiles
import os

/// Suspends a mock async operation until a test releases it.
final class UpdateGate: Sendable {
    private struct State: Sendable {
        var released = false
        var continuation: CheckedContinuation<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func wait() async {
        await withCheckedContinuation { continuation in
            let shouldResume = state.withLock { state in
                if state.released { return true }
                state.continuation = continuation
                return false
            }
            if shouldResume { continuation.resume() }
        }
    }

    func release() {
        let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume()
    }
}

/// Subscriptions covering the cells' combinations: full usage and expiry, used traffic
/// without a quota, nothing from the server, and failed updates with and without an
/// earlier success.
enum SubscriptionSamples {
    static let all = [full, usedOnly, bare, failedAfterSuccess, neverUpdated]

    static let full: Subscription = {
        var subscription = make("a", "Tokyo Fiber")
        subscription.lastUpdated = date(1_796_000_000)
        subscription.usage = SubscriptionUsage(
            upload: 1_234_567_890, download: 38_765_432_100, total: 200_000_000_000, expire: date(1_830_000_000))
        return subscription
    }()

    static let usedOnly: Subscription = {
        var subscription = make("b", "Pay As You Go")
        subscription.lastUpdated = date(1_795_900_000)
        subscription.usage = SubscriptionUsage(download: 5_432_100)
        return subscription
    }()

    static let bare: Subscription = {
        var subscription = make("c", "Self-hosted")
        subscription.lastUpdated = date(1_795_800_000)
        return subscription
    }()

    static let failedAfterSuccess: Subscription = {
        var subscription = make("d", "A Provider With A Very Long Name That Does Not Fit In Its Column")
        subscription.lastUpdated = date(1_795_000_000)
        subscription.usage = SubscriptionUsage(
            upload: 0, download: 0, total: 100_000_000_000, expire: date(1_797_000_000))
        subscription.lastFailure = SubscriptionFailure(date: date(1_796_100_000), reason: .httpStatus(403))
        subscription.consecutiveFailures = 2
        return subscription
    }()

    static let neverUpdated: Subscription = {
        var subscription = make("e", "Backup")
        subscription.lastFailure = SubscriptionFailure(date: date(1_796_100_000), reason: .timedOut)
        subscription.consecutiveFailures = 1
        return subscription
    }()

    private static func make(_ id: String, _ name: String) -> Subscription {
        Subscription(id: id, name: name, url: URL(string: "https://example.com/\(id)")!)
    }

    private static func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: seconds)
    }
}
