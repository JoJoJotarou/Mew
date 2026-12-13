import Foundation
import MenuBarFeature
import OSLog
import Observation
import Platform
import Profiles
import Runtime
import os

/// Coordinates System Proxy and TUN Mode traffic takeover, helper approval gating,
/// external system-proxy modification detection, bypass/port re-apply, Q9 startup restore,
/// and Q10 quit teardown.
@MainActor
@Observable
public final class TakeoverCoordinator {
    public static let loopbackHost = "127.0.0.1"
    public static let tunDNSServerAddress = "198.18.0.2"

    public private(set) var isSystemProxyActive = false
    public private(set) var isSystemProxyBusy = false
    public private(set) var isTUNActive = false
    public private(set) var isTUNBusy = false
    public private(set) var notice: TakeoverNotice?
    public private(set) var activeSystemProxyPort: UInt16?
    public private(set) var externalSystemProxyDisableCount: UInt64 = 0

    /// Whether Mew is actively taking over system traffic via System Proxy or TUN Mode.
    public var isTakingOverTraffic: Bool {
        isSystemProxyActive || isTUNActive
    }

    /// Whether any takeover state or session mutation still needs cleanup if the core stops or fails.
    public var needsCoreStopReconciliation: Bool {
        isTUNActive || isDNSPublished || dnsMutatedInSession || isSystemProxyActive || systemProxyMutatedInSession
    }

    /// Active TUN settings to preserve across unrelated core reloads (port/subscription/restart).
    public var activeTUNSettings: TUNSettings? {
        isTUNActive ? currentTUNSettings(enabled: true) : nil
    }

    @ObservationIgnored private let helperClient: any HelperClient
    @ObservationIgnored private let systemProxyMonitor: any SystemProxyMonitor
    @ObservationIgnored private let preferences: any PreferencesStore
    @ObservationIgnored private let coreStateProvider: @MainActor () -> CoreState
    @ObservationIgnored private let reloadCoreWithTUN: @MainActor (TUNSettings?) async -> Void

    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var isDNSPublished = false
    @ObservationIgnored private var dnsMutatedInSession = false
    @ObservationIgnored private var systemProxyMutatedInSession = false
    @ObservationIgnored private var isSystemProxyTransitioning = false
    @ObservationIgnored private var isMutating = false
    @ObservationIgnored private var mutationWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let monitorTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    @ObservationIgnored private let backgroundTasks = OSAllocatedUnfairLock<[UUID: Task<Void, Never>]>(initialState: [:]
    )

    public init(
        helperClient: any HelperClient,
        systemProxyMonitor: any SystemProxyMonitor,
        preferences: any PreferencesStore,
        coreState: @escaping @MainActor () -> CoreState,
        reloadCoreWithTUN: @escaping @MainActor (TUNSettings?) async -> Void
    ) {
        self.helperClient = helperClient
        self.systemProxyMonitor = systemProxyMonitor
        self.preferences = preferences
        self.coreStateProvider = coreState
        self.reloadCoreWithTUN = reloadCoreWithTUN
    }

    deinit {
        monitorTask.withLock { $0 }?.cancel()
        let tasks = backgroundTasks.withLock { Array($0.values) }
        for task in tasks {
            task.cancel()
        }
    }

    /// Starts observing read-only external changes to macOS global system proxy state.
    public func startMonitoring() {
        guard !isStopping else { return }
        let changes = systemProxyMonitor.changes
        let task = Task { @MainActor [weak self] in
            for await snapshot in changes {
                guard let self, !Task.isCancelled, !self.isStopping else { break }
                await self.handleExternalProxySnapshot(snapshot, treatNilAsMismatch: false)
            }
        }
        let previous = monitorTask.withLock { current -> Task<Void, Never>? in
            let prev = current
            current = task
            return prev
        }
        previous?.cancel()
    }

    /// Re-reads the current macOS system proxy snapshot (called after sleep/wake or network changes).
    public func recheckExternalSystemProxyState() async {
        guard !isStopping else { return }
        let snapshot = systemProxyMonitor.currentSnapshot()
        await handleExternalProxySnapshot(snapshot, treatNilAsMismatch: false)
    }

