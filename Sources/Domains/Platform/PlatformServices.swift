/// Platform-level services shared across the app.
@MainActor
public struct PlatformServices {
    public let updater: any UpdaterService
    public let preferences: any PreferencesStore
    public let appearance: any AppearanceService
    /// Where time comes from: the system clock in the app, a `MockClock` in tests.
    public let clock: any Clock<Duration>
    /// Where 本机 is on the hero's map.
    public let timeZones: any TimeZoneLocationService

    public init(
        updater: any UpdaterService,
        preferences: any PreferencesStore,
        appearance: any AppearanceService,
        clock: any Clock<Duration>,
        timeZones: any TimeZoneLocationService
    ) {
        self.updater = updater
        self.preferences = preferences
        self.appearance = appearance
        self.clock = clock
        self.timeZones = timeZones
    }

    #if DEBUG
        public static func mock(
            updater: any UpdaterService = MockUpdaterService(),
            preferences: any PreferencesStore = MockPreferencesStore(),
            appearance: any AppearanceService = MockAppearanceService(),
            clock: any Clock<Duration> = MockClock(),
            timeZones: any TimeZoneLocationService = MockTimeZoneLocationService()
        ) -> Self {
            Self(
                updater: updater, preferences: preferences, appearance: appearance, clock: clock,
                timeZones: timeZones)
        }
    #endif
}
