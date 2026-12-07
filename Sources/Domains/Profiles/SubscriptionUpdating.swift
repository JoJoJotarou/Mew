/// Downloads, validates, and persists a subscription's YAML profile.
public protocol SubscriptionUpdating: Sendable {
    func update(_ subscription: Subscription) async throws(ProfileStoreError) -> Subscription
}
