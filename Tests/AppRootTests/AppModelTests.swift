import AppRoot
import Foundation
import Platform
import Profiles
import SettingsFeature
import SubscriptionsFeature
import Testing

@MainActor
struct AppModelTests {
    @Test func initHasNoLaunchSideEffects() {
        let appearance = MockAppearanceService()
        let updater = MockUpdaterService()
        let services = AppServices.mock(
            platform: PlatformServices.mock(updater: updater, appearance: appearance)
        )

        let model = AppModel(services: services)

        _ = model
        #expect(appearance.applied.isEmpty)
        #expect(updater.startCount == 0)
    }

    @Test func startAppliesSavedAppearanceAndStartsUpdaterOnce() {
        let preferences = MockPreferencesStore(values: ["appearance": "dark"])
        let appearance = MockAppearanceService()
        let updater = MockUpdaterService()
        let services = AppServices.mock(
            platform: PlatformServices.mock(updater: updater, preferences: preferences, appearance: appearance)
        )
        let model = AppModel(services: services)

        model.start()
        model.start()

        #expect(appearance.applied == [.dark])
        #expect(updater.startCount == 1)
    }

    @Test func subscriptionsPageReadsTheInjectedStoreOnlyWhenShown() throws {
        let subscription = Subscription(id: "a", name: "Tokyo", url: try #require(URL(string: "https://example.com/a")))
        let model = AppModel(services: .mock(subscriptionStore: MockSubscriptionStore(subscriptions: [subscription])))

        #expect(model.subscriptions.state == .idle)
        model.subscriptions.load()

        #expect(model.subscriptions.state == .loaded([subscription]))
    }

    @Test func subscriptionsPageUsesInjectedUpdaterAndPreferences() async throws {
        let preferences = MockPreferencesStore()
        let updater = MockSubscriptionUpdater()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                subscriptionStore: MockSubscriptionStore(),
                subscriptionUpdater: updater
            ))
        model.subscriptions.load()

        let error = await model.subscriptions.add(urlString: "https://example.com/sub", name: "Tokyo")

        #expect(error == nil)
        #expect(updater.calls.count == 1)
        #expect(!model.subscriptions.activeSubscriptionID.isEmpty)
        #expect(preferences[.activeSubscriptionID] == model.subscriptions.activeSubscriptionID)
    }
}