    /// Restores persisted System Proxy / TUN takeover state on startup (Q9 = A) without ever
    /// calling `register()` or opening System Settings automatically.
    public func restoreOnStartup() async {
        await performSerialized {
            guard !Task.isCancelled, !self.isStopping else { return }
            let wantProxy = self.preferences[.systemProxyEnabled]
            let wantTUN = self.preferences[.tunEnabled]

            guard wantProxy || wantTUN else {
                await self.reloadCoreWithTUN(nil)
                return
            }

            let status = await self.helperClient.registrationStatus()
            Log.app.info(
                "startup helper registrationStatus: \(String(describing: status), privacy: .public)"
            )
            guard !Task.isCancelled, !self.isStopping else { return }
            guard status == .enabled else {
                switch status {
                case .requiresApproval:
                    self.notice = .requiresHelperApproval
                case .notRegistered, .notFound:
                    self.notice = .helperUnavailable
                case .enabled:
                    break
                }
                await self.reloadCoreWithTUN(nil)
                return
            }

            do throws(HelperClientError) {
                _ = try await self.helperClient.ping()
            } catch {
                Log.app.warning(
                    "startup helper ping failed: \(Self.logDescription(error), privacy: .public)"
                )
                guard !Task.isCancelled, !self.isStopping else { return }
                self.notice = .helperUnavailable
                await self.reloadCoreWithTUN(nil)
                return
            }
            guard !Task.isCancelled, !self.isStopping else { return }

            if wantTUN {
                self.isTUNBusy = true
                defer { self.isTUNBusy = false }
                let tunSettings = self.currentTUNSettings(enabled: true)
                await self.reloadCoreWithTUN(tunSettings)
                guard !Task.isCancelled, !self.isStopping else { return }

                if case .running(let info) = self.coreStateProvider(), info.tunEnabled {
                    self.dnsMutatedInSession = true
                    do throws(HelperClientError) {
                        try await self.helperClient.publishDNS(serverAddresses: [Self.tunDNSServerAddress])
                        self.isDNSPublished = true
                        self.isTUNActive = true
                    } catch {
                        Log.app.error(
                            "startup publishDNS failed: \(Self.logDescription(error), privacy: .public); rolling back TUN"
                        )
                        await self.clearDNSBestEffort(context: "startup rollback")
                        self.isDNSPublished = false
                        self.isTUNActive = false
                        guard !Task.isCancelled, !self.isStopping else { return }
                        await self.reloadCoreWithTUN(nil)
                        guard !Task.isCancelled, !self.isStopping else { return }
                        self.notice = .tunFailed(Self.errorSummary(error))
                    }
                } else {
                    Log.app.error("startup core failed with TUN enabled; rolling back to TUN off")
                    await self.clearDNSBestEffort(context: "startup TUN failure rollback")
                    self.isDNSPublished = false
                    self.isTUNActive = false
                    guard !Task.isCancelled, !self.isStopping else { return }
                    await self.reloadCoreWithTUN(nil)
                    guard !Task.isCancelled, !self.isStopping else { return }
                    self.notice = .tunFailed(self.coreFailureSummary())
                }
            } else {
                await self.reloadCoreWithTUN(nil)
            }

            guard !Task.isCancelled, !self.isStopping else { return }
            if wantProxy, case .running(let info) = self.coreStateProvider() {
                self.isSystemProxyBusy = true
                self.isSystemProxyTransitioning = true
                defer {
                    self.isSystemProxyBusy = false
                    self.isSystemProxyTransitioning = false
                }
                let bypass = self.currentBypassConfig().systemProxyBypassEntries
                self.systemProxyMutatedInSession = true
                do throws(HelperClientError) {
                    try await self.helperClient.setSystemProxy(
                        host: Self.loopbackHost,
                        mixedPort: info.ports.mixed,
                        bypassDomains: bypass
                    )
                    self.isSystemProxyActive = true
                    self.activeSystemProxyPort = info.ports.mixed
                } catch {
                    Log.app.error(
                        "startup setSystemProxy failed: \(Self.logDescription(error), privacy: .public)"
                    )
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    await self.compensateAmbiguousSystemProxyFailure(for: error)
                    guard !Task.isCancelled, !self.isStopping else { return }
                    self.notice = .systemProxyFailed(Self.errorSummary(error))
                }
            }
        }
    }

