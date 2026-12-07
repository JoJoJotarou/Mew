#if DEBUG
    import Foundation
    import os

    /// Stands in for the profile store in previews, tests and `UI_TESTING=1`: returns
    /// `subscriptions`, or throws `error` when one is set.
    public final class MockSubscriptionStore: SubscriptionStore {
        private struct State: Sendable {
            var subscriptions: [Subscription]
            var error: ProfileStoreError?
            var saveError: ProfileStoreError?
            var deleteError: ProfileStoreError?
            var texts: [String: Data]
            var deletedIDs: [String] = []
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(
            subscriptions: [Subscription] = [],
            error: ProfileStoreError? = nil,
            saveError: ProfileStoreError? = nil,
            deleteError: ProfileStoreError? = nil,
            texts: [String: Data] = [:]
        ) {
            state = OSAllocatedUnfairLock(
                initialState: State(
                    subscriptions: subscriptions,
                    error: error,
                    saveError: saveError,
                    deleteError: deleteError,
                    texts: texts
                ))
        }

        public var subscriptions: [Subscription] {
            get { state.withLock { $0.subscriptions } }
            set { state.withLock { $0.subscriptions = newValue } }
        }

        public var error: ProfileStoreError? {
            get { state.withLock { $0.error } }
            set { state.withLock { $0.error = newValue } }
        }

        public var saveError: ProfileStoreError? {
            get { state.withLock { $0.saveError } }
            set { state.withLock { $0.saveError = newValue } }
        }

        public var deleteError: ProfileStoreError? {
            get { state.withLock { $0.deleteError } }
            set { state.withLock { $0.deleteError = newValue } }
        }

        public var deletedIDs: [String] {
            state.withLock { $0.deletedIDs }
        }

        public func loadSubscriptions() throws(ProfileStoreError) -> [Subscription] {
            let result: Result<[Subscription], ProfileStoreError> = state.withLock { state in
                if let error = state.error { return .failure(error) }
                return .success(state.subscriptions)
            }
            return try result.get()
        }

        public func saveSubscriptions(_ subscriptions: [Subscription]) throws(ProfileStoreError) {
            var folders = Set<String>()
            for subscription in subscriptions where !folders.insert(subscription.id.lowercased()).inserted {
                throw .duplicateID(subscription.id)
            }
            let result: Result<Void, ProfileStoreError> = state.withLock { state in
                if let saveError = state.saveError { return .failure(saveError) }
                state.subscriptions = subscriptions
                return .success(())
            }
            try result.get()
        }

        public func deleteSubscriptionData(id: String) throws(ProfileStoreError) {
            guard ProfileComposer.isSafeProfileID(id) else { throw .invalidID(id) }
            let result: Result<Void, ProfileStoreError> = state.withLock { state in
                if let deleteError = state.deleteError { return .failure(deleteError) }
                state.deletedIDs.append(id)
                state.texts[id] = nil
                return .success(())
            }
            try result.get()
        }

        public func subscriptionText(id: String) throws(ProfileStoreError) -> Data {
            guard ProfileComposer.isSafeProfileID(id) else { throw .invalidID(id) }
            let result: Result<Data, ProfileStoreError> = state.withLock { state in
                guard let data = state.texts[id] else {
                    return .failure(.unreadable(path: "profiles/\(id)/subscription.yaml", problem: "missing"))
                }
                return .success(data)
            }
            return try result.get()
        }
    }
#endif
