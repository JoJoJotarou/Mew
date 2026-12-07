#if DEBUG
    import Foundation
    import os

    /// Controllable in-memory `SubscriptionUpdating` double for tests and SwiftUI previews.
    public final class MockSubscriptionUpdater: SubscriptionUpdating {
        public typealias Handler = @Sendable (Subscription) async -> Result<Subscription, ProfileStoreError>

        private struct State: Sendable {
            var calls: [Subscription] = []
            var handler: Handler?
            var defaultUpdatedDate: Date
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(
            defaultUpdatedDate: Date = Date(timeIntervalSince1970: 1_800_000_000),
            handler: Handler? = nil
        ) {
            state = OSAllocatedUnfairLock(
                initialState: State(handler: handler, defaultUpdatedDate: defaultUpdatedDate))
        }

        public var calls: [Subscription] {
            state.withLock { $0.calls }
        }

        public var handler: Handler? {
            get { state.withLock { $0.handler } }
            set { state.withLock { $0.handler = newValue } }
        }

        public func update(_ subscription: Subscription) async throws(ProfileStoreError) -> Subscription {
            let (handler, defaultDate) = state.withLock { state in
                state.calls.append(subscription)
                return (state.handler, state.defaultUpdatedDate)
            }
            if let handler {
                return try await handler(subscription).get()
            }
            var updated = subscription
            updated.lastUpdated = defaultDate
            updated.lastFailure = nil
            updated.consecutiveFailures = 0
            return updated
        }
    }
#endif