    /// Toggles System Proxy on or off from an explicit user action.
    public func setSystemProxyEnabled(_ enabled: Bool) async {
        await performSerialized {
            guard !self.isStopping else { return }
            if enabled {
                guard !self.isSystemProxyActive else { return }
                self.isSystemProxyBusy = true
                self.isSystemProxyTransitioning = true
                defer {
                    self.isSystemProxyBusy = false
                    self.isSystemProxyTransitioning = false
                }

                guard case .running = self.coreStateProvider() else {
                    self.notice = .coreNotRunning
                    return
                }
                let readiness = await self.ensureHelperReadyForUserToggle()
                guard readiness != .unavailable, !self.isStopping, !Task.isCancelled else { return }
                if readiness == .recovered {
                    // Re-registering or replacing the helper can stop its root core and clear
                    // ephemeral DNS; reconcile the core and republish TUN DNS before applying proxy.
                    await self.reloadCoreWithTUN(self.activeTUNSettings)
                    guard !self.isStopping, !Task.isCancelled else { return }
                    await self.reconcileAfterCoreReload()
                    guard !self.isStopping, !Task.isCancelled else { return }
                    await self.republishTUNDNSAfterRecoveryIfNeeded()
                    guard !self.isStopping, !Task.isCancelled else { return }
                }
                guard case .running(let info) = self.coreStateProvider() else {
                    self.notice = .coreNotRunning
                    return
                }

                let bypass = self.currentBypassConfig().systemProxyBypassEntries
                self.systemProxyMutatedInSession = true
                do throws(HelperClientError) {
                    try await self.helperClient.setSystemProxy(
                        host: Self.loopbackHost,
                        mixedPort: info.ports.mixed,
                        bypassDomains: bypass
                    )
                    self.isSystemProxyActive = true
                    self.activeSystemProxyPort = info.ports.mixed
                    self.preferences[.systemProxyEnabled] = true
                    self.notice = nil
                } catch {
                    Log.app.error("setSystemProxy failed: \(Self.logDescription(error), privacy: .public)")
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    await self.compensateAmbiguousSystemProxyFailure(for: error)
                    self.notice = .systemProxyFailed(Self.errorSummary(error))
                }
            } else {
                guard self.isSystemProxyActive || self.systemProxyMutatedInSession else {
                    self.preferences[.systemProxyEnabled] = false
                    return
                }
                self.isSystemProxyBusy = true
                self.isSystemProxyTransitioning = true
                defer {
                    self.isSystemProxyBusy = false
                    self.isSystemProxyTransitioning = false
                }

                do throws(HelperClientError) {
                    try await self.helperClient.restoreSystemProxy()
                    self.systemProxyMutatedInSession = false
                    if case .systemProxyFailed = self.notice {
                        self.notice = nil
                    }
                } catch {
                    Log.app.error(
                        "restoreSystemProxy failed: \(Self.logDescription(error), privacy: .public)"
                    )
                    self.notice = .systemProxyFailed(Self.errorSummary(error))
                }
                self.isSystemProxyActive = false
                self.activeSystemProxyPort = nil
                self.preferences[.systemProxyEnabled] = false
            }
        }
    }

