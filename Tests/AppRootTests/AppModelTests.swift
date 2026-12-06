import AppRoot
import Platform
import SettingsFeature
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

}
