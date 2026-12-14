import AppKit
import MenuBarFeature
import Mihomo
import OSLog
import Observation
import Platform
import Profiles
import Runtime
import SettingsFeature
import SubscriptionsFeature
import os

/// Root of the model tree: owns shared app-wide models, builds per-window models on
/// demand, and runs one-shot startup side effects in `start()` after launch finishes.
@Observable
public final class AppModel {
    /// Demand consumer ID owned by `AppModel` so `TrafficLedger` records accurate daily, hourly,
    /// and per-exit byte totals continuously while the core runs (even when the panel is closed).
    public static let trafficLedgerStreamConsumerID = "appModel.trafficLedger"

    public let core: CoreController
    public let session: CoreSession
    public let trafficLedger: TrafficLedger
    public let takeover: TakeoverCoordinator
    public let settings: SettingsModel
    public let subscriptions: SubscriptionsModel
    public let menuBar: MenuBarModel
    public let windows = WindowCoordinator()
    public let notifications: AppNotificationCoordinator
    public var updater: any UpdaterService { services.platform.updater }
    public var isTakingOverTraffic: Bool { takeover.isTakingOverTraffic }
    @ObservationIgnored public var onLifecycleRefresh: (@MainActor (SystemLifecycleEvent) async -> Void)?

    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private let callbacks = CallbackBox()
    @ObservationIgnored private let lifecycleDebounce: Duration
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadPending = false
    @ObservationIgnored private var geoUpdateTask: Task<Result<Void, MihomoError>, Never>?
    @ObservationIgnored private let lifecycleTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    @ObservationIgnored private let lifecycleRefreshTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    @ObservationIgnored private let coreHealthCheckTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    @ObservationIgnored private var lifecycleRefreshGeneration: UInt64 = 0
    @ObservationIgnored private weak var attachedClientObject: AnyObject?