    /// Toggles TUN Mode on or off from an explicit user action.
    public func setTUNEnabled(_ enabled: Bool) async {
        await performSerialized {
            guard !self.isStopping else { return }
            if enabled {
                guard !self.isTUNActive else { return }
                self.isTUNBusy = true
                defer { self.isTUNBusy = false }

                let readiness = await self.ensureHelperReadyForUserToggle()
                guard readiness != .unavailable, !self.isStopping, !Task.isCancelled else { return }

                let tunSettings = self.currentTUNSettings(enabled: true)
                await self.reloadCoreWithTUN(tunSettings)
                guard !self.isStopping, !Task.isCancelled else { return }

                guard case .running(let info) = self.coreStateProvider(), info.tunEnabled else {
                    Log.app.error("core failed to start with TUN enabled; rolling back to TUN off")
                    let failureSummary = self.coreFailureSummary()
                    await self.clearDNSBestEffort(context: "TUN enable failure rollback")
                    self.isDNSPublished = false
                    await self.reloadCoreWithTUN(nil)
                    self.isTUNActive = false
                    if readiness == .recovered, self.isSystemProxyActive {
                        self.activeSystemProxyPort = nil
                        await self.reconcileAfterCoreReload()
                    }
                    self.notice = .tunFailed(failureSummary)
                    return
                }

                if readiness == .recovered, self.isSystemProxyActive {
                    // The replaced helper may have restored System Proxy on disconnect; re-apply it.
                    self.activeSystemProxyPort = nil
                    await self.reconcileAfterCoreReload()
                    guard !self.isStopping, !Task.isCancelled else { return }
                }

                self.dnsMutatedInSession = true
                do throws(HelperClientError) {
                    try await self.helperClient.publishDNS(serverAddresses: [Self.tunDNSServerAddress])
                    self.isDNSPublished = true
                    self.isTUNActive = true
                    self.preferences[.tunEnabled] = true
                    self.notice = nil
                } catch {
                    Log.app.error(
                        "publishDNS failed: \(Self.logDescription(error), privacy: .public); rolling back TUN"
                    )
                    await self.clearDNSBestEffort(context: "publishDNS rollback")
                    self.isDNSPublished = false
                    await self.reloadCoreWithTUN(nil)
                    self.isTUNActive = false
                    if readiness == .recovered, self.isSystemProxyActive {
                        self.activeSystemProxyPort = nil
                        await self.reconcileAfterCoreReload()
                    }
                    self.notice = .tunFailed(Self.errorSummary(error))
                }
            } else {
                guard self.isTUNActive || self.isDNSPublished || self.dnsMutatedInSession else {
                    self.preferences[.tunEnabled] = false
                    return
                }
                self.isTUNBusy = true
                defer { self.isTUNBusy = false }

                // Mandatory safe teardown order: clear ephemeral DNS BEFORE reloading core with TUN off.
                await self.clearDNSBestEffort(context: "TUN disable")
                self.isDNSPublished = false
                self.isTUNActive = false
                self.preferences[.tunEnabled] = false
                if case .tunFailed = self.notice {
                    self.notice = nil
                }

                guard !self.isStopping else { return }
                await self.reloadCoreWithTUN(nil)
            }
        }
    }

    /// Serializes a core reload against TUN toggles, bypass re-applies, startup restore, and quit
    /// teardown so two `CoreController.apply()` calls never overlap or read stale `activeTUNSettings`.
    public func performCoreReload(_ reload: @MainActor (TUNSettings?) async -> Void) async {
        await performSerialized {
            guard !Task.isCancelled, !self.isStopping else { return }
            let tunSettings = self.activeTUNSettings
            await reload(tunSettings)
            guard !Task.isCancelled, !self.isStopping else { return }
            await self.reconcileAfterCoreReload()
        }
    }

    /// Re-applies active System Proxy (if mixed port changed) or clears stale TUN DNS and System
    /// Proxy after an external `AppModel.reloadCore()` completes.
    public func handleCoreReloadCompleted() async {
        await performSerialized {
            await self.reconcileAfterCoreReload()
        }
    }

    /// Reconciles takeover state after an unexpected core stop or failure (outside `reloadCore()`).
    public func handleUnexpectedCoreFailure() async {
        await performSerialized {
            await self.reconcileAfterCoreReload()
        }
    }

