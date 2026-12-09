import AppRoot
import Foundation
import MenuBarFeature
import Mihomo
import Observation
import Platform
import Profiles
import Runtime
import SettingsFeature
import Testing
import os

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TakeoverCoordinatorTests {
    @Test func systemProxyToggleBypassReapplyPortReapplyAndExternalModificationAutoOff() async {
        let preferences = MockPreferencesStore()
        let helper = MockHelperClient(status: .enabled)
        let monitor = MockSystemProxyMonitor()
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process,
                helperClient: helper,
                systemProxyMonitor: monitor
            )
        )

        model.start()
        await waitUntilRunning(model.core)

        // 1. Enable System Proxy.
        await model.takeover.setSystemProxyEnabled(true)
        #expect(model.takeover.isSystemProxyActive)
        #expect(model.isTakingOverTraffic)
        #expect(model.menuBar.isSystemProxyOn)
        #expect(model.menuBar.isTakingOverTraffic)
        #expect(preferences[.systemProxyEnabled])
        #expect(helper.setSystemProxyCalls.count == 1)
        #expect(helper.setSystemProxyCalls[0].host == "127.0.0.1")
        #expect(helper.setSystemProxyCalls[0].mixedPort == 7890)
        #expect(helper.setSystemProxyCalls[0].bypassDomains == BypassNetworkConfig.default.systemProxyBypassEntries)

        // 2. Mutating bypass networks in Settings live-reapplies System Proxy with updated entries.
        model.settings.bypassNetworks.togglePreset(.tailscale)
        while helper.setSystemProxyCalls.count < 2 {
            await Task.yield()
        }
        #expect(helper.setSystemProxyCalls[1].mixedPort == 7890)
        #expect(helper.setSystemProxyCalls[1].bypassDomains.contains("100.64.0.0/10"))
        #expect(helper.setSystemProxyCalls[1].bypassDomains.contains("*.ts.net"))

        // 3. Changing mixedPort and reloading core live-reapplies System Proxy to the new port.
        model.settings.mixedPortText = "7899"
        model.settings.applyPorts()
        while helper.setSystemProxyCalls.count < 3 {
            await Task.yield()
        }
        #expect(helper.setSystemProxyCalls[2].mixedPort == 7899)
        #expect(model.takeover.activeSystemProxyPort == 7899)

        // 4. Matching snapshot does not disable System Proxy.
        let matching = SystemProxySnapshot(
            httpEnabled: true,
            httpHost: "127.0.0.1",
            httpPort: 7899,
            httpsEnabled: true,
            httpsHost: "127.0.0.1",
            httpsPort: 7899,
            socksEnabled: true,
            socksHost: "127.0.0.1",
            socksPort: 7899
        )
        monitor.emit(matching)
        await Task.yield()
        #expect(model.takeover.isSystemProxyActive)
        #expect(helper.restoreSystemProxyCount == 0)

        // 5. Non-matching external proxy change turns System Proxy OFF, clears pref, and calls restoreSystemProxy.
        let thirdParty = SystemProxySnapshot(
            httpEnabled: true,
            httpHost: "127.0.0.1",
            httpPort: 10808,
            httpsEnabled: true,
            httpsHost: "127.0.0.1",
            httpsPort: 10808,
            socksEnabled: true,
            socksHost: "127.0.0.1",
            socksPort: 10808
        )
        monitor.emit(thirdParty)
        while model.takeover.isSystemProxyActive || helper.restoreSystemProxyCount == 0 {
            await Task.yield()
        }
        #expect(!model.takeover.isSystemProxyActive)
        #expect(!preferences[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 1)

        await model.stop()
    }

    @Test func wakeLifecycleRefreshDetectsExternalSystemProxyChangeViaCurrentSnapshot() async {
        let preferences = MockPreferencesStore()
        let lifecycle = MockSystemLifecycleMonitor()
        let helper = MockHelperClient(status: .enabled)
        let monitor = MockSystemProxyMonitor()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences, lifecycle: lifecycle),
                helperClient: helper,
                systemProxyMonitor: monitor
            ),
            lifecycleDebounce: .zero
        )

        model.start()
        await waitUntilRunning(model.core)

        await model.takeover.setSystemProxyEnabled(true)
        #expect(model.takeover.isSystemProxyActive)

        // Simulate external change while asleep (updates currentSnapshot without emitting on stream).
        monitor.snapshot = SystemProxySnapshot()
        lifecycle.emit(.didWake)
        while model.takeover.isSystemProxyActive || helper.restoreSystemProxyCount == 0 {
            await Task.yield()
        }

        #expect(!model.takeover.isSystemProxyActive)
        #expect(!preferences[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 1)

        await model.stop()
    }

    @Test func tunTogglePublishesDNSOrdersClearBeforeDisableReloadAndReappliesBypassRoutes() async {
        let preferences = MockPreferencesStore()
        let order = OSAllocatedUnfairLock(initialState: [String]())
        let helper = MockHelperClient(
            status: .enabled,
            publishDNSHandler: { servers in
                order.withLock { $0.append("publishDNS:\(servers.joined(separator: ","))") }
                return .success(())
            },
            clearDNSHandler: {
                order.withLock { $0.append("clearDNS") }
                return .success(())
            }
        )
        let process = MockCoreProcess { config, ports in
            let isTUN = config.contains("enable: true")
            order.withLock { $0.append("coreStart:tun=\(isTUN)") }
            return .success(
                MockMihomoClient(
                    configs: CoreConfigs(
                        mixedPort: Int(ports.mixed),
                        mode: "rule",
                        logLevel: "warning",
                        allowLan: false,
                        bindAddress: "127.0.0.1",
                        tun: .init(enable: isTUN)
                    )
                )
            )
        }
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process,
                helperClient: helper
            )
        )

        model.start()
        await waitUntilRunning(model.core)

        // 1. Enable TUN Mode -> starts core with tun.enable: true -> publishes 198.18.0.2 DNS.
        await model.takeover.setTUNEnabled(true)
        #expect(model.takeover.isTUNActive)
        #expect(model.isTakingOverTraffic)
        #expect(preferences[.tunEnabled])
        #expect(helper.publishDNSCalls == [["198.18.0.2"]])
        if case .running(let info) = model.core.state {
            #expect(info.tunEnabled)
        } else {
            Issue.record("Expected running core with TUN enabled, got \(model.core.state)")
        }

        // 2. Updating bypass networks reloads TUN core with the new route-exclude-address.
        model.settings.bypassNetworks.togglePreset(.tailscale)
        while process.startCalls.count < 3 || model.takeover.isTUNBusy || order.withLock({ $0.count }) < 4 {
            await Task.yield()
        }
        await waitUntilRunning(model.core)
        #expect(process.startCalls.last?.configuration.contains("100.64.0.0/10") == true)
        #expect(model.takeover.isTUNActive)

        // 3. Disable TUN Mode -> MUST call clearDNS() BEFORE reloading core with TUN off!
        order.withLock { $0.removeAll() }
        await model.takeover.setTUNEnabled(false)
        #expect(!model.takeover.isTUNActive)
        #expect(!preferences[.tunEnabled])
        #expect(order.withLock { $0 } == ["clearDNS", "coreStart:tun=false"])
        if case .running(let info) = model.core.state {
            #expect(!info.tunEnabled)
        } else {
            Issue.record("Expected running core with TUN disabled, got \(model.core.state)")
        }

        await model.stop()
    }

    @Test func tunRollbackOnPublishDNSFailureClearsDNSAndRestoresWorkingCore() async {
        let preferences = MockPreferencesStore()
        let helper = MockHelperClient(
            status: .enabled,
            publishDNSHandler: { _ in
                .failure(.remoteError(code: "dnsFailed", message: "store unavailable"))
            }
        )
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process,
                helperClient: helper
            )
        )

        model.start()
        await waitUntilRunning(model.core)

        await model.takeover.setTUNEnabled(true)
        #expect(!model.takeover.isTUNActive)
        #expect(!preferences[.tunEnabled])
        #expect(helper.clearDNSCount == 1)
        #expect(model.takeover.notice == .tunFailed("store unavailable"))
        // User still retains a working non-TUN core after rollback.
        if case .running(let info) = model.core.state {
            #expect(!info.tunEnabled)
        } else {
            Issue.record("Expected rolled-back running core, got \(model.core.state)")
        }

        await model.stop()
    }

    @Test func helperReadinessGateHandlesNotRegisteredRequiresApprovalAndNotFound() async {
        // Case A: .notRegistered -> register() transitions to .requiresApproval -> opens Login Items, switch stays OFF.
        let helperA = MockHelperClient(status: .notRegistered)
        helperA.registerHandler = { [weak helperA] in
            helperA?.status = .requiresApproval
            return .failure(.notApproved)
        }
        let modelA = AppModel(services: .mock(helperClient: helperA))
        modelA.start()
        await waitUntilRunning(modelA.core)

        await modelA.takeover.setSystemProxyEnabled(true)
        #expect(helperA.registerCount == 1)
        #expect(helperA.openLoginItemsSettingsCount == 1)
        #expect(helperA.setSystemProxyCalls.isEmpty)
        #expect(!modelA.takeover.isSystemProxyActive)
        #expect(modelA.takeover.notice == .requiresHelperApproval)
        await modelA.stop()

        // Case B: .requiresApproval -> does not call register(), opens Login Items, switch stays OFF.
        let helperB = MockHelperClient(status: .requiresApproval)
        let modelB = AppModel(services: .mock(helperClient: helperB))
        modelB.start()
        await waitUntilRunning(modelB.core)

        await modelB.takeover.setTUNEnabled(true)
        #expect(helperB.registerCount == 0)
        #expect(helperB.openLoginItemsSettingsCount == 1)
        #expect(!modelB.takeover.isTUNActive)
        #expect(modelB.takeover.notice == .requiresHelperApproval)
        await modelB.stop()

        // Case C: .notFound -> keeps switch OFF, surfaces error without opening Login Items.
        let helperC = MockHelperClient(status: .notFound)
        let modelC = AppModel(services: .mock(helperClient: helperC))
        modelC.start()
        await waitUntilRunning(modelC.core)

        await modelC.takeover.setSystemProxyEnabled(true)
        #expect(helperC.registerCount == 0)
        #expect(helperC.openLoginItemsSettingsCount == 0)
        #expect(!modelC.takeover.isSystemProxyActive)
        #expect(modelC.takeover.notice == .helperUnavailable)
        await modelC.stop()
    }

    @Test func q9StartupRestoresPersistedTakeoverWhenHelperEnabledAndNeverAutoRegistersWhenUnapproved() async {
        // 1. Enabled helper restores both TUN (in initial core start) and System Proxy.
        let prefsEnabled = MockPreferencesStore(values: [
            "takeover.systemProxyEnabled": true,
            "takeover.tunEnabled": true,
        ])
        let helperEnabled = MockHelperClient(status: .enabled)
        let processEnabled = MockCoreProcess()
        let modelEnabled = AppModel(
            services: .mock(
                platform: .mock(preferences: prefsEnabled),
                coreProcess: processEnabled,
                helperClient: helperEnabled
            )
        )

        modelEnabled.start()
        while !modelEnabled.takeover.isSystemProxyActive || !modelEnabled.takeover.isTUNActive {
            await Task.yield()
        }
        #expect(processEnabled.startCalls.count == 1)
        #expect(helperEnabled.publishDNSCalls == [["198.18.0.2"]])
        #expect(helperEnabled.setSystemProxyCalls.count == 1)
        #expect(helperEnabled.registerCount == 0)
        #expect(helperEnabled.openLoginItemsSettingsCount == 0)
        await modelEnabled.stop()

        // 2. Helper requiring approval on startup NEVER calls register() or openLoginItemsSettings().
        let prefsApproval = MockPreferencesStore(values: [
            "takeover.systemProxyEnabled": true,
            "takeover.tunEnabled": true,
        ])
        let helperApproval = MockHelperClient(status: .requiresApproval)
        let modelApproval = AppModel(
            services: .mock(
                platform: .mock(preferences: prefsApproval),
                helperClient: helperApproval
            )
        )

        modelApproval.start()
        await waitUntilRunning(modelApproval.core)

        #expect(helperApproval.registerCount == 0)
        #expect(helperApproval.openLoginItemsSettingsCount == 0)
        #expect(helperApproval.setSystemProxyCalls.isEmpty)
        #expect(helperApproval.publishDNSCalls.isEmpty)
        #expect(!modelApproval.takeover.isSystemProxyActive)
        #expect(!modelApproval.takeover.isTUNActive)
        #expect(modelApproval.takeover.notice == .requiresHelperApproval)
        await modelApproval.stop()

        // 3. Helper .notRegistered on startup NEVER calls register() or openLoginItemsSettings()
        //    and surfaces .helperUnavailable notice (M5).
        let prefsUnregistered = MockPreferencesStore(values: [
            "takeover.systemProxyEnabled": true
        ])
        let helperUnregistered = MockHelperClient(status: .notRegistered)
        let modelUnregistered = AppModel(
            services: .mock(
                platform: .mock(preferences: prefsUnregistered),
                helperClient: helperUnregistered
            )
        )

        modelUnregistered.start()
        await waitUntilRunning(modelUnregistered.core)

        #expect(helperUnregistered.registerCount == 0)
        #expect(helperUnregistered.openLoginItemsSettingsCount == 0)
        #expect(!modelUnregistered.takeover.isSystemProxyActive)
        #expect(modelUnregistered.takeover.notice == .helperUnavailable)
        await modelUnregistered.stop()

        // 4. Helper .notFound on startup NEVER calls register() or openLoginItemsSettings()
        //    and surfaces .helperUnavailable notice (M5).
        let prefsNotFound = MockPreferencesStore(values: [
            "takeover.tunEnabled": true
        ])
        let helperNotFound = MockHelperClient(status: .notFound)
        let modelNotFound = AppModel(
            services: .mock(
                platform: .mock(preferences: prefsNotFound),
                helperClient: helperNotFound
            )
        )

        modelNotFound.start()
        await waitUntilRunning(modelNotFound.core)

        #expect(helperNotFound.registerCount == 0)
        #expect(helperNotFound.openLoginItemsSettingsCount == 0)
        #expect(!modelNotFound.takeover.isTUNActive)
        #expect(modelNotFound.takeover.notice == .helperUnavailable)
        await modelNotFound.stop()

        // 5. Helper .enabled whose ping() fails on startup surfaces .helperUnavailable without registering.
        let prefsPingFail = MockPreferencesStore(values: [
            "takeover.systemProxyEnabled": true
        ])
        let helperPingFail = MockHelperClient(
            status: .enabled,
            pingHandler: { .failure(.connectionInterrupted) }
        )
        let modelPingFail = AppModel(
            services: .mock(
                platform: .mock(preferences: prefsPingFail),
                helperClient: helperPingFail
            )
        )

        modelPingFail.start()
        await waitUntilRunning(modelPingFail.core)

        #expect(helperPingFail.registerCount == 0)
        #expect(helperPingFail.openLoginItemsSettingsCount == 0)
        #expect(!modelPingFail.takeover.isSystemProxyActive)
        #expect(modelPingFail.takeover.notice == .helperUnavailable)
        await modelPingFail.stop()
    }

    @Test func q10QuitTeardownClearsDNSAndRestoresProxyBeforeStoppingCoreWhilePreservingPreferences() async {
        let preferences = MockPreferencesStore()
        let quitTrace = OSAllocatedUnfairLock(initialState: [String]())
        let helper = MockHelperClient(
            status: .enabled,
            restoreSystemProxyHandler: {
                quitTrace.withLock { $0.append("restoreSystemProxy") }
                return .success(())
            },
            clearDNSHandler: {
                quitTrace.withLock { $0.append("clearDNS") }
                return .success(())
            }
        )
        let process = MockCoreProcess(
            stopHandler: {
                quitTrace.withLock { $0.append("coreStop") }
            }
        )
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process,
                helperClient: helper
            )
        )

        model.start()
        await waitUntilRunning(model.core)

        await model.takeover.setTUNEnabled(true)
        await model.takeover.setSystemProxyEnabled(true)
        #expect(model.takeover.isTUNActive)
        #expect(model.takeover.isSystemProxyActive)
        #expect(preferences[.tunEnabled])
        #expect(preferences[.systemProxyEnabled])

        quitTrace.withLock { $0.removeAll() }
        await model.stop()

        // Mandatory Q10 = A teardown order: clearDNS -> restoreSystemProxy -> coreStop.
        #expect(quitTrace.withLock { $0 } == ["clearDNS", "restoreSystemProxy", "coreStop"])
        #expect(!model.takeover.isTUNActive)
        #expect(!model.takeover.isSystemProxyActive)
        // Preferences remain true so Q9 restores them on next launch.
        #expect(preferences[.tunEnabled])
        #expect(preferences[.systemProxyEnabled])
    }

    @Test func coreFailureRestoresSystemProxyClearsDNSClearsPreferencesAndSetsNotice() async {
        let preferences = MockPreferencesStore()
        let helper = MockHelperClient(status: .enabled)
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process,
                helperClient: helper
            )
        )

        model.start()
        await waitUntilRunning(model.core)

        await model.takeover.setTUNEnabled(true)
        await model.takeover.setSystemProxyEnabled(true)
        #expect(model.takeover.isTUNActive)
        #expect(model.takeover.isSystemProxyActive)
        #expect(preferences[.tunEnabled])
        #expect(preferences[.systemProxyEnabled])

        // Next core start fails (e.g., port conflict / launch failure during reload).
        process.startHandler = { _, _ in
            .failure(.launchFailed("mihomo crashed"))
        }
        await model.reloadCore()

        #expect(!model.takeover.isTUNActive)
        #expect(!model.takeover.isSystemProxyActive)
        #expect(model.takeover.activeSystemProxyPort == nil)
        #expect(!preferences[.tunEnabled])
        #expect(!preferences[.systemProxyEnabled])
        #expect(helper.clearDNSCount == 1)
        #expect(helper.restoreSystemProxyCount == 1)
        #expect(model.takeover.notice == .tunFailed("mihomo crashed"))

        // Also verify direct unexpected core.stop() while only System Proxy is active reconciles automatically.
        process.startHandler = nil
        await model.reloadCore()
        await waitUntilRunning(model.core)
        await model.takeover.setSystemProxyEnabled(true)
        #expect(model.takeover.isSystemProxyActive)
        #expect(preferences[.systemProxyEnabled])

        await model.core.stop()
        while model.takeover.isSystemProxyActive || helper.restoreSystemProxyCount < 2 {
            await Task.yield()
        }
        #expect(!model.takeover.isSystemProxyActive)
        #expect(!preferences[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 2)
        #expect(model.takeover.notice == .systemProxyFailed(""))

        // Also verify .running(tunEnabled: false) when isTUNActive clears DNS, pref, and sets .tunFailed.
        await model.reloadCore()
        await waitUntilRunning(model.core)
        await model.takeover.setTUNEnabled(true)
        #expect(model.takeover.isTUNActive)
        #expect(preferences[.tunEnabled])

        // Simulate core running with tunEnabled == false via a custom coordinator check.
        process.startHandler = { _, ports in
            .success(
                MockMihomoClient(
                    configs: CoreConfigs(
                        mixedPort: Int(ports.mixed),
                        mode: "rule",
                        logLevel: "warning",
                        allowLan: false,
                        bindAddress: "127.0.0.1",
                        tun: .init(enable: false)
                    )
                )
            )
        }
        // Apply directly without TUN and trigger handleCoreReloadCompleted.
        await model.core.apply(
            profile: .standby,
            settings: CoreSettings(mixedPort: 7890, controllerPort: 9090, mode: .rule, tun: nil)
        )
        await model.takeover.handleCoreReloadCompleted()
        #expect(!model.takeover.isTUNActive)
        #expect(!preferences[.tunEnabled])
        #expect(helper.clearDNSCount == 2)
        #expect(model.takeover.notice == .tunFailed(""))

        await model.stop()
    }

    @Test func wakeHealthCheckDetectsDeadCoreAndReconcilesTakeover() async {
        let preferences = MockPreferencesStore()
        let lifecycle = MockSystemLifecycleMonitor()
        let helper = MockHelperClient(status: .enabled)
        let client = MockMihomoClient(
            configs: CoreConfigs(
                mixedPort: 7890,
                mode: "rule",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            )
        )
        let process = MockCoreProcess(defaultClient: client)
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences, lifecycle: lifecycle),
                coreProcess: process,
                helperClient: helper
            ),
            lifecycleDebounce: .zero
        )

        model.start()
        await waitUntilRunning(model.core)
        await model.takeover.setSystemProxyEnabled(true)
        #expect(model.takeover.isSystemProxyActive)

        // Core died while Mac was asleep: GET /configs now fails with .unreachable.
        client.configsHandler = { .failure(.unreachable("connection refused")) }
        lifecycle.emit(.didWake)
        while model.takeover.isSystemProxyActive || helper.restoreSystemProxyCount == 0 {
            await Task.yield()
        }

        if case .failed = model.core.state {
            // Expected core failure state.
        } else {
            Issue.record("Expected failed core state after unreachable wake health check, got \(model.core.state)")
        }
        #expect(!model.takeover.isSystemProxyActive)
        #expect(!preferences[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 1)
        #expect(model.takeover.notice == .systemProxyFailed("connection refused"))

        await model.stop()
    }

    @Test func ambiguousXPCFailureOnSetSystemProxyTriggersCompensatingRestoreAndSafeQuit() async {
        // Case A: connectionInterrupted on setSystemProxy -> compensating restore succeeds immediately.
        let helperA = MockHelperClient(
            status: .enabled,
            setSystemProxyHandler: { _, _, _ in .failure(.connectionInterrupted) }
        )
        let modelA = AppModel(services: .mock(helperClient: helperA))
        modelA.start()
        await waitUntilRunning(modelA.core)

        await modelA.takeover.setSystemProxyEnabled(true)
        #expect(!modelA.takeover.isSystemProxyActive)
        #expect(helperA.restoreSystemProxyCount == 1)
        #expect(modelA.takeover.notice == .systemProxyFailed("connection interrupted"))
        // Since compensating restore succeeded, quit does not need to call restore again.
        await modelA.stop()
        #expect(helperA.restoreSystemProxyCount == 1)

        // Case B: both setSystemProxy AND compensating restore fail -> teardownOnQuit STILL retries restore.
        let failRestore = OSAllocatedUnfairLock(initialState: true)
        let helperB = MockHelperClient(
            status: .enabled,
            setSystemProxyHandler: { _, _, _ in .failure(.unavailable) },
            restoreSystemProxyHandler: {
                if failRestore.withLock({ $0 }) {
                    return .failure(.connectionInterrupted)
                }
                return .success(())
            }
        )
        let modelB = AppModel(services: .mock(helperClient: helperB))
        modelB.start()
        await waitUntilRunning(modelB.core)

        await modelB.takeover.setSystemProxyEnabled(true)
        #expect(!modelB.takeover.isSystemProxyActive)
        #expect(helperB.restoreSystemProxyCount == 1)

        // Helper recovers before quit: teardownOnQuit must still call restoreSystemProxy because mutation wasn't cleared.
        failRestore.withLock { $0 = false }
        await modelB.stop()
        #expect(helperB.restoreSystemProxyCount == 2)
    }

    @Test func staleOrNilExternalProxySnapshotsDoNotCauseFalsePositiveAutoOff() async {
        let preferences = MockPreferencesStore()
        let helper = MockHelperClient(status: .enabled)
        let matching = SystemProxySnapshot(
            httpEnabled: true,
            httpHost: "127.0.0.1",
            httpPort: 7890,
            httpsEnabled: true,
            httpsHost: "127.0.0.1",
            httpsPort: 7890,
            socksEnabled: true,
            socksHost: "127.0.0.1",
            socksPort: 7890
        )
        let staleMismatch = SystemProxySnapshot(
            httpEnabled: true,
            httpHost: "127.0.0.1",
            httpPort: 10808,
            httpsEnabled: true,
            httpsHost: "127.0.0.1",
            httpsPort: 10808,
            socksEnabled: true,
            socksHost: "127.0.0.1",
            socksPort: 10808
        )
        let monitor = MockSystemProxyMonitor(initialSnapshot: matching)
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                helperClient: helper,
                systemProxyMonitor: monitor
            )
        )

        model.start()
        await waitUntilRunning(model.core)
        await model.takeover.setSystemProxyEnabled(true)
        #expect(model.takeover.isSystemProxyActive)

        // 1. Transient nil snapshot on stream must NOT auto-off.
        monitor.emit(nil)
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(model.takeover.isSystemProxyActive)
        #expect(preferences[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 0)

        // 2. Stale mismatched snapshot queued on stream while live currentSnapshot() already matches Mew must NOT auto-off.
        monitor.emit(staleMismatch)
        monitor.snapshot = matching
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(model.takeover.isSystemProxyActive)
        #expect(preferences[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 0)

        // 3. Confirmed non-nil mismatch (both stream and currentSnapshot() disagree with Mew) DOES auto-off.
        monitor.emit(staleMismatch)
        while model.takeover.isSystemProxyActive || helper.restoreSystemProxyCount == 0 {
            await Task.yield()
        }
        #expect(!model.takeover.isSystemProxyActive)
        #expect(!preferences[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 1)

        await model.stop()
    }

    @Test func concurrentReloadCoreAndSetTUNEnabledSerializeCleanlyAndCancelledRestoreAborts() async {
        let preferences = MockPreferencesStore()
        let helper = MockHelperClient(status: .enabled)
        let inFlightStarts = OSAllocatedUnfairLock(initialState: 0)
        let maxConcurrentStarts = OSAllocatedUnfairLock(initialState: 0)
        let firstStartGate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let firstStartEntered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let gateArmed = OSAllocatedUnfairLock(initialState: false)

        let process = MockCoreProcess { config, ports in
            let current = inFlightStarts.withLock { value -> Int in
                value += 1
                return value
            }
            maxConcurrentStarts.withLock { $0 = max($0, current) }
            defer {
                inFlightStarts.withLock { $0 -= 1 }
            }

            if gateArmed.withLock({ armed -> Bool in
                guard armed else { return false }
                armed = false
                return true
            }) {
                await withCheckedContinuation { continuation in
                    firstStartGate.withLock { $0 = continuation }
                    firstStartEntered.withLock { $0.take() }?.resume()
                }
            }

            let isTUN = config.contains("enable: true")
            return .success(
                MockMihomoClient(
                    configs: CoreConfigs(
                        mixedPort: Int(ports.mixed),
                        mode: "rule",
                        logLevel: "warning",
                        allowLan: false,
                        bindAddress: "127.0.0.1",
                        tun: .init(enable: isTUN)
                    )
                )
            )
        }

        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process,
                helperClient: helper
            )
        )
        model.start()
        await waitUntilRunning(model.core)

        // Arm the start gate, kick off reloadCore(), and concurrently invoke setTUNEnabled(true).
        gateArmed.withLock { $0 = true }
        let enteredWait = Task {
            await withCheckedContinuation { continuation in
                if firstStartGate.withLock({ $0 != nil }) {
                    continuation.resume()
                } else {
                    firstStartEntered.withLock { $0 = continuation }
                }
            }
        }
        let reloadTask = Task { await model.reloadCore() }
        await enteredWait.value

        let tunTask = Task { await model.takeover.setTUNEnabled(true) }
        for _ in 0..<5 {
            await Task.yield()
        }
        // Release reloadCore's core start; setTUNEnabled(true) must serialize strictly after it.
        firstStartGate.withLock { $0.take() }?.resume()
        await reloadTask.value
        await tunTask.value

        #expect(maxConcurrentStarts.withLock { $0 } == 1)
        #expect(model.takeover.isTUNActive)
        #expect(preferences[.tunEnabled])
        if case .running(let info) = model.core.state {
            #expect(info.tunEnabled)
        } else {
            Issue.record("Expected running core with TUN enabled, got \(model.core.state)")
        }
        await model.stop()

        // Cancelled restoreOnStartup() aborts cleanly before applying System Proxy or TUN.
        let cancelledPrefs = MockPreferencesStore(values: [
            "takeover.systemProxyEnabled": true,
            "takeover.tunEnabled": true,
        ])
        let pingEntered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let pingGate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let helperCancel = MockHelperClient(
            status: .enabled,
            pingHandler: {
                await withCheckedContinuation { continuation in
                    pingGate.withLock { $0 = continuation }
                    pingEntered.withLock { $0.take() }?.resume()
                }
                return .success(
                    HelperPingInfo(
                        protocolVersion: 1,
                        helperPID: 4242,
                        bundleIdentifier: "io.github.jojojotarou.mew",
                        hostAppBundlePath: "/Applications/Mew.app"
                    )
                )
            }
        )
        let processCancel = MockCoreProcess()
        let coordinator = TakeoverCoordinator(
            helperClient: helperCancel,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: cancelledPrefs,
            coreState: { .stopped },
            reloadCoreWithTUN: { _ in
                _ = try? await processCancel.start(
                    configuration: "",
                    ports: CorePorts(mixed: 7890, controller: 9090)
                )
            }
        )

        let waitPing = Task {
            await withCheckedContinuation { continuation in
                if pingGate.withLock({ $0 != nil }) {
                    continuation.resume()
                } else {
                    pingEntered.withLock { $0 = continuation }
                }
            }
        }
        let restoreTask = Task { await coordinator.restoreOnStartup() }
        await waitPing.value
        restoreTask.cancel()
        pingGate.withLock { $0.take() }?.resume()
        await restoreTask.value

        #expect(processCancel.startCalls.isEmpty)
        #expect(helperCancel.publishDNSCalls.isEmpty)
        #expect(helperCancel.setSystemProxyCalls.isEmpty)
        #expect(!coordinator.isTUNActive)
        #expect(!coordinator.isSystemProxyActive)
    }

    private func waitUntilRunning(_ core: CoreController) async {
        while true {
            if case .running = core.state { return }
            await Task.yield()
        }
    }
}