    public init(
        services: AppServices,
        clipboardText: @escaping @MainActor () -> String? = { NSPasteboard.general.string(forType: .string) },
        lifecycleDebounce: Duration = .milliseconds(250)
    ) {
        let core = CoreController(process: services.coreProcess)
        let preferences = services.platform.preferences
        let session = CoreSession(
            clock: services.platform.clock,
            loadSelections: { preferences[SelectionPreferences.key(for: $0)].groups },
            saveSelections: { id, groups in
                preferences[SelectionPreferences.key(for: id)] = SelectionPreferences(groups: groups)
            }
        )
        let trafficLedger = TrafficLedger(store: services.trafficLedgerStore, now: services.platform.now)
        let callbacks = self.callbacks
        self.services = services
        self.lifecycleDebounce = lifecycleDebounce
        self.core = core
        self.session = session
        self.trafficLedger = trafficLedger
        session.onTrafficSample = { [weak trafficLedger] sample in
            trafficLedger?.ingest(sample)
        }
        session.onConnectionSnapshot = { [weak trafficLedger] snapshot in
            trafficLedger?.ingest(snapshot)
        }
        let updater = services.platform.updater
        let tunHealth = TUNHealthCheck(core: core, verifier: services.platform.tunVerifier)
        let takeover = TakeoverCoordinator(
            helperClient: services.helperClient,
            systemProxyMonitor: services.systemProxyMonitor,
            systemSettingsMonitor: services.platform.systemSettings,
            verifyTUN: tunHealth.failure,
            preferences: preferences,
            clock: services.platform.clock,
            coreState: { [weak core] in core?.state ?? .stopped },
            reloadCoreWithTUN: { tun, allowSwitch in
                await callbacks.applyCoreWithTUN?(tun, allowSwitch)
            }
        )
        self.takeover = takeover
        self.settings = SettingsModel(
            platform: services.platform,
            coreState: { [weak core] in core?.state ?? .stopped },
            geoUpdatedAt: {
                [services.geoUpdatedAt(), callbacks.lastManualGeoUpdatedAt, callbacks.menuBarGeoUpdatedAt?()]
                    .compactMap { $0 }
                    .max()
            },
            onApplyPorts: { _, _ in callbacks.reload?() },
            onRestartCore: { callbacks.reload?() },
            onOpenLogsFolder: services.openLogsFolder,
            onUpdateGeoData: {
                await callbacks.updateGeoData?() ?? .failure(.unreachable(""))
            },
            onBypassConfigChanged: {
                callbacks.bypassConfigChanged?()
            }
        )
        let subscriptionsModel = SubscriptionsModel(
            store: services.subscriptionStore,
            updater: services.subscriptionUpdater,
            preferences: services.platform.preferences,
            onActiveSubscriptionDidChange: { callbacks.reload?() }
        )
        self.subscriptions = subscriptionsModel
        core.onRunningModeChanged = { mode in
            preferences[.outboundMode] = mode.rawValue
        }
        let menuBar = MenuBarModel(
            session: session,
            trafficLedger: trafficLedger,
            preferences: preferences,
            coreState: { [weak core] in core?.state ?? .stopped },
            coreClient: { [weak core] in core?.client },
            outboundMode: {
                Self.savedOutboundMode(from: preferences)
            },
            subscriptions: { [weak subscriptionsModel] in
                guard let subscriptionsModel else { return [] }
                if case .loaded(let list) = subscriptionsModel.state { return list }
                return []
            },
            subscriptionsLoadError: { [weak subscriptionsModel] in
                subscriptionsModel?.loadErrorMessage
            },
            activeSubscriptionID: { [weak subscriptionsModel] in
                guard let subscriptionsModel else { return nil }
                let id = subscriptionsModel.activeSubscriptionID
                return id.isEmpty ? nil : id
            },
            updatingSubscriptionIDs: { [weak subscriptionsModel] in
                subscriptionsModel?.updatingIDs ?? []
            },
            isUpdatingAllSubscriptions: { [weak subscriptionsModel] in
                subscriptionsModel?.isUpdatingAll ?? false
            },
            configuredMixedPort: {
                UInt16(exactly: preferences[.mixedPort]) ?? 7890
            },
            availableUpdateVersion: { [weak updater] in
                updater?.availableUpdateVersion
            },
            canCheckForUpdates: { [weak updater] in
                updater?.canCheckForUpdates ?? false
            },
            geoUpdatedAt: {
                [services.geoUpdatedAt(), callbacks.lastManualGeoUpdatedAt]
                    .compactMap { $0 }
                    .max()
            },
            isSystemProxyOn: { [weak takeover] in
                takeover?.isSystemProxyActive ?? false
            },
            isSystemProxyBusy: { [weak takeover] in
                takeover?.isSystemProxyBusy ?? false
            },
            isTUNOn: { [weak takeover] in
                takeover?.isTUNActive ?? false
            },
            isTUNBusy: { [weak takeover] in
                takeover?.isTUNBusy ?? false
            },
            takeoverNotice: { [weak takeover] in
                takeover?.notice
            },
            copyToPasteboard: services.copyToPasteboard,
            clock: services.platform.clock,
            now: services.platform.now,
            clipboardText: clipboardText,
            onToggleSystemProxy: { [weak takeover] enabled in
                await takeover?.setSystemProxyEnabled(enabled)
            },
            onToggleTUN: { [weak takeover] enabled in
                await takeover?.setTUNEnabled(enabled)
            },
            onOpenLoginItemsSettings: { [weak takeover] in
                await takeover?.openLoginItemsSettings()
            },
            onDismissTakeoverNotice: { [weak takeover] in
                takeover?.dismissNotice()
            },
            onSelectMode: { mode in
                await callbacks.selectMode?(mode)
            },
            onSelectSubscription: { [weak subscriptionsModel] id in
                subscriptionsModel?.selectActive(id: id)
            },
            onUpdateSubscription: { [weak subscriptionsModel] id in
                await subscriptionsModel?.update(id: id)
            },
            onUpdateAllSubscriptions: { [weak subscriptionsModel] in
                await subscriptionsModel?.updateAll()
            },
            onImportSubscriptionFromClipboard: { [weak subscriptionsModel] rawText in
                guard let subscriptionsModel else { return nil }
                switch subscriptionsModel.importFromClipboard(rawText) {
                case .valid(let url):
                    return await subscriptionsModel.add(urlString: url.absoluteString, name: "")
                case .invalid(let message):
                    return message
                }
            },
            onRestartCore: {
                callbacks.reload?()
            },
            onCheckForUpdates: { [weak updater] in
                updater?.checkForUpdates()
            },
            onOpenLogsFolder: services.openLogsFolder
        )
        self.menuBar = menuBar
        self.notifications = AppNotificationCoordinator(
            notifications: services.platform.notifications,
            preferences: preferences,
            now: services.platform.now,
            coreState: { [weak core] in core?.state ?? .stopped },
            hasSubscriptionLoadError: { [weak subscriptionsModel] in
                subscriptionsModel?.loadErrorMessage != nil
            },
            activeSubscription: { [weak subscriptionsModel] in
                guard let subscriptionsModel,
                    case .loaded(let list) = subscriptionsModel.state
                else { return nil }
                let activeID = subscriptionsModel.activeSubscriptionID
                guard !activeID.isEmpty else { return nil }
                return list.first { $0.id == activeID }
            },
            externalSystemProxyDisableCount: { [weak takeover] in
                takeover?.externalSystemProxyDisableCount ?? 0
            },
            isPanelOpen: { [weak menuBar] in menuBar?.isPanelOpen ?? false }
        )
        let menuBarModel = self.menuBar
        callbacks.reload = { [weak self] in
            self?.scheduleCoreReload()
        }
        callbacks.applyCoreWithTUN = { [weak self] tun, allowSwitch in
            await self?.applyCore(tun: tun, allowTUNSwitch: allowSwitch)
        }
        callbacks.bypassConfigChanged = { [weak self] in
            self?.takeover.scheduleBypassConfigChanged()
        }
        callbacks.selectMode = { [weak self] mode in
            await self?.setOutboundMode(mode)
        }
        callbacks.menuBarGeoUpdatedAt = { [weak menuBarModel] in
            menuBarModel?.geoUpdatedAt
        }
        callbacks.updateGeoData = { [weak self] in
            await self?.updateGeoData() ?? .failure(.unreachable(""))
        }
        menuBarModel.onUpdateGeoData = { [weak self] () async throws(MihomoError) in
            guard let self else { throw .cancelled }
            switch await self.runCoalescedGeoUpdate() {
            case .success:
                return
            case .failure(let error):
                throw error
            }
        }
        observeCoreSession()
        observeSessionHealth()
        observeGeoUpdates()
    }