    /// Schedules serialized reconciliation when `core.state` transitions unexpectedly to `.stopped`
    /// or `.failed` outside an explicit `performCoreReload` / `setTUNEnabled` turn.
    public func scheduleCoreFailureReconciliation() {
        guard !isStopping, needsCoreStopReconciliation else { return }
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            defer {
                _ = self?.backgroundTasks.withLock { $0.removeValue(forKey: id) }
            }
            await self?.handleUnexpectedCoreFailure()
        }
        backgroundTasks.withLock { $0[id] = task }
    }

    /// Schedules a serialized re-apply of System Proxy bypass domains and/or TUN route exclusions
    /// after `BypassNetworksModel` persists a change.
    public func scheduleBypassConfigChanged() {
        guard !isStopping else { return }
        guard isSystemProxyActive || isTUNActive else { return }
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            defer {
                _ = self?.backgroundTasks.withLock { $0.removeValue(forKey: id) }
            }
            await self?.handleBypassConfigChanged()
        }
        backgroundTasks.withLock { $0[id] = task }
    }

    /// Re-applies active System Proxy and/or reloads active TUN with updated bypass entries.
    public func handleBypassConfigChanged() async {
        await performSerialized {
            guard !self.isStopping else { return }
            let config = self.currentBypassConfig()

            if self.isSystemProxyActive, case .running(let info) = self.coreStateProvider() {
                self.isSystemProxyBusy = true
                self.isSystemProxyTransitioning = true
                defer {
                    self.isSystemProxyBusy = false
                    self.isSystemProxyTransitioning = false
                }
                self.systemProxyMutatedInSession = true
                do throws(HelperClientError) {
                    try await self.helperClient.setSystemProxy(
                        host: Self.loopbackHost,
                        mixedPort: info.ports.mixed,
                        bypassDomains: config.systemProxyBypassEntries
                    )
                    self.activeSystemProxyPort = info.ports.mixed
                } catch {
                    Log.app.error(
                        "reapplying system proxy on bypass change failed: \(Self.logDescription(error), privacy: .public)"
                    )
                    if Self.isAmbiguousXPCFailure(error) {
                        self.isSystemProxyActive = false
                        self.activeSystemProxyPort = nil
                        await self.compensateAmbiguousSystemProxyFailure(for: error)
                    }
                    self.notice = .systemProxyFailed(Self.errorSummary(error))
                }
            }

            guard !self.isStopping else { return }
            if self.isTUNActive {
                self.isTUNBusy = true
                defer { self.isTUNBusy = false }
                let tunSettings = TUNSettings(
                    enabled: true,
                    routeExcludeAddresses: config.tunRouteExcludeAddresses
                )
                await self.reloadCoreWithTUN(tunSettings)
                guard !self.isStopping else { return }
                guard case .running(let info) = self.coreStateProvider(), info.tunEnabled else {
                    Log.app.error("TUN reload after bypass change failed; rolling back TUN")
                    let failureSummary = self.coreFailureSummary()
                    await self.clearDNSBestEffort(context: "bypass TUN reload rollback")
                    self.isDNSPublished = false
                    await self.reloadCoreWithTUN(nil)
                    self.isTUNActive = false
                    self.preferences[.tunEnabled] = false
                    self.notice = .tunFailed(failureSummary)
                    if case .stopped = self.coreStateProvider() {
                        await self.reconcileAfterCoreReload()
                    } else if case .failed = self.coreStateProvider() {
                        await self.reconcileAfterCoreReload()
                    }
                    return
                }
            }
        }
    }

    /// Opens macOS System Settings › Login Items.
    public func openLoginItemsSettings() async {
        await helperClient.openLoginItemsSettings()
    }

    /// Clears the current inline takeover notice.
    public func dismissNotice() {
        notice = nil
    }

    /// Stops monitoring and cancels pending background re-apply tasks at the start of app quit.
    public func beginStopping() {
        isStopping = true
        let activeMonitor = monitorTask.withLock { current -> Task<Void, Never>? in
            let task = current
            current = nil
            return task
        }
        activeMonitor?.cancel()

        let activeBackground = backgroundTasks.withLock { current -> [Task<Void, Never>] in
            let all = Array(current.values)
            current.removeAll()
            return all
        }
        for task in activeBackground {
            task.cancel()
        }
    }

    /// Q10 = A quit teardown: clears ephemeral DNS and restores System Proxy BEFORE stopping core,
    /// without overwriting persisted takeover preferences so Q9 restores them on next launch.
    public func teardownOnQuit() async {
        beginStopping()
        await performSerialized {
            if self.isTUNActive || self.isDNSPublished || self.dnsMutatedInSession {
                await self.clearDNSBestEffort(context: "quit teardown")
                self.isDNSPublished = false
                self.isTUNActive = false
            }

            if self.isSystemProxyActive || self.systemProxyMutatedInSession {
                self.isSystemProxyTransitioning = true
                defer { self.isSystemProxyTransitioning = false }
                do throws(HelperClientError) {
                    try await self.helperClient.restoreSystemProxy()
                    self.systemProxyMutatedInSession = false
                } catch {
                    Log.app.warning(
                        "quit restoreSystemProxy failed: \(Self.logDescription(error), privacy: .public)"
                    )
                }
                self.isSystemProxyActive = false
                self.activeSystemProxyPort = nil
            }
        }
    }

    // MARK: - Helpers

    /// Must be called inside `performSerialized`.
    private func reconcileAfterCoreReload() async {
        guard !isStopping else { return }
        switch coreStateProvider() {
        case .running(let info):
            if isSystemProxyActive, activeSystemProxyPort != info.ports.mixed {
                isSystemProxyBusy = true
                isSystemProxyTransitioning = true
                defer {
                    isSystemProxyBusy = false
                    isSystemProxyTransitioning = false
                }
                let bypass = currentBypassConfig().systemProxyBypassEntries
                systemProxyMutatedInSession = true
                do throws(HelperClientError) {
                    try await helperClient.setSystemProxy(
                        host: Self.loopbackHost,
                        mixedPort: info.ports.mixed,
                        bypassDomains: bypass
                    )
                    activeSystemProxyPort = info.ports.mixed
                } catch {
                    Log.app.error(
                        "reapplying system proxy on port change failed: \(Self.logDescription(error), privacy: .public)"
                    )
                    isSystemProxyActive = false
                    activeSystemProxyPort = nil
                    await compensateAmbiguousSystemProxyFailure(for: error)
                    notice = .systemProxyFailed(Self.errorSummary(error))
                }
            }
            if isTUNActive, !info.tunEnabled {
                await clearDNSBestEffort(context: "core running without TUN")
                isDNSPublished = false
                isTUNActive = false
                preferences[.tunEnabled] = false
                notice = .tunFailed("")
            }
        case .stopped, .failed:
            let failureSummary = coreFailureSummary()
            if isTUNActive || isDNSPublished || dnsMutatedInSession {
                await clearDNSBestEffort(context: "core stopped or failed")
                isDNSPublished = false
                isTUNActive = false
                preferences[.tunEnabled] = false
                notice = .tunFailed(failureSummary)
            }
            if isSystemProxyActive || systemProxyMutatedInSession {
                isSystemProxyTransitioning = true
                defer { isSystemProxyTransitioning = false }
                do throws(HelperClientError) {
                    try await helperClient.restoreSystemProxy()
                    systemProxyMutatedInSession = false
                } catch {
                    Log.app.warning(
                        "restoreSystemProxy after core stop/failure failed: \(Self.logDescription(error), privacy: .public)"
                    )
                }
                isSystemProxyActive = false
                activeSystemProxyPort = nil
                preferences[.systemProxyEnabled] = false
                notice = notice ?? .systemProxyFailed(failureSummary)
            }
        case .starting:
            break
        }
    }

    private func handleExternalProxySnapshot(
        _ snapshot: SystemProxySnapshot?,
        treatNilAsMismatch: Bool
    ) async {
        guard !isStopping, isSystemProxyActive, !isSystemProxyTransitioning, let port = activeSystemProxyPort else {
            return
        }
        if snapshot == nil, !treatNilAsMismatch {
            return
        }
        let matches = snapshot?.matchesApplied(host: Self.loopbackHost, port: port) ?? false
        guard !matches else { return }

        await performSerialized {
            guard !self.isStopping, self.isSystemProxyActive, !self.isSystemProxyTransitioning,
                let currentPort = self.activeSystemProxyPort
            else {
                return
            }
            // Re-read the live macOS proxy dictionary inside the serialized turn so a stale
            // stream event or transient nil never causes a false-positive auto-off.
            guard let confirmed = self.systemProxyMonitor.currentSnapshot() else {
                return
            }
            guard !confirmed.matchesApplied(host: Self.loopbackHost, port: currentPort) else {
                return
            }

            self.isSystemProxyTransitioning = true
            defer { self.isSystemProxyTransitioning = false }
            self.isSystemProxyActive = false
            self.activeSystemProxyPort = nil
            self.preferences[.systemProxyEnabled] = false
            self.externalSystemProxyDisableCount &+= 1
            do throws(HelperClientError) {
                try await self.helperClient.restoreSystemProxy()
                self.systemProxyMutatedInSession = false
            } catch {
                Log.app.warning(
                    "auto-off restoreSystemProxy failed: \(Self.logDescription(error), privacy: .public)"
                )
            }
        }
    }

    private func compensateAmbiguousSystemProxyFailure(for error: HelperClientError) async {
        guard Self.isAmbiguousXPCFailure(error) else { return }
        do throws(HelperClientError) {
            try await helperClient.restoreSystemProxy()
            systemProxyMutatedInSession = false
        } catch {
            Log.app.warning(
                "compensating restoreSystemProxy failed: \(Self.logDescription(error), privacy: .public)"
            )
        }
    }

    private func clearDNSBestEffort(context: String) async {
        do throws(HelperClientError) {
            try await helperClient.clearDNS()
            dnsMutatedInSession = false
        } catch {
            Log.app.warning(
                "clearDNS failed during \(context, privacy: .public): \(Self.logDescription(error), privacy: .public)"
            )
        }
    }

    private enum HelperReadiness {
        case ready
        case recovered
        case unavailable
    }

    private func ensureHelperReadyForUserToggle() async -> HelperReadiness {
        guard !isStopping, !Task.isCancelled else { return .unavailable }
        let status = await helperClient.registrationStatus()
        guard !isStopping, !Task.isCancelled else { return .unavailable }
        Log.app.info(
            "helper registrationStatus for user toggle: \(String(describing: status), privacy: .public)"
        )
        switch status {
        case .enabled:
            if await verifyHelperPing() {
                return .ready
            }
            guard !isStopping, !Task.isCancelled else { return .unavailable }
            Log.app.warning(
                "helper ping failed with status=enabled; attempting unregister and re-register recovery"
            )
            do throws(HelperClientError) {
                try await helperClient.unregister()
            } catch {
                Log.app.warning(
                    "helper unregister during recovery failed (continuing to register): \(Self.logDescription(error), privacy: .public)"
                )
            }
            guard !isStopping, !Task.isCancelled else { return .unavailable }
            if await registerAndVerifyHelper() {
                return .recovered
            }
            reconcileTakeoverStateAfterFailedHelperRecovery()
            return .unavailable
        case .notRegistered, .notFound:
            return await registerAndVerifyHelper() ? .recovered : .unavailable
        case .requiresApproval:
            notice = .requiresHelperApproval
            await helperClient.openLoginItemsSettings()
            return .unavailable
        }
    }

    private func registerAndVerifyHelper() async -> Bool {
        guard !isStopping, !Task.isCancelled else { return false }
        do throws(HelperClientError) {
            try await helperClient.register()
        } catch .notApproved {
            guard !isStopping, !Task.isCancelled else { return false }
            notice = .requiresHelperApproval
            await helperClient.openLoginItemsSettings()
            return false
        } catch {
            guard !isStopping, !Task.isCancelled else { return false }
            Log.app.error(
                "helper registration failed: \(Self.logDescription(error), privacy: .public)"
            )
            notice = .helperUnavailable
            return false
        }
        guard !isStopping, !Task.isCancelled else { return false }
        let updatedStatus = await helperClient.registrationStatus()
        guard !isStopping, !Task.isCancelled else { return false }
        Log.app.info(
            "helper registrationStatus after register(): \(String(describing: updatedStatus), privacy: .public)"
        )
        switch updatedStatus {
        case .enabled:
            return await verifyHelperPing()
        case .requiresApproval:
            notice = .requiresHelperApproval
            await helperClient.openLoginItemsSettings()
            return false
        case .notRegistered, .notFound:
            Log.app.warning(
                "helper registration finished with unexpected status: \(String(describing: updatedStatus), privacy: .public)"
            )
            notice = .helperUnavailable
            return false
        }
    }

    private func verifyHelperPing() async -> Bool {
        guard !isStopping, !Task.isCancelled else { return false }
        do throws(HelperClientError) {
            _ = try await helperClient.ping()
            guard !isStopping, !Task.isCancelled else { return false }
            if notice == .helperUnavailable || notice == .requiresHelperApproval {
                notice = nil
            }
            return true
        } catch {
            guard !isStopping, !Task.isCancelled else { return false }
            Log.app.error("helper ping failed: \(Self.logDescription(error), privacy: .public)")
            notice = .helperUnavailable
            return false
        }
    }

    /// Republishes ephemeral TUN DNS after helper recovery if TUN remained active on the reloaded core.
    /// Must be called inside `performSerialized`.
    private func republishTUNDNSAfterRecoveryIfNeeded() async {
        guard !isStopping, !Task.isCancelled, isTUNActive else { return }
        guard case .running(let info) = coreStateProvider(), info.tunEnabled else { return }
        dnsMutatedInSession = true
        do throws(HelperClientError) {
            try await helperClient.publishDNS(serverAddresses: [Self.tunDNSServerAddress])
            isDNSPublished = true
        } catch {
            Log.app.error(
                "republishing TUN DNS after helper recovery failed: \(Self.logDescription(error), privacy: .public); rolling back TUN"
            )
            await clearDNSBestEffort(context: "TUN recovery publishDNS rollback")
            isDNSPublished = false
            isTUNActive = false
            preferences[.tunEnabled] = false
            await reloadCoreWithTUN(nil)
            notice = .tunFailed(Self.errorSummary(error))
        }
    }

    /// Reconciles local takeover flags after an unregister + re-register recovery failed or awaits
    /// approval, because shutting down the previous helper may have cleared DNS and System Proxy.
    private func reconcileTakeoverStateAfterFailedHelperRecovery() {
        if isTUNActive || isDNSPublished || dnsMutatedInSession {
            isTUNActive = false
            isDNSPublished = false
            dnsMutatedInSession = false
        }
        if isSystemProxyActive {
            let matchesLiveProxy =
                if let port = activeSystemProxyPort, let snapshot = systemProxyMonitor.currentSnapshot() {
                    snapshot.matchesApplied(host: Self.loopbackHost, port: port)
                } else {
                    false
                }
            if !matchesLiveProxy {
                isSystemProxyActive = false
                activeSystemProxyPort = nil
                systemProxyMutatedInSession = false
            }
        }
    }

    private func currentBypassConfig() -> BypassNetworkConfig {
        BypassNetworkConfig.decodeJSON(preferences[.bypassNetworksJSON])
    }

    private func currentTUNSettings(enabled: Bool) -> TUNSettings {
        TUNSettings(
            enabled: enabled,
            routeExcludeAddresses: currentBypassConfig().tunRouteExcludeAddresses
        )
    }

    private func performSerialized(_ operation: @MainActor () async -> Void) async {
        if isMutating {
            await withCheckedContinuation { mutationWaiters.append($0) }
        }
        isMutating = true
        defer {
            if mutationWaiters.isEmpty {
                isMutating = false
            } else {
                mutationWaiters.removeFirst().resume()
            }
        }
        await operation()
    }

    private func coreFailureSummary() -> String {
        if case .failed(let failure) = coreStateProvider() {
            switch failure {
            case .process(.launchFailed(let detail)):
                return detail
            case .verificationFailed(let detail):
                return detail
            default:
                return ""
            }
        }
        return ""
    }

    private static func isAmbiguousXPCFailure(_ error: HelperClientError) -> Bool {
        switch error {
        case .connectionInterrupted, .unavailable:
            true
        case .remoteError, .invalidResponse, .notApproved:
            false
        }
    }

    private static func logDescription(_ error: HelperClientError) -> String {
        switch error {
        case .remoteError(let code, let message):
            "[\(code)] \(message)"
        case .invalidResponse(let message):
            "invalidResponse(\(message))"
        case .connectionInterrupted:
            "connectionInterrupted"
        case .notApproved:
            "notApproved"
        case .unavailable:
            "unavailable"
        }
    }

    private static func errorSummary(_ error: HelperClientError) -> String {
        switch error {
        case .remoteError(_, let message):
            message
        case .invalidResponse(let message):
            message
        case .connectionInterrupted:
            "connection interrupted"
        case .notApproved:
            "helper not approved"
        case .unavailable:
            "helper unavailable"
        }
    }
}
