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
    public let systemSettings: any SystemSettingsMonitor
    public let clock: any Clock<Duration>
    public let now: @Sendable () -> Date
    public let tunVerifier: any TUNVerifying
    public let networkDetector: any NetworkInterfaceDetector

    public init(
        updater: any UpdaterService,
        preferences: any PreferencesStore,
        appearance: any AppearanceService,
        launchAtLogin: any LaunchAtLoginService,
        notifications: any NotificationService,
        lifecycle: any SystemLifecycleMonitor,
        systemSettings: any SystemSettingsMonitor,
        clock: any Clock<Duration>,
        now: @escaping @Sendable () -> Date,
        tunVerifier: any TUNVerifying,
        networkDetector: any NetworkInterfaceDetector
    ) {
        self.updater = updater
        self.preferences = preferences
        self.appearance = appearance
        self.launchAtLogin = launchAtLogin
        self.notifications = notifications
        self.lifecycle = lifecycle
        self.systemSettings = systemSettings
        self.clock = clock
        self.now = now
        self.tunVerifier = tunVerifier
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
            systemSettings: any SystemSettingsMonitor = MockSystemSettingsMonitor(),
            clock: any Clock<Duration> = MockClock(),
            now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) },
            tunVerifier: any TUNVerifying = MockTUNVerifier(),
            networkDetector: any NetworkInterfaceDetector = MockNetworkInterfaceDetector()
        ) -> Self {
            Self(
                updater: updater,
                preferences: preferences,
                appearance: appearance,
                launchAtLogin: launchAtLogin,
                notifications: notifications,
                lifecycle: lifecycle,
                systemSettings: systemSettings,
                clock: clock,
                now: now,
                tunVerifier: tunVerifier,
                networkDetector: networkDetector
            )
        }
    #endif
}
