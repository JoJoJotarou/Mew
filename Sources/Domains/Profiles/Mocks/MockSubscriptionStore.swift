#if DEBUG
    /// Stands in for the profile store in previews, tests and `UI_TESTING=1`: returns
    /// `subscriptions`, or throws `error` when one is set.
    public struct MockSubscriptionStore: SubscriptionStore {
        public var subscriptions: [Subscription]
        public var error: ProfileStoreError?

        public init(subscriptions: [Subscription] = [], error: ProfileStoreError? = nil) {
            self.subscriptions = subscriptions
            self.error = error
        }

        public func loadSubscriptions() throws(ProfileStoreError) -> [Subscription] {
            if let error { throw error }
            return subscriptions
        }
    }
#endif
