import Foundation

/// Platform-level services shared across the app.
@MainActor
public struct PlatformServices {
    public let updater: any UpdaterService
    public let preferences: any PreferencesStore
    public let appearance: any AppearanceService
    public let launchAtLogin: any LaunchAtLoginService
    public let notifications: any NotificationService
    public let lifecycle: any SystemLifecycleMonitor
    public let clock: any Clock<Duration>
    public let now: @Sendable () -> Date
    public let networkDetector: any NetworkInterfaceDetector

    public init(
        updater: any UpdaterService,
        preferences: any PreferencesStore,
        appearance: any AppearanceService,
        launchAtLogin: any LaunchAtLoginService,
        notifications: any NotificationService,
        lifecycle: any SystemLifecycleMonitor,
        clock: any Clock<Duration>,
        now: @escaping @Sendable () -> Date,
        networkDetector: any NetworkInterfaceDetector
    ) {
        self.updater = updater
        self.preferences = preferences
        self.appearance = appearance
        self.launchAtLogin = launchAtLogin
        self.notifications = notifications
        self.lifecycle = lifecycle
        self.clock = clock
        self.now = now
        self.networkDetector = networkDetector
    }

    #if DEBUG
        public static func mock(
            updater: any UpdaterService = MockUpdaterService(),
            preferences: any PreferencesStore = MockPreferencesStore(),
            appearance: any AppearanceService = MockAppearanceService(),
            launchAtLogin: any LaunchAtLoginService = MockLaunchAtLoginService(),
            notifications: any NotificationService = MockNotificationService(),
            lifecycle: any SystemLifecycleMonitor = MockSystemLifecycleMonitor(),
            clock: any Clock<Duration> = MockClock(),
            now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) },
            networkDetector: any NetworkInterfaceDetector = MockNetworkInterfaceDetector()
        ) -> Self {
            Self(
                updater: updater,
                preferences: preferences,
                appearance: appearance,
                launchAtLogin: launchAtLogin,
                notifications: notifications,
                lifecycle: lifecycle,
                clock: clock,
                now: now,
                networkDetector: networkDetector
            )
        }
    #endif
}
