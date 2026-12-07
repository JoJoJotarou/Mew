import Observation
import Platform
import SettingsFeature
import SubscriptionsFeature

/// Root of the model tree: owns shared app-wide models, builds per-window models on
/// demand, and runs one-shot startup side effects in `start()` after launch finishes.
@Observable
public final class AppModel {
    public let settings: SettingsModel
    public let subscriptions: SubscriptionsModel
    public var updater: any UpdaterService { services.platform.updater }

    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private var hasStarted = false

    public init(services: AppServices) {
        self.services = services
        settings = SettingsModel(platform: services.platform)
        subscriptions = SubscriptionsModel(
            store: services.subscriptionStore,
            updater: services.subscriptionUpdater,
            preferences: services.platform.preferences
        )
    }

    /// Runs post-launch side effects once (called from `AppDelegate.applicationDidFinishLaunching`).
    public func start() {
        guard !hasStarted else { return }
        hasStarted = true
        services.platform.appearance.apply(services.platform.preferences[.appearance])
        services.platform.updater.start()
    }
}
