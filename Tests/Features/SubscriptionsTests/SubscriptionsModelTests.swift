import Profiles
import Testing

@testable import SubscriptionsFeature

@MainActor
struct SubscriptionsModelTests {
    @Test func startsIdleWithoutReading() {
        let model = SubscriptionsModel(store: MockSubscriptionStore(error: .corrupt(path: "/x", problem: "bad")))

        #expect(model.state == .idle)
    }

    @Test func loadKeepsTheStoreOrderAndFields() {
        let model = SubscriptionsModel(store: MockSubscriptionStore(subscriptions: SubscriptionSamples.all))

        model.load()

        #expect(model.state == .loaded(SubscriptionSamples.all))
        guard case .loaded(let subscriptions) = model.state else {
            Issue.record("Expected loaded state")
            return
        }
        #expect(subscriptions.map(\.id) == ["a", "b", "c", "d", "e"])
        #expect(subscriptions[0].usage?.total == 200_000_000_000)
        #expect(subscriptions[3].lastFailure?.reason == .httpStatus(403))
    }

    @Test func aReadFailureIsAnErrorNotAnEmptyList() {
        let error = ProfileStoreError.corrupt(path: "/data/subscriptions.json", problem: "not JSON")
        let model = SubscriptionsModel(
            store: MockSubscriptionStore(subscriptions: SubscriptionSamples.all, error: error))

        model.load()

        #expect(model.state == .failed(error))
    }

    @Test func reasonPassesThroughUnreachableAndFormatsTooLarge() {
        #expect(
            SubscriptionsText.reason(
                .unreachable(code: -1009, problem: "The Internet connection appears to be offline."))
                == "The Internet connection appears to be offline.")
        #expect(SubscriptionsText.reason(.tooLarge(limit: 20_000_000)).contains("20 MB"))
    }
}
