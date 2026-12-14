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

    public private(set) var isSystemProxyActive = false
    public private(set) var isSystemProxyBusy = false
    public private(set) var isTUNActive = false {
        didSet {
            if oldValue != isTUNActive { updateTUNMonitoring() }
        }
    }
    public private(set) var isTUNBusy = false
    public private(set) var isAwaitingHelperApproval = false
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
    @ObservationIgnored private let systemSettingsMonitor: any SystemSettingsMonitor
    @ObservationIgnored private let preferences: any PreferencesStore
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let expectedHostAppBundlePath: String?
    @ObservationIgnored private let registerRetryInterval: Duration
    @ObservationIgnored private let registerRetryTimeout: Duration
    @ObservationIgnored private let approvalPollInterval: Duration
    @ObservationIgnored private let approvalTimeout: Duration
    @ObservationIgnored private let approvalCloseGraceInterval: Duration
    @ObservationIgnored private let readinessPollInterval: Duration
    @ObservationIgnored private let readinessTimeout: Duration
    @ObservationIgnored private let proxyAdoptionTimeout: Duration
    @ObservationIgnored private let verifyTUN: @MainActor (CoreRunningInfo, String) async -> String?
    @ObservationIgnored private let coreStateProvider: @MainActor () -> CoreState
    @ObservationIgnored private let reloadCoreWithTUN: @MainActor (TUNSettings?, Bool) async -> Void

    private struct MutationQueueState {
        struct Waiter {
            let id: UUID
            let allowDuringShutdown: Bool
            let continuation: CheckedContinuation<Bool, Never>
        }

        var isMutating = false
        var isStopping = false
        var isDeallocated = false
        var waiters: [Waiter] = []
    }

    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var isDNSPublished = false
    @ObservationIgnored private var dnsMutatedInSession = false
    @ObservationIgnored private var systemProxyMutatedInSession = false
    @ObservationIgnored private var isSystemProxyTransitioning = false
    @ObservationIgnored private var approvalGeneration: UInt64 = 0
    @ObservationIgnored private let mutationQueue = OSAllocatedUnfairLock(initialState: MutationQueueState())
    @ObservationIgnored private let activeSleepTask = OSAllocatedUnfairLock<Task<Void, any Error>?>(initialState: nil)
    @ObservationIgnored private let activeReadinessTask = OSAllocatedUnfairLock<Task<HelperReadiness, Never>?>(
        initialState: nil
    )
    @ObservationIgnored private let monitorTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    @ObservationIgnored private let tunMonitor = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    @ObservationIgnored private let backgroundTasks = OSAllocatedUnfairLock<[UUID: Task<Void, Never>]>(initialState: [:]
    )

    public init(
        helperClient: any HelperClient,
        systemProxyMonitor: any SystemProxyMonitor,
        systemSettingsMonitor: any SystemSettingsMonitor,
        verifyTUN: @escaping @MainActor (CoreRunningInfo, String) async -> String?,
        preferences: any PreferencesStore,
        clock: any Clock<Duration>,
        expectedHostAppBundlePath: String? = TakeoverCoordinator.defaultExpectedHostAppBundlePath(),
        registerRetryInterval: Duration = .milliseconds(500),
        registerRetryTimeout: Duration = .seconds(5),
        approvalPollInterval: Duration = .milliseconds(500),
        approvalTimeout: Duration = .seconds(120),
        approvalCloseGraceInterval: Duration = .milliseconds(200),
        readinessPollInterval: Duration = .milliseconds(200),
        readinessTimeout: Duration = .seconds(8),
        proxyAdoptionTimeout: Duration = .seconds(4),
        coreState: @escaping @MainActor () -> CoreState,
        reloadCoreWithTUN: @escaping @MainActor (TUNSettings?, Bool) async -> Void
    ) {
        self.helperClient = helperClient
        self.systemProxyMonitor = systemProxyMonitor
        self.systemSettingsMonitor = systemSettingsMonitor
        self.verifyTUN = verifyTUN
        self.preferences = preferences
        self.clock = clock
        self.expectedHostAppBundlePath = expectedHostAppBundlePath
        self.registerRetryInterval = registerRetryInterval
        self.registerRetryTimeout = registerRetryTimeout
        self.approvalPollInterval = approvalPollInterval
        self.approvalTimeout = approvalTimeout
        self.approvalCloseGraceInterval = approvalCloseGraceInterval
        self.readinessPollInterval = readinessPollInterval
        self.readinessTimeout = readinessTimeout
        self.proxyAdoptionTimeout = proxyAdoptionTimeout
        self.coreStateProvider = coreState
        self.reloadCoreWithTUN = reloadCoreWithTUN
    }

    public static func defaultExpectedHostAppBundlePath() -> String? {
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app" else { return nil }
        return url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    #if DEBUG
        /// Debug/test convenience initializer defaulting `systemSettingsMonitor` to
        /// `MockSystemSettingsMonitor` and `clock` to `MockClock` so existing tests stay concise.
        public convenience init(
            helperClient: any HelperClient,
            systemProxyMonitor: any SystemProxyMonitor,
            systemSettingsMonitor: any SystemSettingsMonitor = MockSystemSettingsMonitor(),
            preferences: any PreferencesStore,
            clock: any Clock<Duration> = MockClock(),
            expectedHostAppBundlePath: String? = TakeoverCoordinator.defaultExpectedHostAppBundlePath(),
            registerRetryInterval: Duration = .milliseconds(500),
            registerRetryTimeout: Duration = .seconds(5),
            approvalPollInterval: Duration = .milliseconds(500),
            approvalTimeout: Duration = .seconds(120),
            approvalCloseGraceInterval: Duration = .milliseconds(200),
            readinessPollInterval: Duration = .milliseconds(200),
            readinessTimeout: Duration = .seconds(8),
            proxyAdoptionTimeout: Duration = .seconds(4),
            coreState: @escaping @MainActor () -> CoreState,
            reloadCoreWithTUN: @escaping @MainActor (TUNSettings?) async -> Void
        ) {
            self.init(
                helperClient: helperClient,
                systemProxyMonitor: systemProxyMonitor,
                systemSettingsMonitor: systemSettingsMonitor,
                verifyTUN: { _, _ in nil },
                preferences: preferences,
                clock: clock,
                expectedHostAppBundlePath: expectedHostAppBundlePath,
                registerRetryInterval: registerRetryInterval,
                registerRetryTimeout: registerRetryTimeout,
                approvalPollInterval: approvalPollInterval,
                approvalTimeout: approvalTimeout,
                approvalCloseGraceInterval: approvalCloseGraceInterval,
                readinessPollInterval: readinessPollInterval,
                readinessTimeout: readinessTimeout,
                proxyAdoptionTimeout: proxyAdoptionTimeout,
                coreState: coreState,
                reloadCoreWithTUN: { settings, _ in await reloadCoreWithTUN(settings) }
            )
        }
    #endif

    deinit {
        let strandedWaiters = mutationQueue.withLock { state -> [CheckedContinuation<Bool, Never>] in
            state.isDeallocated = true
            let pending = state.waiters.map(\.continuation)
            state.waiters.removeAll()
            return pending
        }
        for waiter in strandedWaiters {
            waiter.resume(returning: false)
        }
        activeReadinessTask.withLock { $0 }?.cancel()
        activeSleepTask.withLock { $0 }?.cancel()
        monitorTask.withLock { $0 }?.cancel()
        tunMonitor.withLock { $0 }?.cancel()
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

    /// Restores persisted System Proxy / TUN takeover state on startup (Q9 = A).
    ///
    /// Checks `SMAppService` status before pinging so `.requiresApproval`, `.notRegistered`, and
    /// `.notFound` never register or open System Settings on startup. When already `.enabled`
    /// (for example after an ad-hoc rebuild or app update), replaces the registration silently
    /// — preserving the user's Login Items approval — so `launchd` starts the new helper build.
    public func restoreOnStartup() async {
        await performSerialized {
            guard !Task.isCancelled, !self.isStopping else { return }
            let wantProxy = self.preferences[.systemProxyEnabled]
            let wantTUN = self.preferences[.tunEnabled]

            guard wantProxy || wantTUN else {
                await self.reloadCoreWithTUN(nil, false)
                return
            }

            let readiness = await self.ensureHelperReady(interactive: false, action: nil)
            guard !Task.isCancelled, !self.isStopping else { return }
            guard readiness != .unavailable else {
                if wantTUN, self.notice == nil { self.notice = .tunApprovalDeclined }
                await self.reloadCoreWithTUN(nil, false)
                return
            }

            if wantTUN {
                self.isTUNBusy = true
                await self.activateTUN(recoveredHelper: false)
                self.isTUNBusy = false
            } else {
                await self.reloadCoreWithTUN(nil, false)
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
                } catch {
                    Log.app.error(
                        "startup setSystemProxy failed: \(Self.logDescription(error), privacy: .public)"
                    )
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    if Task.isCancelled {
                        await self.runUncancelledOnMainActor {
                            await self.restoreSystemProxyBestEffort(context: "cancelled startup proxy error rollback")
                        }
                        return
                    }
                    guard !self.isStopping else { return }
                    await self.restoreSystemProxyBestEffort(context: "startup setSystemProxy failure rollback")
                    guard !Task.isCancelled, !self.isStopping else { return }
                    self.notice = .systemProxyFailed(Self.errorSummary(error))
                    return
                }

                if self.isStopping {
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    return
                }
                if Task.isCancelled {
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    await self.runUncancelledOnMainActor {
                        await self.restoreSystemProxyBestEffort(context: "cancelled startup proxy rollback")
                    }
                    return
                }

                switch await self.waitForSystemProxyAdoption(port: info.ports.mixed) {
                case .adopted:
                    if self.isStopping {
                        self.isSystemProxyActive = false
                        self.activeSystemProxyPort = nil
                        return
                    }
                    if Task.isCancelled {
                        self.isSystemProxyActive = false
                        self.activeSystemProxyPort = nil
                        await self.runUncancelledOnMainActor {
                            await self.restoreSystemProxyBestEffort(
                                context: "cancelled startup post-adoption rollback"
                            )
                        }
                        return
                    }
                    self.isSystemProxyActive = true
                    self.activeSystemProxyPort = info.ports.mixed
                case .timedOut:
                    Log.app.error(
                        "startup system proxy was not adopted by configd for port \(info.ports.mixed, privacy: .public); restoring"
                    )
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    await self.runUncancelledOnMainActor {
                        await self.restoreSystemProxyBestEffort(context: "startup proxy adoption timeout rollback")
                    }
                    guard !Task.isCancelled, !self.isStopping else { return }
                    self.notice = .systemProxyFailed(
                        String(localized: "System proxy was not applied.", bundle: .module)
                    )
                case .cancelled:
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    if !self.isStopping {
                        await self.runUncancelledOnMainActor {
                            await self.restoreSystemProxyBestEffort(context: "cancelled startup adoption rollback")
                        }
                    }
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
                    self.isAwaitingHelperApproval = false
                }

                guard case .running = self.coreStateProvider() else {
                    self.notice = .coreNotRunning
                    return
                }
                let readiness = await self.ensureHelperReady(interactive: true, action: .systemProxy)
                guard readiness != .unavailable, !self.isStopping, !Task.isCancelled else { return }
                let coreUsesTUN: Bool =
                    if case .running(let currentInfo) = self.coreStateProvider() {
                        currentInfo.isPrivileged || currentInfo.tunEnabled
                    } else {
                        false
                    }
                if readiness == .recovered, self.isTUNActive || coreUsesTUN {
                    // Replacing the helper also stops a privileged core whose TUN is currently off.
                    await self.reloadCoreWithTUN(self.activeTUNSettings, false)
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
                } catch {
                    Log.app.error("setSystemProxy failed: \(Self.logDescription(error), privacy: .public)")
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    if Task.isCancelled {
                        // Even on .remoteError, commit may have succeeded before apply failed; restore unconditionally.
                        await self.runUncancelledOnMainActor {
                            await self.restoreSystemProxyBestEffort(
                                context: "cancelled setSystemProxy error rollback"
                            )
                        }
                        return
                    }
                    guard !self.isStopping else { return }
                    await self.restoreSystemProxyBestEffort(context: "setSystemProxy failure rollback")
                    guard !self.isStopping, !Task.isCancelled else { return }
                    self.notice = .systemProxyFailed(Self.errorSummary(error))
                    return
                }

                if self.isStopping {
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    return
                }
                if Task.isCancelled {
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    await self.runUncancelledOnMainActor {
                        await self.restoreSystemProxyBestEffort(context: "cancelled setSystemProxy rollback")
                    }
                    return
                }

                switch await self.waitForSystemProxyAdoption(port: info.ports.mixed) {
                case .adopted:
                    if self.isStopping {
                        self.isSystemProxyActive = false
                        self.activeSystemProxyPort = nil
                        return
                    }
                    if Task.isCancelled {
                        self.isSystemProxyActive = false
                        self.activeSystemProxyPort = nil
                        await self.runUncancelledOnMainActor {
                            await self.restoreSystemProxyBestEffort(context: "cancelled post-adoption rollback")
                        }
                        return
                    }
                    self.isSystemProxyActive = true
                    self.activeSystemProxyPort = info.ports.mixed
                    self.preferences[.systemProxyEnabled] = true
                    self.notice = nil
                case .timedOut:
                    Log.app.error(
                        "system proxy was not adopted by configd within timeout for port \(info.ports.mixed, privacy: .public); restoring"
                    )
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    await self.runUncancelledOnMainActor {
                        await self.restoreSystemProxyBestEffort(context: "proxy adoption timeout rollback")
                    }
                    guard !self.isStopping, !Task.isCancelled else { return }
                    self.notice = .systemProxyFailed(
                        String(localized: "System proxy was not applied.", bundle: .module)
                    )
                case .cancelled:
                    self.isSystemProxyActive = false
                    self.activeSystemProxyPort = nil
                    if !self.isStopping {
                        await self.runUncancelledOnMainActor {
                            await self.restoreSystemProxyBestEffort(context: "cancelled proxy adoption rollback")
                        }
                    }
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
                defer {
                    self.isTUNBusy = false
                    self.isAwaitingHelperApproval = false
                }

                let readiness = await self.ensureHelperReady(interactive: true, action: .tun)
                guard readiness != .unavailable, !self.isStopping, !Task.isCancelled else { return }

                if self.dnsMutatedInSession {
                    await self.deactivateTUN(failure: nil, rollingBack: true)
                    guard !self.dnsMutatedInSession, !self.isStopping, !Task.isCancelled else { return }
                }
                await self.activateTUN(recoveredHelper: readiness == .recovered)
            } else {
                guard self.isTUNActive || self.isDNSPublished || self.dnsMutatedInSession else {
                    self.preferences[.tunEnabled] = false
                    return
                }
                self.isTUNBusy = true
                defer { self.isTUNBusy = false }
                await self.runUncancelledOnMainActor {
                    await self.deactivateTUN(failure: nil)
                }
            }
        }
    }

    private func activateTUN(recoveredHelper: Bool) async {
        if isTUNActive, !(await releaseDNSBeforeRestart()) { return }
        if recoveredHelper, isSystemProxyActive { activeSystemProxyPort = nil }
        await reloadCoreWithTUN(currentTUNSettings(enabled: true), !recoveredHelper)
        guard !isStopping else { return }
        if !Task.isCancelled, case .running(let info) = coreStateProvider(), info.tunEnabled {
            if recoveredHelper, isSystemProxyActive {
                await reconcileAfterCoreReload(showProxyBusySpinner: false)
            }
            await publishAndVerifyTUN(info)
        } else {
            await rollbackTUN(coreFailureSummary())
        }
    }

    private func publishAndVerifyTUN(_ info: CoreRunningInfo) async {
        guard !isStopping else { return }
        if Task.isCancelled { return await rollbackTUN("") }
        guard let address = info.tunConfiguration.flatMap(TUNHealthCheck.dnsAddress) else {
            return await rollbackTUN(String(localized: "The core returned an invalid TUN address.", bundle: .module))
        }
        dnsMutatedInSession = true
        do throws(HelperClientError) {
            try await helperClient.publishDNS(serverAddresses: [address])
            isDNSPublished = true
        } catch {
            Log.app.error("Publishing TUN DNS failed: \(Self.logDescription(error), privacy: .public)")
            return await rollbackTUN(Self.errorSummary(error))
        }
        guard !isStopping else { return }
        if Task.isCancelled { return await rollbackTUN("") }
        let failure = await verifyTUN(info, address)
        guard !isStopping else { return }
        guard !Task.isCancelled, failure == nil, stillRunningTUN(info) else {
            return await rollbackTUN(failure ?? coreFailureSummary())
        }
        isTUNActive = true
        preferences[.tunEnabled] = true
        if case .tunFailed = notice { notice = nil }
    }

    private func stillRunningTUN(_ expected: CoreRunningInfo) -> Bool {
        guard case .running(let current) = coreStateProvider() else { return false }
        return current.tunEnabled && current.ports == expected.ports && current.profile == expected.profile
            && current.tunConfiguration == expected.tunConfiguration
    }

    private func rollbackTUN(_ failure: String) async {
        let cancelled = Task.isCancelled
        await runUncancelledOnMainActor {
            await self.deactivateTUN(failure: cancelled ? nil : failure, rollingBack: true)
        }
    }

    private func deactivateTUN(failure: String?, rollingBack: Bool = false) async {
        guard !isStopping else { return }
        // Keep the DNS destination reachable until macOS has released it.
        do throws(HelperClientError) {
            try await helperClient.clearDNS()
            dnsMutatedInSession = false
            isDNSPublished = false
        } catch {
            Log.app.error("Clearing TUN DNS failed: \(Self.logDescription(error), privacy: .public)")
            notice = .tunFailed(String(localized: "Could not restore DNS. Try turning off TUN again.", bundle: .module))
            guard rollingBack else { return }
            isTUNActive = false
            preferences[.tunEnabled] = false
            if dnsMutatedInSession, case .running(let info) = coreStateProvider(), info.tunEnabled {
                notice = .tunFailed(String(localized: "DNS cleanup is pending. Click TUN to retry.", bundle: .module))
                return
            }
        }
        isTUNActive = false
        preferences[.tunEnabled] = false
        guard !isStopping else { return }
        let wasSwitching: Bool
        if case .running(let info) = coreStateProvider() {
            wasSwitching = info.isPrivileged && info.tunEnabled
        } else {
            wasSwitching = false
        }
        var failure = failure
        await reloadCoreWithTUN(nil, true)
        guard !isStopping else { return }
        if wasSwitching, case .failed(.verificationFailed) = coreStateProvider() {
            await reloadCoreWithTUN(nil, false)
            guard !isStopping else { return }
            failure = String(localized: "The live switch failed. Mew restarted the proxy core.", bundle: .module)
        }
        if case .running(let info) = coreStateProvider(), !info.tunEnabled {
            if !dnsMutatedInSession {
                if let failure { notice = .tunFailed(failure) } else if case .tunFailed = notice { notice = nil }
            }
        } else {
            notice = .tunFailed(String(localized: "Could not restore the proxy core.", bundle: .module))
        }
        await reconcileAfterCoreReload(showProxyBusySpinner: false)
    }

    // Resolver priority and routes can change without a reachability or interface event.
    private func updateTUNMonitoring() {
        tunMonitor.withLock { $0.take() }?.cancel()
        guard isTUNActive, !isStopping else { return }
        let task = Task { @MainActor [weak self, clock] in
            while !Task.isCancelled {
                do {
                    try await clock.sleep(for: .seconds(60))
                } catch {
                    return
                }
                guard let self, self.isTUNActive, !self.isStopping else { return }
                await self.recheckTUN()
            }
        }
        tunMonitor.withLock { $0 = task }
    }

    public func recheckTUN() async {
        guard isTUNActive else { return }
        await performSerialized {
            guard self.isTUNActive, case .running(let info) = self.coreStateProvider() else { return }
            guard let address = info.tunConfiguration.flatMap(TUNHealthCheck.dnsAddress) else { return }
            let failure = await self.verifyTUN(info, address)
            guard !Task.isCancelled, !self.isStopping, self.stillRunningTUN(info), let failure else { return }
            self.isTUNBusy = true
            defer { self.isTUNBusy = false }
            await self.rollbackTUN(failure)
        }
    }

    private func releaseDNSBeforeRestart() async -> Bool {
        guard dnsMutatedInSession else { return true }
        await clearDNSBestEffort(context: "before core restart")
        guard !dnsMutatedInSession else {
            notice = .tunFailed(String(localized: "Could not release DNS. Retry the change.", bundle: .module))
            return false
        }
        isDNSPublished = false
        return !isStopping
    }

    /// Serializes a core reload against TUN toggles, bypass re-applies, startup restore, and quit
    /// teardown so two `CoreController.apply()` calls never overlap or read stale `activeTUNSettings`.
    public func performCoreReload(_ reload: @MainActor (TUNSettings?) async -> Void) async {
        await performSerialized {
            guard !Task.isCancelled, !self.isStopping else { return }
            let tunSettings = self.activeTUNSettings
            self.isTUNBusy = tunSettings != nil
            defer { self.isTUNBusy = false }
            guard await self.releaseDNSBeforeRestart() else { return }
            await reload(tunSettings)
            guard !Task.isCancelled, !self.isStopping else { return }
            await self.reconcileAfterCoreReload()
            await self.republishTUNDNSAfterRecoveryIfNeeded()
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
                await self.activateTUN(recoveredHelper: false)
            }
        }
    }

    /// Opens macOS System Settings › Login Items.
    public func openLoginItemsSettings() async {
        await helperClient.openLoginItemsSettings()
    }

    /// Cancels an active Login Items approval wait immediately, resetting `isAwaitingHelperApproval`
    /// and clearing the inline waiting notice.
    public func cancelHelperApproval() {
        guard isAwaitingHelperApproval || notice == .awaitingHelperApproval else { return }
        approvalGeneration &+= 1
        cancelActiveReadiness()
        cancelActiveSleep()
        isAwaitingHelperApproval = false
        if notice == .awaitingHelperApproval {
            notice = nil
        }
    }

    /// Clears the current inline takeover notice (cancelling an active approval wait if shown).
    public func dismissNotice() {
        if isAwaitingHelperApproval || notice == .awaitingHelperApproval {
            cancelHelperApproval()
        } else {
            notice = nil
        }
    }

    /// Stops monitoring and cancels pending approval/polling sleeps and background tasks at app quit.
    public func beginStopping() {
        isStopping = true
        tunMonitor.withLock { $0.take() }?.cancel()
        approvalGeneration &+= 1
        isAwaitingHelperApproval = false
        cancelActiveReadiness()
        cancelActiveSleep()

        let cancelledWaiters = mutationQueue.withLock { state -> [CheckedContinuation<Bool, Never>] in
            state.isStopping = true
            var cancelled: [CheckedContinuation<Bool, Never>] = []
            var remaining: [MutationQueueState.Waiter] = []
            for waiter in state.waiters {
                if waiter.allowDuringShutdown {
                    remaining.append(waiter)
                } else {
                    cancelled.append(waiter.continuation)
                }
            }
            state.waiters = remaining
            return cancelled
        }
        for waiter in cancelledWaiters {
            waiter.resume(returning: false)
        }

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
        await performSerialized(allowDuringShutdown: true) {
            if self.isTUNActive || self.isDNSPublished || self.dnsMutatedInSession {
                await self.clearDNSBestEffort(context: "quit teardown")
                self.isDNSPublished = false
                self.isTUNActive = false
            }

            if self.isSystemProxyActive || self.systemProxyMutatedInSession {
                self.isSystemProxyTransitioning = true
                defer { self.isSystemProxyTransitioning = false }
                await self.restoreSystemProxyBestEffort(context: "quit teardown")
                self.isSystemProxyActive = false
                self.activeSystemProxyPort = nil
            }
        }
    }

    // MARK: - Helpers

    private enum TakeoverAction {
        case systemProxy
        case tun
    }

    private enum HelperReadiness {
        case ready
        case recovered
        case unavailable
    }

    private enum ApprovalOutcome {
        case approved
        case declined
        case unavailable
        case cancelled
    }

    private enum PingAttempt {
        case valid
        case mismatch
        case unreachable
    }

    private enum ReadinessOutcome {
        case ready
        case cancelled
        case requiresApproval(needsStaleJobCleanup: Bool)
        case mismatch
        case unavailable
    }

    private enum ReplaceRegistrationOutcome {
        case registered
        case requiresApproval
        case failed
        case cancelled
    }

    @MainActor
    private final class ApprovalPollSleepFlag {
        var isWaitingInPollSleep = false
    }

    private enum ProxyAdoptionOutcome {
        case adopted
        case timedOut
        case cancelled
    }

    /// Must be called inside `performSerialized`.
    private func reconcileAfterCoreReload(showProxyBusySpinner: Bool = true) async {
        guard !isStopping else { return }
        switch coreStateProvider() {
        case .running(let info):
            if isSystemProxyActive, activeSystemProxyPort != info.ports.mixed {
                let setProxyBusy = showProxyBusySpinner && !isSystemProxyBusy
                if setProxyBusy {
                    isSystemProxyBusy = true
                }
                isSystemProxyTransitioning = true
                defer {
                    if setProxyBusy {
                        isSystemProxyBusy = false
                    }
                    isSystemProxyTransitioning = false
                }
                let bypass = currentBypassConfig().systemProxyBypassEntries
                systemProxyMutatedInSession = true
                var appliedSuccessfully = false
                do throws(HelperClientError) {
                    try await helperClient.setSystemProxy(
                        host: Self.loopbackHost,
                        mixedPort: info.ports.mixed,
                        bypassDomains: bypass
                    )
                    appliedSuccessfully = true
                } catch {
                    Log.app.error(
                        "reapplying system proxy on port change failed: \(Self.logDescription(error), privacy: .public)"
                    )
                    isSystemProxyActive = false
                    activeSystemProxyPort = nil
                    if Task.isCancelled {
                        if !isStopping {
                            await runUncancelledOnMainActor {
                                await self.restoreSystemProxyBestEffort(
                                    context: "cancelled port reapply error rollback"
                                )
                            }
                        }
                        return
                    }
                    guard !isStopping else { return }
                    preferences[.systemProxyEnabled] = false
                    await restoreSystemProxyBestEffort(context: "port reapply setSystemProxy failure rollback")
                    guard !isStopping, !Task.isCancelled else { return }
                    notice = .systemProxyFailed(Self.errorSummary(error))
                }

                if appliedSuccessfully {
                    if isStopping {
                        isSystemProxyActive = false
                        activeSystemProxyPort = nil
                        return
                    }
                    if Task.isCancelled {
                        isSystemProxyActive = false
                        activeSystemProxyPort = nil
                        await runUncancelledOnMainActor {
                            await self.restoreSystemProxyBestEffort(
                                context: "cancelled port reapply rollback"
                            )
                        }
                        return
                    }

                    switch await waitForSystemProxyAdoption(port: info.ports.mixed) {
                    case .adopted:
                        if isStopping {
                            isSystemProxyActive = false
                            activeSystemProxyPort = nil
                            return
                        }
                        if Task.isCancelled {
                            isSystemProxyActive = false
                            activeSystemProxyPort = nil
                            await runUncancelledOnMainActor {
                                await self.restoreSystemProxyBestEffort(
                                    context: "cancelled port reapply post-adoption rollback"
                                )
                            }
                            return
                        }
                        activeSystemProxyPort = info.ports.mixed
                    case .timedOut:
                        Log.app.error(
                            "reapplied system proxy was not adopted by configd for port \(info.ports.mixed, privacy: .public); restoring"
                        )
                        isSystemProxyActive = false
                        activeSystemProxyPort = nil
                        await runUncancelledOnMainActor {
                            await self.restoreSystemProxyBestEffort(context: "port reapply adoption timeout")
                        }
                        guard !isStopping, !Task.isCancelled else { return }
                        preferences[.systemProxyEnabled] = false
                        notice = .systemProxyFailed(
                            String(localized: "System proxy was not applied.", bundle: .module)
                        )
                    case .cancelled:
                        isSystemProxyActive = false
                        activeSystemProxyPort = nil
                        if !isStopping {
                            await runUncancelledOnMainActor {
                                await self.restoreSystemProxyBestEffort(
                                    context: "cancelled port reapply adoption rollback"
                                )
                            }
                        }
                    }
                }
            }
            if isTUNActive, !info.tunEnabled {
                if dnsMutatedInSession { await clearDNSBestEffort(context: "core running without TUN") }
                isDNSPublished = false
                isTUNActive = false
                preferences[.tunEnabled] = false
                notice = .tunFailed("")
            }
        case .stopped, .failed:
            let failureSummary = coreFailureSummary()
            if isTUNActive || isDNSPublished || dnsMutatedInSession {
                if dnsMutatedInSession { await clearDNSBestEffort(context: "core stopped or failed") }
                isDNSPublished = false
                isTUNActive = false
                preferences[.tunEnabled] = false
                notice = .tunFailed(failureSummary)
            }
            if isSystemProxyActive || systemProxyMutatedInSession {
                isSystemProxyTransitioning = true
                defer { isSystemProxyTransitioning = false }
                await restoreSystemProxyBestEffort(context: "core stop/failure")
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
            await self.restoreSystemProxyBestEffort(context: "auto-off")
        }
    }

    private func compensateAmbiguousSystemProxyFailure(for error: HelperClientError) async {
        guard Self.isAmbiguousXPCFailure(error) else { return }
        await restoreSystemProxyBestEffort(context: "compensating ambiguous failure")
    }

    private func restoreSystemProxyBestEffort(context: String) async {
        do throws(HelperClientError) {
            try await helperClient.restoreSystemProxy()
            systemProxyMutatedInSession = false
        } catch {
            Log.app.warning(
                "restoreSystemProxy failed during \(context, privacy: .public): \(Self.logDescription(error), privacy: .public)"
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

    /// Runs `mBar`-parity helper registration, approval polling, and post-register readiness verification
    /// inside a tracked cancellable child task so quit or approval cancel aborts in-flight XPC calls immediately.
    private func ensureHelperReady(interactive: Bool, action: TakeoverAction?) async -> HelperReadiness {
        guard !isStopping, !Task.isCancelled else { return .unavailable }
        let readinessTask = Task { @MainActor in
            await self.performEnsureHelperReady(interactive: interactive, action: action)
        }
        let previous = activeReadinessTask.withLock { current -> Task<HelperReadiness, Never>? in
            let old = current
            current = readinessTask
            return old
        }
        previous?.cancel()
        if isStopping || Task.isCancelled {
            readinessTask.cancel()
        }

        defer {
            activeReadinessTask.withLock { current in
                if current == readinessTask {
                    current = nil
                }
            }
            readinessTask.cancel()
        }

        return await withTaskCancellationHandler {
            await readinessTask.value
        } onCancel: {
            readinessTask.cancel()
        }
    }

    private func performEnsureHelperReady(interactive: Bool, action: TakeoverAction?) async -> HelperReadiness {
        guard !isStopping, !Task.isCancelled else { return .unavailable }

        // Step 1: Check SMAppService status BEFORE pinging so `.notRegistered`, `.notFound`, and
        // `.requiresApproval` skip the doomed 800 ms initial XPC ping timeout.
        let initialStatus = await helperClient.registrationStatus()
        guard !isStopping, !Task.isCancelled else { return .unavailable }
        Log.app.info(
            "helper registrationStatus (interactive=\(interactive, privacy: .public)): \(String(describing: initialStatus), privacy: .public)"
        )

        if !interactive {
            switch initialStatus {
            case .requiresApproval:
                return .unavailable
            case .notRegistered, .notFound:
                notice = .helperUnavailable
                return .unavailable
            case .enabled:
                break
            }
        }

        var expectedGeneration: UInt64?
        if interactive {
            approvalGeneration &+= 1
            expectedGeneration = approvalGeneration
        }
        var didUnregister = false

        func isCurrentFlow() -> Bool {
            guard !isStopping, !Task.isCancelled else { return false }
            if let expectedGeneration, approvalGeneration != expectedGeneration {
                return false
            }
            return true
        }

        func abortRecovery() -> HelperReadiness {
            if interactive {
                isAwaitingHelperApproval = false
                if notice == .awaitingHelperApproval { notice = nil }
            }
            if didUnregister, !isStopping { reconcileTakeoverStateAfterFailedHelperRecovery() }
            return .unavailable
        }

        // Step 2: When already `.enabled`, do a single fast ping before touching registration.
        // If healthy and matching this build's protocol/bundle path/CDHash, return immediately.
        // Otherwise fall through to `replaceRegistration`: on macOS, `unregister()` disables the
        // existing BTM item while preserving `allowed = true`, so re-registering refreshes the
        // helper for a rebuilt/updated app without prompting the user again.
        let unregisterBeforeRegister: Bool
        switch initialStatus {
        case .enabled:
            switch await tryPingHelper() {
            case .valid:
                guard isCurrentFlow() else { return abortRecovery() }
                let confirmedStatus = await helperClient.registrationStatus()
                guard isCurrentFlow() else { return abortRecovery() }
                switch confirmedStatus {
                case .enabled:
                    clearHelperNoticeIfNeeded()
                    return .ready
                case .requiresApproval:
                    if !interactive { return .unavailable }
                    unregisterBeforeRegister = true
                case .notRegistered, .notFound:
                    if !interactive {
                        notice = .helperUnavailable
                        return .unavailable
                    }
                    unregisterBeforeRegister = false
                }
            case .mismatch, .unreachable:
                guard isCurrentFlow() else { return abortRecovery() }
                let recheckedStatus = await helperClient.registrationStatus()
                guard isCurrentFlow() else { return abortRecovery() }
                switch recheckedStatus {
                case .enabled:
                    unregisterBeforeRegister = true
                case .requiresApproval:
                    if !interactive { return .unavailable }
                    unregisterBeforeRegister = true
                case .notRegistered, .notFound:
                    if !interactive {
                        notice = .helperUnavailable
                        return .unavailable
                    }
                    unregisterBeforeRegister = false
                }
            }
        case .requiresApproval:
            // On macOS 15, `SMAppService.register()` while an already-enabled `.requiresApproval`
            // BTM entry exists returns `kSMErrorAlreadyRegistered` without re-submitting the
            // current build to launchd. Unregistering first sets `enabled = false` cleanly.
            unregisterBeforeRegister = true
        case .notRegistered, .notFound:
            unregisterBeforeRegister = false
        }

        // Step 3: Register (preceded by `unregister()` when replacing a stale `.enabled` or
        // `.requiresApproval` entry), retrying `register()` up to 5s unless `.notApproved`.
        let replaceOutcome = await replaceRegistration(
            unregisterFirst: unregisterBeforeRegister,
            repairIfInterruptedAfterUnregister: initialStatus == .enabled,
            approvalGeneration: expectedGeneration,
            onUnregistered: { didUnregister = true }
        )
        guard isCurrentFlow() else { return abortRecovery() }
        switch replaceOutcome {
        case .registered, .requiresApproval:
            break
        case .cancelled:
            return abortRecovery()
        case .failed:
            if interactive { isAwaitingHelperApproval = false }
            if didUnregister { reconcileTakeoverStateAfterFailedHelperRecovery() }
            notice = .helperUnavailable
            return .unavailable
        }

        // Steps 4 & 5: Wait for approval if needed (interactive only), then verify readiness.
        // On macOS 15 with ad-hoc signing + SIP, replacing an already-`.enabled` helper whose
        // binary CDHash changed can initially report `.enabled`, then fail with Launch Constraint
        // Violation so BTM invalidates the old item and creates a fresh `.requiresApproval` item
        // with the new CDHash's LWCR. Handle that transition in-place (at most once) so
        // interactive toggles unload the crashing old job and open Login Items immediately, and
        // non-interactive startup unloads the crashing old job quietly instead of leaving launchd
        // in an EX_CONFIG crash loop.
        var didAwaitApproval = false
        var didHandleReadinessRequiresApproval = false
        while true {
            let postRegisterStatus = await helperClient.registrationStatus()
            guard isCurrentFlow() else { return abortRecovery() }
            Log.app.info(
                "helper registrationStatus after replaceRegistration: \(String(describing: postRegisterStatus), privacy: .public)"
            )

            switch postRegisterStatus {
            case .enabled:
                break
            case .requiresApproval:
                guard interactive, !didAwaitApproval, let myGen = expectedGeneration else {
                    if interactive { isAwaitingHelperApproval = false }
                    if didUnregister { reconcileTakeoverStateAfterFailedHelperRecovery() }
                    if interactive { notice = .helperUnavailable }
                    return .unavailable
                }
                didAwaitApproval = true
                switch await awaitHelperApproval(generation: myGen) {
                case .approved:
                    break
                case .declined:
                    isAwaitingHelperApproval = false
                    if didUnregister { reconcileTakeoverStateAfterFailedHelperRecovery() }
                    notice = action == .systemProxy ? .systemProxyApprovalDeclined : .tunApprovalDeclined
                    return .unavailable
                case .unavailable:
                    isAwaitingHelperApproval = false
                    if didUnregister { reconcileTakeoverStateAfterFailedHelperRecovery() }
                    notice = .helperUnavailable
                    return .unavailable
                case .cancelled:
                    return abortRecovery()
                }
            case .notRegistered, .notFound:
                Log.app.warning(
                    "helper registration finished with unexpected status: \(String(describing: postRegisterStatus), privacy: .public)"
                )
                if interactive { isAwaitingHelperApproval = false }
                if didUnregister { reconcileTakeoverStateAfterFailedHelperRecovery() }
                notice = .helperUnavailable
                return .unavailable
            }

            // Step 5: Wait up to `readinessTimeout` for the helper to answer ping. Like mBar, launchd
            // can spawn a newly rebuilt job once before updating its signature and drop it; if status
            // is still `.enabled` after the first window, replace the registration once more and wait
            // a second window. Never retry when Login Items approval is no longer `.enabled`.
            let readinessOutcome = await awaitReadinessWithSingleReplaceRetry(
                approvalGeneration: expectedGeneration,
                recheckEnabledAfterPing: !interactive,
                onUnregistered: { didUnregister = true }
            )
            switch readinessOutcome {
            case .ready:
                guard isCurrentFlow() else { return abortRecovery() }
                clearHelperNoticeIfNeeded()
                Log.app.notice("helper registered and ready")
                return .recovered
            case .cancelled:
                return abortRecovery()
            case .requiresApproval(let needsStaleJobCleanup):
                if !didHandleReadinessRequiresApproval {
                    didHandleReadinessRequiresApproval = true
                    if needsStaleJobCleanup {
                        Log.app.info(
                            "helper registration flipped to requiresApproval during readiness; replacing stale launchd job"
                        )
                        let cleanupOutcome = await replaceRegistration(
                            unregisterFirst: true,
                            repairIfInterruptedAfterUnregister: false,
                            approvalGeneration: expectedGeneration,
                            onUnregistered: { didUnregister = true }
                        )
                        guard isCurrentFlow() else { return abortRecovery() }
                        switch cleanupOutcome {
                        case .registered, .requiresApproval:
                            break
                        case .cancelled:
                            return abortRecovery()
                        case .failed:
                            if interactive { isAwaitingHelperApproval = false }
                            if didUnregister { reconcileTakeoverStateAfterFailedHelperRecovery() }
                            if interactive { notice = .helperUnavailable }
                            return .unavailable
                        }
                    }
                    if interactive, !didAwaitApproval {
                        continue
                    }
                }
                if interactive { isAwaitingHelperApproval = false }
                if didUnregister { reconcileTakeoverStateAfterFailedHelperRecovery() }
                if interactive { notice = .helperUnavailable }
                return .unavailable
            case .mismatch, .unavailable:
                if interactive { isAwaitingHelperApproval = false }
                if didUnregister { reconcileTakeoverStateAfterFailedHelperRecovery() }
                notice = .helperUnavailable
                return .unavailable
            }
        }
    }

    private func awaitReadinessWithSingleReplaceRetry(
        approvalGeneration expectedGeneration: UInt64?,
        recheckEnabledAfterPing: Bool,
        onUnregistered: () -> Void
    ) async -> ReadinessOutcome {
        var didReplaceOnce = false
        while true {
            let outcome = await awaitHelperReadiness(
                timeout: readinessTimeout,
                approvalGeneration: expectedGeneration,
                recheckEnabledAfterPing: recheckEnabledAfterPing
            )
            switch outcome {
            case .ready, .cancelled, .requiresApproval:
                return outcome
            case .mismatch, .unavailable:
                guard !didReplaceOnce else { return outcome }
                guard !isStopping, !Task.isCancelled else { return .cancelled }
                if let expectedGeneration, approvalGeneration != expectedGeneration {
                    return .cancelled
                }
                let currentStatus = await helperClient.registrationStatus()
                guard currentStatus == .enabled else {
                    return currentStatus == .requiresApproval
                        ? .requiresApproval(needsStaleJobCleanup: true)
                        : .unavailable
                }
                didReplaceOnce = true
                Log.app.error("registered network helper did not start; replacing registration once")
                let retryReplace = await replaceRegistration(
                    unregisterFirst: true,
                    repairIfInterruptedAfterUnregister: true,
                    approvalGeneration: expectedGeneration,
                    onUnregistered: onUnregistered
                )
                switch retryReplace {
                case .registered:
                    let postRetryStatus = await helperClient.registrationStatus()
                    guard postRetryStatus == .enabled else {
                        return postRetryStatus == .requiresApproval
                            ? .requiresApproval(needsStaleJobCleanup: false)
                            : .unavailable
                    }
                case .requiresApproval:
                    return .requiresApproval(needsStaleJobCleanup: false)
                case .cancelled:
                    return .cancelled
                case .failed:
                    return .unavailable
                }
            }
        }
    }

    private func awaitHelperReadiness(
        timeout: Duration,
        approvalGeneration expectedGeneration: UInt64?,
        recheckEnabledAfterPing: Bool
    ) async -> ReadinessOutcome {
        await withDeadline(timeout: timeout) { hasTimeRemaining in
            while true {
                guard !self.isStopping, !Task.isCancelled else { return .cancelled }
                if let expectedGeneration, self.approvalGeneration != expectedGeneration {
                    return .cancelled
                }
                switch await self.tryPingHelper() {
                case .valid:
                    guard !self.isStopping, !Task.isCancelled else { return .cancelled }
                    if let expectedGeneration, self.approvalGeneration != expectedGeneration {
                        return .cancelled
                    }
                    if recheckEnabledAfterPing {
                        let confirmedStatus = await self.helperClient.registrationStatus()
                        guard !self.isStopping, !Task.isCancelled else { return .cancelled }
                        if let expectedGeneration, self.approvalGeneration != expectedGeneration {
                            return .cancelled
                        }
                        switch confirmedStatus {
                        case .enabled:
                            return .ready
                        case .requiresApproval:
                            return .requiresApproval(needsStaleJobCleanup: false)
                        case .notRegistered, .notFound:
                            return .unavailable
                        }
                    }
                    return .ready
                case .mismatch:
                    return .mismatch
                case .unreachable:
                    guard !self.isStopping, !Task.isCancelled else { return .cancelled }
                    if let expectedGeneration, self.approvalGeneration != expectedGeneration {
                        return .cancelled
                    }
                    let currentStatus = await self.helperClient.registrationStatus()
                    guard !self.isStopping, !Task.isCancelled else { return .cancelled }
                    if let expectedGeneration, self.approvalGeneration != expectedGeneration {
                        return .cancelled
                    }
                    switch currentStatus {
                    case .enabled:
                        break
                    case .requiresApproval:
                        return .requiresApproval(needsStaleJobCleanup: true)
                    case .notRegistered, .notFound:
                        return .unavailable
                    }
                    guard hasTimeRemaining() else { return .unavailable }
                    let slept = await self.sleepCancelably(
                        for: self.readinessPollInterval,
                        approvalGeneration: expectedGeneration
                    )
                    guard slept else { return .cancelled }
                }
            }
        }
    }

    private func replaceRegistration(
        unregisterFirst: Bool,
        repairIfInterruptedAfterUnregister: Bool,
        approvalGeneration expectedGeneration: UInt64?,
        onUnregistered: () -> Void = {}
    ) async -> ReplaceRegistrationOutcome {
        func isInterrupted() -> Bool {
            if isStopping || Task.isCancelled { return true }
            if let expectedGeneration, approvalGeneration != expectedGeneration { return true }
            return false
        }

        guard !isInterrupted() else { return .cancelled }

        var didUnregister = false
        if unregisterFirst {
            didUnregister = true
            onUnregistered()
            do throws(HelperClientError) {
                try await helperClient.unregister()
            } catch {
                Log.app.warning(
                    "helper unregister during registration replace failed (continuing): \(Self.logDescription(error), privacy: .public)"
                )
            }
            if isInterrupted() {
                if repairIfInterruptedAfterUnregister {
                    await repairRegistrationAfterInterruptedUnregister()
                }
                return .cancelled
            }
        }

        let outcome: ReplaceRegistrationOutcome = await withDeadline(timeout: registerRetryTimeout) {
            hasTimeRemaining in
            while true {
                if isInterrupted() {
                    return .cancelled
                }
                do throws(HelperClientError) {
                    try await self.helperClient.register()
                    return .registered
                } catch .notApproved {
                    return .requiresApproval
                } catch {
                    if isInterrupted() {
                        return .cancelled
                    }
                    let currentStatus = await self.helperClient.registrationStatus()
                    if isInterrupted() {
                        return .cancelled
                    }
                    guard hasTimeRemaining() else {
                        Log.app.error(
                            "helper registration failed with status \(String(describing: currentStatus), privacy: .public): \(Self.logDescription(error), privacy: .public)"
                        )
                        return .failed
                    }
                    let slept = await self.sleepCancelably(
                        for: self.registerRetryInterval,
                        approvalGeneration: expectedGeneration
                    )
                    guard slept else { return .cancelled }
                }
            }
        }

        if outcome == .cancelled, didUnregister, repairIfInterruptedAfterUnregister {
            await repairRegistrationAfterInterruptedUnregister()
        }
        return outcome
    }

    /// Bounded uncancelled repair invoked only if cancellation/shutdown interrupts `replaceRegistration`
    /// AFTER `unregister()` has already run on a previously `.enabled` helper, so the approved daemon
    /// is not orphaned in `.notRegistered` across the next launch.
    private func repairRegistrationAfterInterruptedUnregister() async {
        let repairBudget = min(registerRetryTimeout, .seconds(2))
        await runUncancelledOnMainActor {
            let remainingDuration = self.clock.makeRemainingDurationProvider(timeout: repairBudget)
            var attempt = 0
            while true {
                if attempt > 0, remainingDuration() <= .zero {
                    Log.app.warning("interrupted helper re-registration repair exhausted budget before retry")
                    return
                }
                attempt += 1
                do throws(HelperClientError) {
                    try await self.helperClient.register()
                    return
                } catch .notApproved {
                    return
                } catch {
                    let remaining = remainingDuration()
                    guard remaining > .zero else {
                        Log.app.warning(
                            "interrupted helper re-registration repair exhausted budget: \(Self.logDescription(error), privacy: .public)"
                        )
                        return
                    }
                    let sleepDuration = min(self.registerRetryInterval, remaining)
                    do {
                        try await self.clock.sleep(for: sleepDuration)
                    } catch {
                        return
                    }
                }
            }
        }
    }

    private func awaitHelperApproval(generation myGen: UInt64) async -> ApprovalOutcome {
        isAwaitingHelperApproval = true
        notice = .awaitingHelperApproval

        // Subscribe BEFORE opening Login Items so we never miss a fast System Settings close.
        // Only wake the 500 ms polling sleep (never the 200 ms post-close settle sleep).
        let terminations = systemSettingsMonitor.systemSettingsTerminations
        let didObserveTermination = OSAllocatedUnfairLock(initialState: false)
        let pollSleepFlag = ApprovalPollSleepFlag()
        let terminationTask = Task { @MainActor [weak self] in
            for await _ in terminations {
                didObserveTermination.withLock { $0 = true }
                if let self, !self.isStopping, self.approvalGeneration == myGen,
                    pollSleepFlag.isWaitingInPollSleep
                {
                    self.cancelActiveSleep()
                }
                break
            }
        }
        defer { terminationTask.cancel() }

        Log.app.info("waiting for helper approval in System Settings › Login Items")
        await helperClient.openLoginItemsSettings()
        guard !isStopping, !Task.isCancelled, approvalGeneration == myGen else {
            if notice == .awaitingHelperApproval { notice = nil }
            return .cancelled
        }

        var sawSystemSettingsRunning =
            systemSettingsMonitor.isSystemSettingsRunning || didObserveTermination.withLock { $0 }

        return await withDeadline(timeout: approvalTimeout) { hasTimeRemaining in
            while true {
                guard !self.isStopping, !Task.isCancelled, self.approvalGeneration == myGen else {
                    if self.notice == .awaitingHelperApproval { self.notice = nil }
                    return .cancelled
                }
                let currentStatus = await self.helperClient.registrationStatus()
                guard !self.isStopping, !Task.isCancelled, self.approvalGeneration == myGen else {
                    if self.notice == .awaitingHelperApproval { self.notice = nil }
                    return .cancelled
                }
                switch currentStatus {
                case .enabled:
                    return .approved
                case .requiresApproval:
                    let currentlyRunning = self.systemSettingsMonitor.isSystemSettingsRunning
                    let terminated = didObserveTermination.withLock { $0 }
                    if currentlyRunning || terminated {
                        sawSystemSettingsRunning = true
                    }

                    if terminated || (sawSystemSettingsRunning && !currentlyRunning) {
                        // Stop the termination observer before the 200 ms settle sleep so a delayed
                        // `didTerminateApplicationNotification` can never cancel our final status check.
                        terminationTask.cancel()
                        let graceSlept = await self.sleepCancelably(
                            for: self.approvalCloseGraceInterval,
                            approvalGeneration: myGen
                        )
                        guard graceSlept else {
                            if self.notice == .awaitingHelperApproval { self.notice = nil }
                            return .cancelled
                        }
                        let finalStatus = await self.helperClient.registrationStatus()
                        guard !self.isStopping, !Task.isCancelled, self.approvalGeneration == myGen else {
                            if self.notice == .awaitingHelperApproval { self.notice = nil }
                            return .cancelled
                        }
                        switch finalStatus {
                        case .enabled:
                            return .approved
                        case .requiresApproval:
                            Log.app.info(
                                "System Settings closed without enabling helper; stopping approval wait"
                            )
                            return .declined
                        case .notFound, .notRegistered:
                            return .unavailable
                        }
                    }

                    guard hasTimeRemaining() else {
                        return .declined
                    }
                    pollSleepFlag.isWaitingInPollSleep = true
                    let slept = await self.sleepCancelably(
                        for: self.approvalPollInterval,
                        approvalGeneration: myGen
                    )
                    pollSleepFlag.isWaitingInPollSleep = false
                    if !slept {
                        // Distinguish wake-up caused by System Settings termination from user cancel/quit.
                        if !self.isStopping, !Task.isCancelled, self.approvalGeneration == myGen,
                            didObserveTermination.withLock({ $0 })
                        {
                            sawSystemSettingsRunning = true
                            continue
                        }
                        if self.notice == .awaitingHelperApproval { self.notice = nil }
                        return .cancelled
                    }
                case .notFound, .notRegistered:
                    return .unavailable
                }
            }
        }
    }

    private func waitForSystemProxyAdoption(port: UInt16) async -> ProxyAdoptionOutcome {
        guard !isStopping, !Task.isCancelled else { return .cancelled }
        // Subscribe BEFORE checking currentSnapshot() so a configd update cannot slip between them.
        let changes = systemProxyMonitor.changes
        let host = Self.loopbackHost
        if let snapshot = systemProxyMonitor.currentSnapshot(),
            snapshot.matchesApplied(host: host, port: port)
        {
            return .adopted
        }
        let monitor = systemProxyMonitor
        let timeout = proxyAdoptionTimeout
        let timeoutTask = Task { @MainActor [weak self] () -> ProxyAdoptionOutcome in
            guard let self else { return .cancelled }
            let slept = await self.sleepCancelably(for: timeout)
            guard slept, !self.isStopping, !Task.isCancelled else {
                return .cancelled
            }
            if let snapshot = monitor.currentSnapshot(),
                snapshot.matchesApplied(host: host, port: port)
            {
                return .adopted
            }
            return .timedOut
        }
        defer { timeoutTask.cancel() }

        return await withTaskGroup(of: ProxyAdoptionOutcome?.self) { group in
            group.addTask {
                for await snapshot in changes {
                    if Task.isCancelled {
                        return .cancelled
                    }
                    if let snapshot, snapshot.matchesApplied(host: host, port: port) {
                        return .adopted
                    }
                }
                return nil
            }
            group.addTask {
                await withTaskCancellationHandler {
                    await timeoutTask.value
                } onCancel: {
                    timeoutTask.cancel()
                }
            }
            while let outcome = await group.next() {
                if let outcome {
                    group.cancelAll()
                    return outcome
                }
            }
            return .cancelled
        }
    }

    private func tryPingHelper() async -> PingAttempt {
        guard !isStopping, !Task.isCancelled else { return .unreachable }
        do throws(HelperClientError) {
            let info = try await helperClient.ping()
            if info.matches(
                expectedProtocolVersion: HelperPingInfo.expectedProtocolVersion,
                expectedHostAppBundlePath: expectedHostAppBundlePath
            ) {
                return .valid
            }
            Log.app.warning(
                "helper ping mismatch (version=\(info.protocolVersion, privacy: .public), hostApp=\(info.hostAppBundlePath ?? "<nil>", privacy: .public), expected=\(self.expectedHostAppBundlePath ?? "<any>", privacy: .public))"
            )
            return .mismatch
        } catch {
            Log.app.debug("helper ping failed: \(Self.logDescription(error), privacy: .public)")
            return .unreachable
        }
    }

    private func clearHelperNoticeIfNeeded() {
        switch notice {
        case .awaitingHelperApproval, .helperUnavailable, .systemProxyApprovalDeclined, .tunApprovalDeclined:
            notice = nil
        case .coreNotRunning, .systemProxyFailed, .tunFailed, nil:
            break
        }
    }

    private func republishTUNDNSAfterRecoveryIfNeeded() async {
        guard !isStopping, isTUNActive, case .running(let info) = coreStateProvider(), info.tunEnabled else { return }
        await publishAndVerifyTUN(info)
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

    private func sleepCancelably(
        for duration: Duration,
        approvalGeneration expectedGeneration: UInt64? = nil
    ) async -> Bool {
        guard !isStopping, !Task.isCancelled else { return false }
        if let expectedGeneration, approvalGeneration != expectedGeneration { return false }
        guard duration > .zero else { return true }

        let clock = self.clock
        let sleepTask = Task {
            try await clock.sleep(for: duration)
        }
        let previous = activeSleepTask.withLock { current -> Task<Void, any Error>? in
            let old = current
            current = sleepTask
            return old
        }
        previous?.cancel()

        defer {
            activeSleepTask.withLock { current in
                if current == sleepTask {
                    current = nil
                }
            }
            sleepTask.cancel()
        }

        return await withTaskCancellationHandler {
            do {
                try await sleepTask.value
            } catch {
                return false
            }
            guard !self.isStopping, !Task.isCancelled else { return false }
            if let expectedGeneration, self.approvalGeneration != expectedGeneration { return false }
            return true
        } onCancel: {
            sleepTask.cancel()
        }
    }

    private func cancelActiveReadiness() {
        let task = activeReadinessTask.withLock { current -> Task<HelperReadiness, Never>? in
            let old = current
            current = nil
            return old
        }
        task?.cancel()
    }

    private func cancelActiveSleep() {
        let task = activeSleepTask.withLock { current -> Task<Void, any Error>? in
            let old = current
            current = nil
            return old
        }
        task?.cancel()
    }

    private func withDeadline<R>(
        timeout: Duration,
        body: @MainActor (_ hasTimeRemaining: @MainActor () -> Bool) async -> R
    ) async -> R {
        let hasTimeRemaining = clock.makeRemainingTimeChecker(timeout: timeout)
        return await body { hasTimeRemaining() }
    }

    private func runUncancelledOnMainActor(_ operation: @escaping @MainActor () async -> Void) async {
        let task = Task { @MainActor in
            await operation()
        }
        await task.value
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

    private func performSerialized(
        allowDuringShutdown: Bool = false,
        _ operation: @MainActor () async -> Void
    ) async {
        let waiterID = UUID()
        let queueLock = mutationQueue
        let acquired = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let immediate: Bool? = queueLock.withLock { state in
                    if state.isDeallocated || (!allowDuringShutdown && (state.isStopping || Task.isCancelled)) {
                        return false
                    }
                    if !state.isMutating {
                        state.isMutating = true
                        return true
                    }
                    state.waiters.append(
                        MutationQueueState.Waiter(
                            id: waiterID,
                            allowDuringShutdown: allowDuringShutdown,
                            continuation: continuation
                        )
                    )
                    return nil
                }
                if let immediate {
                    continuation.resume(returning: immediate)
                }
            }
        } onCancel: {
            guard !allowDuringShutdown else { return }
            let cancelled = queueLock.withLock { state -> CheckedContinuation<Bool, Never>? in
                guard let index = state.waiters.firstIndex(where: { $0.id == waiterID }) else {
                    return nil
                }
                return state.waiters.remove(at: index).continuation
            }
            cancelled?.resume(returning: false)
        }
        guard acquired else { return }
        defer {
            let nextWaiter = queueLock.withLock { state -> CheckedContinuation<Bool, Never>? in
                if state.isDeallocated {
                    state.isMutating = false
                    return nil
                }
                if state.waiters.isEmpty {
                    state.isMutating = false
                    return nil
                }
                return state.waiters.removeFirst().continuation
            }
            nextWaiter?.resume(returning: true)
        }
        guard allowDuringShutdown || (!isStopping && !Task.isCancelled) else { return }
        await operation()
    }

    private func coreFailureSummary() -> String {
        if case .failed(let failure) = coreStateProvider() {
            switch failure {
            case .process(.launchFailed(let detail)):
                return detail
            case .process(.helperUnavailable(let error)):
                return Self.logDescription(error)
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

extension Clock where Duration == Swift.Duration {
    fileprivate func makeRemainingTimeChecker(timeout: Swift.Duration) -> @Sendable () -> Bool {
        let deadline = now.advanced(by: timeout)
        return { self.now < deadline }
    }

    fileprivate func makeRemainingDurationProvider(timeout: Swift.Duration) -> @Sendable () -> Swift.Duration {
        let deadline = now.advanced(by: timeout)
        return {
            let current = self.now
            return current < deadline ? current.duration(to: deadline) : .zero
        }
    }
}
