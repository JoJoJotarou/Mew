import MenuBarFeature
import Mihomo
import OSLog
import Observation
import Platform
import Profiles
import Runtime
import SettingsFeature
import SubscriptionsFeature

/// Root of the model tree: owns shared app-wide models, builds per-window models on
/// demand, and runs one-shot startup side effects in `start()` after launch finishes.
@Observable
public final class AppModel {
    public let core: CoreController
    public let settings: SettingsModel
    public let subscriptions: SubscriptionsModel
    public let menuBar: MenuBarModel
    public let windows = WindowCoordinator()
    public var updater: any UpdaterService { services.platform.updater }

    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadGeneration: UInt64 = 0

    public init(services: AppServices) {
        let core = CoreController(process: services.coreProcess)
        let callbacks = CallbackBox()
        self.services = services
        self.core = core
        self.settings = SettingsModel(
            platform: services.platform,
            coreState: { [weak core] in core?.state ?? .stopped },
            onApplyPorts: { _, _ in callbacks.reload?() },
            onRestartCore: { callbacks.reload?() },
            onOpenLogsFolder: services.openLogsFolder
        )
        self.subscriptions = SubscriptionsModel(
            store: services.subscriptionStore,
            updater: services.subscriptionUpdater,
            preferences: services.platform.preferences,
            onActiveSubscriptionDidChange: { callbacks.reload?() }
        )
        let preferences = services.platform.preferences
        core.onRunningModeChanged = { mode in
            preferences[.outboundMode] = mode.rawValue
        }
        self.menuBar = MenuBarModel(
            coreState: { [weak core] in core?.state ?? .stopped },
            outboundMode: {
                Self.savedOutboundMode(from: preferences)
            },
            onSelectMode: { mode in
                await callbacks.selectMode?(mode)
            }
        )
        callbacks.reload = { [weak self] in
            self?.scheduleCoreReload()
        }
        callbacks.selectMode = { [weak self] mode in
            await self?.setOutboundMode(mode)
        }
    }

    /// Registers window-opening actions from the SwiftUI `App` scene before any window or panel appears.
    public func registerWindowActions(
        openMainWindow: @escaping @MainActor () -> Void,
        openSettings: @escaping @MainActor () -> Void
    ) {
        menuBar.onOpenMainWindow = openMainWindow
        menuBar.onOpenSettings = openSettings
    }

    /// Runs post-launch side effects once (called from `AppDelegate.applicationDidFinishLaunching`).
    public func start() {
        guard !hasStarted else { return }
        hasStarted = true
        services.platform.appearance.apply(services.platform.preferences[.appearance])
        services.platform.updater.start()
        scheduleCoreReload()
    }

    /// Cancels any pending core reload and starts a fresh reload from saved preferences and store.
    public func scheduleCoreReload() {
        guard !isStopping else { return }
        reloadGeneration &+= 1
        let myGeneration = reloadGeneration
        reloadTask?.cancel()
        reloadTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.reloadGeneration == myGeneration {
                    self.reloadTask = nil
                }
            }
            await self?.reloadCore()
        }
    }

    /// Reads current ports, mode, and active subscription from preferences and store, then
    /// applies them to `core` (or transitions `core` to `.failed(.profileReadFailed(_))` on read failure).
    public func reloadCore() async {
        let mixedPort = UInt16(exactly: services.platform.preferences[.mixedPort]) ?? 0
        let controllerPort = UInt16(exactly: services.platform.preferences[.controllerPort]) ?? 0
        let coreSettings = CoreSettings(
            mixedPort: mixedPort,
            controllerPort: controllerPort,
            mode: Self.savedOutboundMode(from: services.platform.preferences)
        )

        let activeID = services.platform.preferences[.activeSubscriptionID]
        let profile: CoreProfile
        if activeID.isEmpty {
            profile = .standby
        } else {
            do throws(ProfileStoreError) {
                let subscriptions = try services.subscriptionStore.loadSubscriptions()
                if let active = subscriptions.first(where: { $0.id == activeID }) {
                    let rawYAML = try services.subscriptionStore.subscriptionText(id: activeID)
                    profile = .subscription(id: active.id, name: active.name, rawYAML: rawYAML)
                } else {
                    services.platform.preferences[.activeSubscriptionID] = ""
                    profile = .standby
                }
            } catch {
                Log.app.error("reading active subscription failed: \(String(describing: error), privacy: .private)")
                guard !Task.isCancelled else { return }
                await core.fail(with: .profileReadFailed(error))
                return
            }
        }

        guard !Task.isCancelled else { return }
        await core.apply(profile: profile, settings: coreSettings)
    }

    /// Switches the running core's outbound mode via `PATCH /configs`; persistence is
    /// synchronized immediately via `core.onRunningModeChanged` when the core's mode updates.
    public func setOutboundMode(_ mode: ProxyMode) async {
        guard !isStopping else { return }
        do throws(MihomoError) {
            try await core.setMode(mode)
        } catch .cancelled {
            return
        } catch {
            Log.app.error("switching outbound mode failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Cancels any scheduled core reload and stops the running core cleanly.
    public func stop() async {
        isStopping = true
        reloadGeneration &+= 1
        let task = reloadTask
        reloadTask = nil
        task?.cancel()
        await task?.value
        await core.stop()
    }

    private static func savedOutboundMode(from preferences: any PreferencesStore) -> ProxyMode {
        ProxyMode(rawValue: preferences[.outboundMode].lowercased()) ?? .rule
    }
}

@MainActor
private final class CallbackBox {
    var reload: (@MainActor () -> Void)?
    var selectMode: (@MainActor (ProxyMode) async -> Void)?
}
