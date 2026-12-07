import OSLog
import Observation
import Profiles

/// The Subscriptions page's list, read from the store in the user's order.
@Observable
public final class SubscriptionsModel {
    public enum State: Equatable {
        /// Before the first read.
        case idle
        case loaded([Subscription])
        /// The list could not be read; never shown as an empty list.
        case failed(ProfileStoreError)
    }

    public private(set) var state: State = .idle

    @ObservationIgnored private let store: any SubscriptionStore

    public init(store: any SubscriptionStore) {
        self.store = store
    }

    /// Reads the list again; the page calls it each time it appears.
    public func load() {
        do {
            state = .loaded(try store.loadSubscriptions())
        } catch {
            Log.subscriptions.error("reading subscriptions failed: \(String(describing: error), privacy: .private)")
            state = .failed(error)
        }
    }
}