    deinit {
        lifecycleTask.withLock { $0 }?.cancel()
        lifecycleRefreshTask.withLock { $0 }?.cancel()
        coreHealthCheckTask.withLock { $0 }?.cancel()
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
        guard !hasStarted, !isStopping else { return }
        hasStarted = true
        trafficLedger.start()
        services.platform.appearance.apply(services.platform.preferences[.appearance])
        services.platform.updater.start()
        notifications.start()
        subscriptions.load()
        startLifecycleMonitor()
        takeover.startMonitoring()
        scheduleInitialStartup()
    }

    private func scheduleInitialStartup() {
        guard !isStopping else { return }
        reloadTask = Task { @MainActor [weak self] in
            await self?.takeover.restoreOnStartup()
            await self?.drainPendingReloads()
        }
    }

    /// Finish an in-flight DNS/core transition before applying the latest saved configuration.
    public func scheduleCoreReload() {
        guard !isStopping else { return }
        reloadPending = true
        guard reloadTask == nil else { return }
        reloadTask = Task { @MainActor [weak self] in
            await self?.drainPendingReloads()
        }
    }

    private func drainPendingReloads() async {
        defer { reloadTask = nil }
        while reloadPending, !isStopping, !Task.isCancelled {
            reloadPending = false
            await reloadCore()
        }
    }

