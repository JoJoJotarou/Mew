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
    public let settings: SettingsModel
    public let subscriptions: SubscriptionsModel
    public let menuBar: MenuBarModel
    public let windows = WindowCoordinator()
    public let notifications: AppNotificationCoordinator
    public var updater: any UpdaterService { services.platform.updater }
    @ObservationIgnored public var onLifecycleRefresh: (@MainActor (SystemLifecycleEvent) async -> Void)?

    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private let callbacks = CallbackBox()
    @ObservationIgnored private let lifecycleDebounce: Duration
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadGeneration: UInt64 = 0
    @ObservationIgnored private var geoUpdateTask: Task<Result<Void, MihomoError>, Never>?
    @ObservationIgnored private let lifecycleTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    @ObservationIgnored private let lifecycleRefreshTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    @ObservationIgnored private var lifecycleRefreshGeneration: UInt64 = 0
    @ObservationIgnored private weak var attachedClientObject: AnyObject?

    public init(
        services: AppServices,
        clipboardText: @escaping @MainActor () -> String? = { NSPasteboard.general.string(forType: .string) },
        lifecycleDebounce: Duration = .milliseconds(250)
    ) {
        let core = CoreController(process: services.coreProcess)
        let session = CoreSession(clock: services.platform.clock)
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
            }
        )
        let subscriptionsModel = SubscriptionsModel(
            store: services.subscriptionStore,
            updater: services.subscriptionUpdater,
            preferences: services.platform.preferences,
            onActiveSubscriptionDidChange: { callbacks.reload?() }
        )
        self.subscriptions = subscriptionsModel
        let preferences = services.platform.preferences
        let updater = services.platform.updater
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
            copyToPasteboard: services.copyToPasteboard,
            clock: services.platform.clock,
            now: services.platform.now,
            clipboardText: clipboardText,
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
            isPanelOpen: { [weak menuBar] in menuBar?.isPanelOpen ?? false }
        )
        let menuBarModel = self.menuBar
        callbacks.reload = { [weak self] in
            self?.scheduleCoreReload()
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
        observeGeoUpdates()
    }

    deinit {
        lifecycleTask.withLock { $0 }?.cancel()
        lifecycleRefreshTask.withLock { $0 }?.cancel()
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
                syncCoreSession()
                return
            }
        }

        guard !Task.isCancelled else { return }
        trafficLedger.resetSessionBaseline()
        await core.apply(profile: profile, settings: coreSettings)
        syncCoreSession()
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

    /// Cancels any scheduled core reload or GEO update, stops lifecycle observation, detaches
    /// `CoreSession`, and stops the running core cleanly.
    public func stop() async {
        isStopping = true
        notifications.stop()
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
        reloadGeneration &+= 1
        let task = reloadTask
        reloadTask = nil
        task?.cancel()

        await currentLifecycleTask?.value
        await currentLifecycleRefreshTask?.value
        await task?.value
        let geoTask = geoUpdateTask
        geoUpdateTask = nil
        geoTask?.cancel()
        _ = await geoTask?.value
        settings.cancelGeoUpdate()
        menuBar.cancelGeoUpdate()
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
        if session.isAttached, case .running = core.state {
            session.reconnectStreams()
        }
        await onLifecycleRefresh?(event)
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
            return
        }

        let isClassClient = type(of: client) is AnyClass
        let clientObject = isClassClient ? (client as AnyObject) : nil
        let isNewClient = isClassClient && clientObject !== attachedClientObject
        if !session.isAttached || isNewClient {
            attachedClientObject = clientObject
            trafficLedger.resetSessionBaseline()
            session.attach(client: client, streams: core.streams)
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
    var selectMode: (@MainActor (ProxyMode) async -> Void)?
    var updateGeoData: (@MainActor () async -> Result<Void, GeoUpdateError>)?
    var lastManualGeoUpdatedAt: Date?
    var menuBarGeoUpdatedAt: (@MainActor () -> Date?)?
}
