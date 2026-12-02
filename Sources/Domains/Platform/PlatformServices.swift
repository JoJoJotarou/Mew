/// Platform-level services shared across the app.
@MainActor
public struct PlatformServices {
    public let updater: any UpdaterService
    public let preferences: any PreferencesStore
    public let appearance: any AppearanceService

    public init(
        updater: any UpdaterService,
        preferences: any PreferencesStore,
        appearance: any AppearanceService
    ) {
        self.updater = updater
        self.preferences = preferences
        self.appearance = appearance
    }

    #if DEBUG
        public static func mock(
            updater: any UpdaterService = MockUpdaterService(),
            preferences: any PreferencesStore = MockPreferencesStore(),
            appearance: any AppearanceService = MockAppearanceService()
        ) -> Self {
            Self(updater: updater, preferences: preferences, appearance: appearance)
        }
    #endif
}