    /// Reads current ports, mode, and active subscription from preferences and store, then
    /// applies them to `core` (preserving active TUN if enabled) and updates active takeover state
    /// inside `TakeoverCoordinator`'s serialized queue.
    public func reloadCore() async {
        guard !Task.isCancelled, !isStopping else { return }
        await takeover.performCoreReload { tun in
            await self.applyCore(tun: tun)
        }
    }

    private func applyCore(tun: TUNSettings?, allowTUNSwitch: Bool = false) async {
        let mixedPort = UInt16(exactly: services.platform.preferences[.mixedPort]) ?? 0
        let rawControllerPort = services.platform.preferences[.controllerPort]
        let controllerPort: UInt16? = rawControllerPort == 0 ? nil : (UInt16(exactly: rawControllerPort) ?? 0)
        let coreSettings = CoreSettings(
            mixedPort: mixedPort,
            controllerPort: controllerPort,
            mode: Self.savedOutboundMode(from: services.platform.preferences),
            tun: tun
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
                syncCoreSession()
                return
            }
        }

        guard !Task.isCancelled else { return }
        await core.apply(profile: profile, settings: coreSettings, allowTUNSwitch: allowTUNSwitch)
        syncCoreSession()
        await session.waitForInitialSelectionRestore()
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

    /// Updates GEO databases via the running core client, coalescing concurrent requests
    /// across Settings and the menu bar flyout and sharing the resulting timestamp.
    public func updateGeoData() async -> Result<Void, GeoUpdateError> {
        switch await runCoalescedGeoUpdate() {
        case .success:
            return .success(())
        case .failure(let error):
            return .failure(Self.geoUpdateError(from: error))
        }
    }

    private func runCoalescedGeoUpdate() async -> Result<Void, MihomoError> {
        if let existing = geoUpdateTask {
            return await existing.value
        }
        guard !isStopping, case .running = core.state, let client = core.client else {
            return .failure(.unreachable(""))
        }
        let task = Task<Result<Void, MihomoError>, Never> { @MainActor [weak self] in
            guard let self else { return .failure(.cancelled) }
            defer { self.geoUpdateTask = nil }
            do throws(MihomoError) {
                try await client.updateGeoData()
            } catch .cancelled {
                return .failure(.cancelled)
            } catch {
                Log.app.error("updating GEO database failed: \(String(describing: error), privacy: .private)")
                return .failure(error)
            }
            guard !self.isStopping, !Task.isCancelled else {
                return .failure(.cancelled)
            }
            self.callbacks.lastManualGeoUpdatedAt = self.services.platform.now()
            self.settings.refreshGeoUpdatedAt()
            self.menuBar.refreshGeoUpdatedAt()
            return .success(())
        }
        geoUpdateTask = task
        return await task.value
    }

    /// Cancels any scheduled core reload or GEO update, stops lifecycle observation, tears down
    /// active DNS and System Proxy takeover BEFORE stopping core (Q10 = A), detaches `CoreSession`,
    /// and stops the running core cleanly.
    public func stop() async {
        isStopping = true
        notifications.stop()
        takeover.beginStopping()
        let currentLifecycleTask = lifecycleTask.withLock { state -> Task<Void, Never>? in
            let task = state
            state = nil
            return task
        }
        currentLifecycleTask?.cancel()

        lifecycleRefreshGeneration &+= 1
        let currentLifecycleRefreshTask = lifecycleRefreshTask.withLock { state -> Task<Void, Never>? in
            let task = state
            state = nil
            return task
        }
        currentLifecycleRefreshTask?.cancel()
        let currentHealthCheckTask = coreHealthCheckTask.withLock { state -> Task<Void, Never>? in
            let task = state
            state = nil
            return task
        }
        currentHealthCheckTask?.cancel()
        reloadPending = false
        let task = reloadTask
        reloadTask = nil
        task?.cancel()

        await currentLifecycleTask?.value
        await currentLifecycleRefreshTask?.value
        await currentHealthCheckTask?.value
        await task?.value
        let geoTask = geoUpdateTask
        geoUpdateTask = nil
        geoTask?.cancel()
        _ = await geoTask?.value
        settings.cancelGeoUpdate()
        menuBar.cancelGeoUpdate()

        await takeover.teardownOnQuit()

        attachedClientObject = nil
        session.clearDemands(for: Self.trafficLedgerStreamConsumerID)
        session.clearDemands(for: MenuBarModel.heroStreamConsumerID)
        session.detach()
        trafficLedger.resetSessionBaseline()
        trafficLedger.flushIfNeeded()
        await core.stop()
    }

