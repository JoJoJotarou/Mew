import Foundation

/// Platform-level services shared across the app.
@MainActor
public struct PlatformServices {
    public let updater: any UpdaterService
    public let preferences: any PreferencesStore
    public let appearance: any AppearanceService
    public let clock: any Clock<Duration>
    public let now: @Sendable () -> Date

    public init(
        updater: any UpdaterService,
        preferences: any PreferencesStore,
        appearance: any AppearanceService,
        clock: any Clock<Duration>,
        now: @escaping @Sendable () -> Date
    ) {
        self.updater = updater
        self.preferences = preferences
        self.appearance = appearance
        self.clock = clock
        self.now = now
    }

    #if DEBUG
        public static func mock(
            updater: any UpdaterService = MockUpdaterService(),
            preferences: any PreferencesStore = MockPreferencesStore(),
            appearance: any AppearanceService = MockAppearanceService(),
            clock: any Clock<Duration> = MockClock(),
            now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }
        ) -> Self {
            Self(updater: updater, preferences: preferences, appearance: appearance, clock: clock, now: now)
        }
    #endif
}
