import MainWindowFeature
import MenuBarFeature
import Observation
import Platform
import ServiceManagement
import SettingsFeature

/// Root of the model tree: owns shared app-wide models and runs one-shot startup side
/// effects in `start()` after launch finishes.
@Observable
public final class AppModel {
    public let settings: SettingsModel
    public let menuBar: MenuBarModel
    public let mainWindow: MainWindowModel
    let windows = WindowCoordinator()

    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private var hasStarted = false

    public init(services: AppServices) {
        self.services = services
        settings = SettingsModel(platform: services.platform)
        menuBar = MenuBarModel(platform: services.platform)
        mainWindow = MainWindowModel(clock: services.platform.clock)
        // The TUN helper is approved in Login Items & Extensions.
        menuBar.openTunApproval = { SMAppService.openSystemSettingsLoginItems() }
    }

    /// Runs post-launch side effects once (called from `AppDelegate.applicationDidFinishLaunching`).
    public func start() {
        guard !hasStarted else { return }
        hasStarted = true
        services.platform.appearance.apply(services.platform.preferences[.appearance])
        services.platform.updater.start()
    }
}