    private func startLifecycleMonitor() {
        let events = services.platform.lifecycle.events
        let task = Task { @MainActor [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled, !self.isStopping else { break }
                self.handleLifecycleEvent(event)
            }
        }
        let previous = lifecycleTask.withLock { current -> Task<Void, Never>? in
            let prev = current
            current = task
            return prev
        }
        previous?.cancel()
    }

    private func handleLifecycleEvent(_ event: SystemLifecycleEvent) {
        switch event {
        case .willSleep:
            Log.app.debug("system will sleep")
        case .didWake, .networkChanged(isSatisfied: true):
            scheduleLifecycleRefresh(for: event)
        case .networkChanged(isSatisfied: false):
            Log.app.debug("network path unsatisfied")
        }
    }

    private func scheduleLifecycleRefresh(for event: SystemLifecycleEvent) {
        guard !isStopping else { return }
        lifecycleRefreshGeneration &+= 1
        let myGeneration = lifecycleRefreshGeneration
        let debounce = lifecycleDebounce
        let clock = services.platform.clock

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.lifecycleRefreshGeneration == myGeneration {
                    self.lifecycleRefreshTask.withLock { $0 = nil }
                }
            }
            if debounce > .zero {
                do {
                    try await clock.sleep(for: debounce)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, !self.isStopping, self.lifecycleRefreshGeneration == myGeneration else {
                return
            }
            await self.performLifecycleRefresh(for: event)
        }
        let previous = lifecycleRefreshTask.withLock { current -> Task<Void, Never>? in
            let prev = current
            current = task
            return prev
        }
        previous?.cancel()
    }

    private func performLifecycleRefresh(for event: SystemLifecycleEvent) async {
        guard !Task.isCancelled, !isStopping else { return }
        if case .running = core.state, let client = core.client {
            do throws(MihomoError) {
                _ = try await client.configs()
            } catch .cancelled {
                return
            } catch .unreachable(let detail) {
                guard !Task.isCancelled, !isStopping, case .running = core.state else { return }
                Log.app.error(
                    "core health check failed after lifecycle refresh: \(detail, privacy: .public)"
                )
                await handleUnexpectedCoreUnreachable(detail: detail)
                await onLifecycleRefresh?(event)
                return
            } catch {
                // Non-unreachable errors still attempt stream reconnect below.
            }
        }
        guard !Task.isCancelled, !isStopping else { return }
        if session.isAttached, case .running = core.state {
            session.reconnectStreams()
        }
        await takeover.recheckExternalSystemProxyState()
        await takeover.recheckTUN()
        await onLifecycleRefresh?(event)
    }

    private func observeSessionHealth() {
        withObservationTracking {
            let health = session.streamHealth
            if !isStopping, case .failed(.unreachable) = health, case .running = core.state {
                scheduleCoreLivenessVerification()
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopping else { return }
                self.observeSessionHealth()
            }
        }
    }

