/// Where the user's subscriptions are kept, in the user's order.
public protocol SubscriptionStore: Sendable {
    /// An empty list only when nothing has been saved yet; a file that cannot be read or
    /// decoded throws, so it never reads as no subscriptions.
    func loadSubscriptions() throws(ProfileStoreError) -> [Subscription]
}

public enum ProfileStoreError: Error, Equatable {
    /// A record whose id is not a safe folder name, as a hand-edited file may hold.
    case invalidID(String)
    /// Two records whose ids differ at most in case.
    case duplicateID(String)
    case unreadable(path: String, problem: String)
    /// The file reads but does not decode.
    case corrupt(path: String, problem: String)
    case unwritable(path: String, problem: String)
}