    private func scheduleCoreLivenessVerification() {
        guard !isStopping, case .running = core.state, let client = core.client else { return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.coreHealthCheckTask.withLock { $0 = nil } }
            do throws(MihomoError) {
                _ = try await client.configs()
            } catch .unreachable(let detail) {
                guard !Task.isCancelled, !self.isStopping, case .running = self.core.state else { return }
                Log.app.error(
                    "core liveness check failed after persistent stream failure: \(detail, privacy: .public)"
                )
                await self.handleUnexpectedCoreUnreachable(detail: detail)
            } catch {
                // Core still reachable or task cancelled.
            }
        }
        let previous = coreHealthCheckTask.withLock { current -> Task<Void, Never>? in
            let prev = current
            current = task
            return prev
        }
        previous?.cancel()
    }

    private func handleUnexpectedCoreUnreachable(detail: String) async {
        guard !isStopping, case .running = core.state else { return }
        let message = detail.isEmpty ? "Core process became unreachable" : detail
        await core.fail(with: .verificationFailed(message))
        syncCoreSession()
        guard !isStopping else { return }
        await takeover.handleUnexpectedCoreFailure()
    }

    private func observeCoreSession() {
        withObservationTracking {
            syncCoreSession()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeCoreSession()
            }
        }
    }

    private func observeGeoUpdates() {
        withObservationTracking {
            _ = menuBar.geoUpdatedAt
            _ = core.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopping else { return }
                self.settings.refreshGeoUpdatedAt()
                self.observeGeoUpdates()
            }
        }
    }

    private func syncCoreSession() {
        let state = core.state
        let client = core.client
        guard !isStopping, case .running = state, let client else {
            attachedClientObject = nil
            session.clearDemands(for: Self.trafficLedgerStreamConsumerID)
            if session.isAttached {
                session.detach()
                trafficLedger.resetSessionBaseline()
                trafficLedger.flushIfNeeded()
            }
            if !isStopping, case .stopped = state, takeover.needsCoreStopReconciliation {
                takeover.scheduleCoreFailureReconciliation()
            } else if !isStopping, case .failed = state, takeover.needsCoreStopReconciliation {
                takeover.scheduleCoreFailureReconciliation()
            }
            return
        }

        let isClassClient = type(of: client) is AnyClass
        let clientObject = isClassClient ? (client as AnyObject) : nil
        let isNewClient = isClassClient && clientObject !== attachedClientObject
        if !session.isAttached || isNewClient {
            attachedClientObject = clientObject
            trafficLedger.resetSessionBaseline()
            let subscriptionID: String?
            if case .running(let info) = state, case .subscription(let id, _) = info.profile {
                subscriptionID = id
            } else {
                subscriptionID = nil
            }
            session.attach(client: client, streams: core.streams, subscriptionID: subscriptionID)
        }
        session.setDemands([.traffic, .connections], for: Self.trafficLedgerStreamConsumerID)
    }

    private static func savedOutboundMode(from preferences: any PreferencesStore) -> ProxyMode {
        ProxyMode(rawValue: preferences[.outboundMode].lowercased()) ?? .rule
    }

    private static func geoUpdateError(from error: MihomoError) -> GeoUpdateError {
        switch error {
        case .unreachable(let detail): .unreachable(detail)
        case .timedOut: .timedOut
        case .cancelled: .cancelled
        case .unauthorized: .unauthorized
        case .rejected(let status, let message): .rejected(status: status, message: message)
        case .malformed(_, let problem): .malformed(problem)
        }
    }
}

@MainActor
private final class CallbackBox {
    var reload: (@MainActor () -> Void)?
    var applyCoreWithTUN: (@MainActor (TUNSettings?, Bool) async -> Void)?
    var bypassConfigChanged: (@MainActor () -> Void)?
    var selectMode: (@MainActor (ProxyMode) async -> Void)?
    var updateGeoData: (@MainActor () async -> Result<Void, GeoUpdateError>)?
    var lastManualGeoUpdatedAt: Date?
    var menuBarGeoUpdatedAt: (@MainActor () -> Date?)?
}

private struct SelectionPreferences: CodablePreferenceValue {
    let groups: [String: ProxySelection]

    static func key(for id: String) -> PreferenceKey<Self> {
        PreferenceKey("selections.\(id)", default: Self(groups: [:]))
    }
}
