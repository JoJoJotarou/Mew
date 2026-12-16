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
        let monitor = MockSystemProxyMonitor()
        let helper = MockHelperClient(status: .enabled, linkedSystemProxyMonitor: monitor)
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
        #expect(model.takeover.externalSystemProxyDisableCount == 1)
        #expect(model.takeover.notice == nil)
        #expect(model.menuBar.takeoverNotice == nil)

        await model.stop()
    }

    @Test func wakeLifecycleRefreshDetectsExternalSystemProxyChangeViaCurrentSnapshot() async {
        let preferences = MockPreferencesStore()
        let lifecycle = MockSystemLifecycleMonitor()
        let monitor = MockSystemProxyMonitor()
        let helper = MockHelperClient(status: .enabled, linkedSystemProxyMonitor: monitor)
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
        #expect(model.takeover.externalSystemProxyDisableCount == 1)
        #expect(model.takeover.notice == nil)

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
            let client = MockMihomoClient(
                configs: CoreConfigs(
                    mixedPort: Int(ports.mixed),
                    mode: "rule",
                    logLevel: "warning",
                    allowLan: false,
                    bindAddress: "127.0.0.1",
                    tun: .init(enable: isTUN, device: isTUN ? "utun7" : "", ipv4Addresses: ["198.18.0.1/30"])
                )
            )
            client.tunHandler = { enabled in
                order.withLock { $0.append("corePatch:tun=\(enabled)") }
                return .success(())
            }
            return .success(client)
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

        // 3. Disable TUN Mode -> MUST call clearDNS() before the live TUN switch.
        order.withLock { $0.removeAll() }
        await model.takeover.setTUNEnabled(false)
        #expect(!model.takeover.isTUNActive)
        #expect(!preferences[.tunEnabled])
        #expect(order.withLock { $0 } == ["clearDNS", "corePatch:tun=false"])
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
        // Case A: .notRegistered -> register() transitions to .requiresApproval -> opens Login Items,
        // waits for approval, and declines cleanly after 120s timeout.
        let helperA = MockHelperClient(status: .notRegistered)
        helperA.registerHandler = { [weak helperA] in
            helperA?.status = .requiresApproval
            return .failure(.notApproved)
        }
        let clockA = ImmediateAdvancingClock()
        let modelA = AppModel(services: .mock(platform: .mock(clock: clockA), helperClient: helperA))
        modelA.start()
        await waitUntilRunning(modelA.core)

        await modelA.takeover.setSystemProxyEnabled(true)
        #expect(helperA.registerCount == 1)
        #expect(helperA.openLoginItemsSettingsCount == 1)
        #expect(helperA.setSystemProxyCalls.isEmpty)
        #expect(!modelA.takeover.isSystemProxyActive)
        #expect(!modelA.takeover.isAwaitingHelperApproval)
        #expect(modelA.takeover.notice == .systemProxyApprovalDeclined)
        await modelA.stop()

        // Case B: .requiresApproval -> unregisters stale BTM entry (clearing any stale CDHash/worktree
        // path) and re-registers current build without wasting an 800ms initial ping, then opens Login Items.
        let helperB = MockHelperClient(status: .requiresApproval)
        let clockB = ImmediateAdvancingClock()
        let modelB = AppModel(services: .mock(platform: .mock(clock: clockB), helperClient: helperB))
        modelB.start()
        await waitUntilRunning(modelB.core)

        await modelB.takeover.setTUNEnabled(true)
        #expect(helperB.pingCount == 0)
        #expect(helperB.unregisterCount == 1)
        #expect(helperB.registerCount == 1)
        #expect(helperB.openLoginItemsSettingsCount == 1)
        #expect(!modelB.takeover.isTUNActive)
        #expect(!modelB.takeover.isAwaitingHelperApproval)
        #expect(modelB.takeover.notice == .tunApprovalDeclined)
        await modelB.stop()

        // Case C: .notFound retries register() up to 5s; if all fail with .unavailable, keeps switch OFF without opening Login Items.
        let helperC = MockHelperClient(
            status: .notFound,
            registerHandler: { .failure(.unavailable) }
        )
        let clockC = ImmediateAdvancingClock()
        let modelC = AppModel(services: .mock(platform: .mock(clock: clockC), helperClient: helperC))
        modelC.start()
        await waitUntilRunning(modelC.core)

        await modelC.takeover.setSystemProxyEnabled(true)
        #expect(helperC.registerCount > 1)
        #expect(helperC.openLoginItemsSettingsCount == 0)
        #expect(!modelC.takeover.isSystemProxyActive)
        #expect(modelC.takeover.notice == .helperUnavailable)
        await modelC.stop()

        // Case D: .notFound attempts register(); transitioning to .requiresApproval opens Login Items and declines on timeout.
        let helperD = MockHelperClient(status: .notFound)
        helperD.registerHandler = { [weak helperD] in
            helperD?.status = .requiresApproval
            return .success(())
        }
        let clockD = ImmediateAdvancingClock()
        let modelD = AppModel(services: .mock(platform: .mock(clock: clockD), helperClient: helperD))
        modelD.start()
        await waitUntilRunning(modelD.core)

        await modelD.takeover.setSystemProxyEnabled(true)
        #expect(helperD.registerCount == 1)
        #expect(helperD.openLoginItemsSettingsCount == 1)
        #expect(!modelD.takeover.isSystemProxyActive)
        #expect(modelD.takeover.notice == .systemProxyApprovalDeclined)
        await modelD.stop()

        // Case E: .notFound attempts register(); transitioning to .enabled + ping() succeeds enables System Proxy.
        let helperE = MockHelperClient(status: .notFound)
        let modelE = AppModel(services: .mock(helperClient: helperE))
        modelE.start()
        await waitUntilRunning(modelE.core)

        await modelE.takeover.setSystemProxyEnabled(true)
        #expect(helperE.registerCount == 1)
        // No wasted fast-path ping when status is .notFound; only post-register readiness ping.
        #expect(helperE.pingCount == 1)
        #expect(helperE.openLoginItemsSettingsCount == 0)
        #expect(modelE.takeover.isSystemProxyActive)
        #expect(modelE.takeover.notice == nil)
        await modelE.stop()
    }

    @Test func enabledHelperWithFailedPingAttemptsUnregisterAndReRegisterRecoveryOnce() async {
        // Case 1a: Failed initial ping on `.enabled` (e.g. after an ad-hoc rebuild) immediately
        // replaces registration (preserving Login Items approval) and succeeds on the readiness ping.
        let pingCalls1a = OSAllocatedUnfairLock(initialState: 0)
        let helper1a = MockHelperClient(
            status: .enabled,
            pingHandler: {
                let attempt = pingCalls1a.withLock { value -> Int in
                    value += 1
                    return value
                }
                if attempt == 1 {
                    return .failure(.connectionInterrupted)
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
        let model1a = AppModel(
            services: .mock(
                platform: .mock(clock: ImmediateAdvancingClock()),
                helperClient: helper1a
            )
        )
        model1a.start()
        await waitUntilRunning(model1a.core)

        await model1a.takeover.setSystemProxyEnabled(true)
        #expect(helper1a.unregisterCount == 1)
        #expect(helper1a.registerCount == 1)
        #expect(helper1a.pingCount == 2)
        #expect(helper1a.openLoginItemsSettingsCount == 0)
        #expect(model1a.takeover.isSystemProxyActive)
        #expect(model1a.takeover.notice == nil)
        await model1a.stop()

        // Case 1b: Helper answers only after replaceRegistration runs -> System Proxy enabled
        // without opening Login Items.
        let helper1 = MockHelperClient(status: .enabled)
        helper1.pingHandler = { [weak helper1] in
            guard let helper1, helper1.registerCount >= 1 else {
                return .failure(.connectionInterrupted)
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
        let model1 = AppModel(
            services: .mock(
                platform: .mock(clock: ImmediateAdvancingClock()),
                helperClient: helper1
            )
        )
        model1.start()
        await waitUntilRunning(model1.core)

        await model1.takeover.setSystemProxyEnabled(true)
        #expect(helper1.unregisterCount == 1)
        #expect(helper1.registerCount == 1)
        #expect(helper1.openLoginItemsSettingsCount == 0)
        #expect(model1.takeover.isSystemProxyActive)
        #expect(model1.takeover.notice == nil)
        await model1.stop()

        // Case 2: Persistent ping failure -> unregister() + register() transitions to .requiresApproval -> opens Login Items -> declines on timeout.
        let helper2 = MockHelperClient(
            status: .enabled,
            pingHandler: { .failure(.connectionInterrupted) }
        )
        helper2.registerHandler = { [weak helper2] in
            helper2?.status = .requiresApproval
            return .failure(.notApproved)
        }
        let model2 = AppModel(services: .mock(platform: .mock(clock: ImmediateAdvancingClock()), helperClient: helper2))
        model2.start()
        await waitUntilRunning(model2.core)

        await model2.takeover.setTUNEnabled(true)
        #expect(helper2.unregisterCount == 1)
        #expect(helper2.registerCount == 1)
        #expect(helper2.openLoginItemsSettingsCount == 1)
        #expect(!model2.takeover.isTUNActive)
        #expect(model2.takeover.notice == .tunApprovalDeclined)
        await model2.stop()

        // Case 3: Persistent ping failure while staying .enabled -> initial replaceRegistration +
        // 1 Step 5 retry (mBar parity for launchd first-spawn race) -> stops with .helperUnavailable.
        let helper3 = MockHelperClient(
            status: .enabled,
            pingHandler: { .failure(.connectionInterrupted) }
        )
        let model3 = AppModel(services: .mock(platform: .mock(clock: ImmediateAdvancingClock()), helperClient: helper3))
        model3.start()
        await waitUntilRunning(model3.core)

        await model3.takeover.setSystemProxyEnabled(true)
        #expect(helper3.unregisterCount == 2)
        #expect(helper3.registerCount == 2)
        #expect(helper3.openLoginItemsSettingsCount == 0)
        #expect(!model3.takeover.isSystemProxyActive)
        #expect(model3.takeover.notice == .helperUnavailable)
        await model3.stop()

        // Case 4a: Recovery on System Proxy when TUN is OFF does NOT restart the unprivileged core.
        let monitor4a = MockSystemProxyMonitor()
        let helper4a = MockHelperClient(status: .enabled, linkedSystemProxyMonitor: monitor4a)
        helper4a.pingHandler = { [weak helper4a] in
            guard let helper4a, helper4a.registerCount >= 1 else {
                return .failure(.connectionInterrupted)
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
        let reloadCalls4a = OSAllocatedUnfairLock(initialState: 0)
        let runningInfo4 = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: [],
            tunEnabled: false
        )
        let coordinator4a = TakeoverCoordinator(
            helperClient: helper4a,
            systemProxyMonitor: monitor4a,
            preferences: MockPreferencesStore(),
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo4) },
            reloadCoreWithTUN: { _ in
                reloadCalls4a.withLock { $0 += 1 }
            }
        )
        await coordinator4a.setSystemProxyEnabled(true)
        #expect(helper4a.unregisterCount == 1)
        #expect(helper4a.registerCount == 1)
        #expect(reloadCalls4a.withLock { $0 } == 0)
        #expect(helper4a.setSystemProxyCalls.count == 1)
        #expect(coordinator4a.isSystemProxyActive)
        #expect(coordinator4a.notice == nil)

        // Case 4b: Recovery on System Proxy when TUN IS active reloads the root TUN core before
        // calling setSystemProxy; if the reloaded core does not survive, System Proxy is NOT applied.
        let helper4 = MockHelperClient(status: .enabled)
        helper4.pingHandler = { [weak helper4] in
            guard let helper4, helper4.registerCount >= 1 else {
                return .failure(.connectionInterrupted)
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
        let reloadCalls4 = OSAllocatedUnfairLock(initialState: 0)
        let coreRunning4 = OSAllocatedUnfairLock(initialState: true)
        let runningInfo4TUN = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: [],
            tunEnabled: true
        )
        let coordinator4 = TakeoverCoordinator(
            helperClient: helper4,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(),
            clock: ImmediateAdvancingClock(),
            coreState: {
                coreRunning4.withLock { $0 } ? .running(runningInfo4TUN) : .stopped
            },
            reloadCoreWithTUN: { _ in
                reloadCalls4.withLock { $0 += 1 }
                coreRunning4.withLock { $0 = false }
            }
        )
        await coordinator4.setSystemProxyEnabled(true)
        #expect(helper4.unregisterCount == 1)
        #expect(helper4.registerCount == 1)
        #expect(reloadCalls4.withLock { $0 } == 1)
        #expect(helper4.setSystemProxyCalls.isEmpty)
        #expect(!coordinator4.isSystemProxyActive)
        #expect(coordinator4.notice == .coreNotRunning)

        // Case 5: beginStopping() during a suspended initial ping prevents unregister/register/openLoginItems.
        struct PingGateState {
            var entered = false
            var enteredWaiter: CheckedContinuation<Void, Never>?
            var release: CheckedContinuation<Void, Never>?
            var releasedEarly = false
        }
        let pingGateState5 = OSAllocatedUnfairLock(initialState: PingGateState())
        let helper5 = MockHelperClient(
            status: .enabled,
            pingHandler: {
                await withCheckedContinuation { continuation in
                    let (waiter, shouldResumeImmediately) = pingGateState5.withLock {
                        state -> (CheckedContinuation<Void, Never>?, Bool) in
                        state.entered = true
                        let pendingWaiter = state.enteredWaiter
                        state.enteredWaiter = nil
                        if state.releasedEarly {
                            return (pendingWaiter, true)
                        }
                        state.release = continuation
                        return (pendingWaiter, false)
                    }
                    waiter?.resume()
                    if shouldResumeImmediately {
                        continuation.resume()
                    }
                }
                return .failure(.connectionInterrupted)
            }
        )
        let coordinator5 = TakeoverCoordinator(
            helperClient: helper5,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(),
            coreState: { .running(runningInfo4) },
            reloadCoreWithTUN: { _ in }
        )
        let toggleTask5 = Task { await coordinator5.setSystemProxyEnabled(true) }
        await withCheckedContinuation { continuation in
            let alreadyEntered = pingGateState5.withLock { state -> Bool in
                if state.entered { return true }
                state.enteredWaiter = continuation
                return false
            }
            if alreadyEntered {
                continuation.resume()
            }
        }
        coordinator5.beginStopping()
        let releasePing5 = pingGateState5.withLock { state -> CheckedContinuation<Void, Never>? in
            state.releasedEarly = true
            let pending = state.release
            state.release = nil
            return pending
        }
        releasePing5?.resume()
        await toggleTask5.value

        #expect(helper5.unregisterCount == 0)
        #expect(helper5.registerCount == 0)
        #expect(helper5.openLoginItemsSettingsCount == 0)
        #expect(helper5.setSystemProxyCalls.isEmpty)
        #expect(!coordinator5.isSystemProxyActive)
        #expect(coordinator5.notice == nil)

        // Case 6: System Proxy recovery while TUN is already active reloads TUN core AND republishes DNS.
        let failUntilRegister6 = OSAllocatedUnfairLock(initialState: false)
        let helper6 = MockHelperClient(status: .enabled)
        helper6.pingHandler = { [weak helper6] in
            if failUntilRegister6.withLock({ $0 }), (helper6?.registerCount ?? 0) == 0 {
                return .failure(.connectionInterrupted)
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
        let monitor6 = MockSystemProxyMonitor()
        helper6.linkedSystemProxyMonitor = monitor6
        let tunState6 = OSAllocatedUnfairLock(initialState: false)
        let coordinator6 = TakeoverCoordinator(
            helperClient: helper6,
            systemProxyMonitor: monitor6,
            preferences: MockPreferencesStore(),
            clock: ImmediateAdvancingClock(),
            coreState: {
                .running(
                    CoreRunningInfo(
                        profile: .standby,
                        ports: CorePorts(mixed: 7890, controller: 9090),
                        mode: .rule,
                        overrides: [],
                        tunEnabled: tunState6.withLock { $0 },
                        tunConfiguration: .init(enable: true, device: "utun7", ipv4Addresses: ["198.18.0.1/30"])
                    )
                )
            },
            reloadCoreWithTUN: { tun in
                tunState6.withLock { $0 = tun?.enabled == true }
            }
        )
        await coordinator6.setTUNEnabled(true)
        #expect(coordinator6.isTUNActive)
        #expect(helper6.publishDNSCalls.count == 1)

        failUntilRegister6.withLock { $0 = true }
        await coordinator6.setSystemProxyEnabled(true)
        #expect(helper6.unregisterCount == 1)
        #expect(helper6.registerCount == 1)
        #expect(coordinator6.isTUNActive)
        #expect(coordinator6.isSystemProxyActive)
        #expect(helper6.publishDNSCalls.count == 2)
        #expect(helper6.setSystemProxyCalls.count == 1)

        // Case 7: TUN recovery while System Proxy is active re-applies System Proxy even when TUN core fails & rolls back.
        let failUntilRegister7 = OSAllocatedUnfairLock(initialState: false)
        let helper7 = MockHelperClient(status: .enabled)
        helper7.pingHandler = { [weak helper7] in
            if failUntilRegister7.withLock({ $0 }), (helper7?.registerCount ?? 0) == 0 {
                return .failure(.connectionInterrupted)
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
        let monitor7 = MockSystemProxyMonitor()
        let sawProxyBusyDuringTUNRecovery = OSAllocatedUnfairLock(initialState: false)
        let coreRunning7 = OSAllocatedUnfairLock(initialState: true)
        let coordinator7 = TakeoverCoordinator(
            helperClient: helper7,
            systemProxyMonitor: monitor7,
            preferences: MockPreferencesStore(),
            clock: ImmediateAdvancingClock(),
            coreState: {
                coreRunning7.withLock { $0 } ? .running(runningInfo4) : .stopped
            },
            reloadCoreWithTUN: { tun in
                // TUN start fails (tunEnabled stays false on rollback to nil).
                coreRunning7.withLock { $0 = (tun == nil) }
            }
        )
        helper7.setSystemProxyHandler = { host, port, bypass in
            if await MainActor.run(body: { coordinator7.isTUNBusy && coordinator7.isSystemProxyBusy }) {
                sawProxyBusyDuringTUNRecovery.withLock { $0 = true }
            }
            monitor7.snapshot = SystemProxySnapshot(
                httpEnabled: true,
                httpHost: host,
                httpPort: Int(port),
                httpsEnabled: true,
                httpsHost: host,
                httpsPort: Int(port),
                socksEnabled: true,
                socksHost: host,
                socksPort: Int(port),
                bypassDomains: bypass
            )
            return .success(())
        }
        await coordinator7.setSystemProxyEnabled(true)
        #expect(coordinator7.isSystemProxyActive)
        #expect(helper7.setSystemProxyCalls.count == 1)

        failUntilRegister7.withLock { $0 = true }
        await coordinator7.setTUNEnabled(true)
        #expect(!coordinator7.isTUNActive)
        #expect(coordinator7.isSystemProxyActive)
        // Re-applied System Proxy on the rolled-back non-TUN core after helper recovery without showing dual spinners.
        #expect(helper7.setSystemProxyCalls.count == 2)
        #expect(!sawProxyBusyDuringTUNRecovery.withLock { $0 })

        // Case 8: If TUN recovery requires approval after unregistering the old helper (which cleared
        // macOS System Proxy), coordinator reconciles stale isSystemProxyActive back to false.
        let failUntilRegister8 = OSAllocatedUnfairLock(initialState: false)
        let helper8 = MockHelperClient(status: .enabled)
        helper8.pingHandler = { [weak helper8] in
            if failUntilRegister8.withLock({ $0 }), (helper8?.registerCount ?? 0) == 0 {
                return .failure(.connectionInterrupted)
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
        let monitor8 = MockSystemProxyMonitor(
            initialSnapshot: SystemProxySnapshot(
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
        )
        helper8.unregisterHandler = {
            // Simulate old helper tearing down macOS proxy when unregistered.
            monitor8.snapshot = SystemProxySnapshot()
            return .success(())
        }
        helper8.registerHandler = { [weak helper8] in
            helper8?.status = .requiresApproval
            return .failure(.notApproved)
        }
        let coordinator8 = TakeoverCoordinator(
            helperClient: helper8,
            systemProxyMonitor: monitor8,
            preferences: MockPreferencesStore(),
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo4) },
            reloadCoreWithTUN: { _ in }
        )
        await coordinator8.setSystemProxyEnabled(true)
        #expect(coordinator8.isSystemProxyActive)

        failUntilRegister8.withLock { $0 = true }
        await coordinator8.setTUNEnabled(true)
        #expect(coordinator8.notice == .tunApprovalDeclined)
        #expect(!coordinator8.isTUNActive)
        #expect(!coordinator8.isSystemProxyActive)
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

        // 2. Helper requiring approval on startup NEVER calls register() or openLoginItemsSettings()
        //    and reports why the requested TUN mode is off.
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
        #expect(!modelApproval.takeover.isAwaitingHelperApproval)
        #expect(modelApproval.takeover.notice == .tunApprovalDeclined)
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
        #expect(helperNotFound.unregisterCount == 0)
        #expect(helperNotFound.openLoginItemsSettingsCount == 0)
        #expect(!modelNotFound.takeover.isTUNActive)
        #expect(modelNotFound.takeover.notice == .helperUnavailable)
        await modelNotFound.stop()

        // 5. Helper .enabled whose initial pings fail on startup (`RunAtLoad` cold start)
        //    polls for readiness WITHOUT ever calling unregister() or register() and restores cleanly.
        let startupRetryPingCount = OSAllocatedUnfairLock(initialState: 0)
        let prefsStartupRetry = MockPreferencesStore(values: [
            "takeover.systemProxyEnabled": true,
            "takeover.tunEnabled": true,
        ])
        let helperStartupRetry = MockHelperClient(
            status: .enabled,
            pingHandler: {
                let attempt = startupRetryPingCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if attempt < 3 {
                    return .failure(.connectionInterrupted)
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
        let modelStartupRetry = AppModel(
            services: .mock(
                platform: .mock(preferences: prefsStartupRetry, clock: ImmediateAdvancingClock()),
                helperClient: helperStartupRetry
            )
        )

        modelStartupRetry.start()
        while !modelStartupRetry.takeover.isSystemProxyActive || !modelStartupRetry.takeover.isTUNActive {
            await Task.yield()
        }
        #expect(helperStartupRetry.unregisterCount == 1)
        #expect(helperStartupRetry.registerCount == 1)
        #expect(helperStartupRetry.openLoginItemsSettingsCount == 0)
        #expect(helperStartupRetry.pingCount == 3)
        #expect(modelStartupRetry.takeover.isSystemProxyActive)
        #expect(modelStartupRetry.takeover.isTUNActive)
        #expect(modelStartupRetry.takeover.notice == nil)
        await modelStartupRetry.stop()

        // 6. Helper .enabled whose ping keeps failing through startup auto-refresh + single retry
        //    falls back to TUN-off core with .helperUnavailable without opening Login Items.
        let prefsPingFail = MockPreferencesStore(values: [
            "takeover.systemProxyEnabled": true
        ])
        let helperPingFail = MockHelperClient(
            status: .enabled,
            pingHandler: { .failure(.connectionInterrupted) }
        )
        let modelPingFail = AppModel(
            services: .mock(
                platform: .mock(preferences: prefsPingFail, clock: ImmediateAdvancingClock()),
                helperClient: helperPingFail
            )
        )

        modelPingFail.start()
        await waitUntilRunning(modelPingFail.core)

        #expect(helperPingFail.unregisterCount == 2)
        #expect(helperPingFail.registerCount == 2)
        #expect(helperPingFail.openLoginItemsSettingsCount == 0)
        #expect(helperPingFail.pingCount > 1)
        #expect(!modelPingFail.takeover.isSystemProxyActive)
        #expect(modelPingFail.takeover.notice == .helperUnavailable)
        await modelPingFail.stop()

        // 7. Helper .enabled whose status flips to .requiresApproval during startup readiness polling
        //    stops immediately and quietly WITHOUT calling unregister() or opening Login Items.
        let prefsStartupFlipped = MockPreferencesStore(values: [
            "takeover.systemProxyEnabled": true,
            "takeover.tunEnabled": true,
        ])
        let helperStartupFlipped = MockHelperClient(status: .enabled)
        helperStartupFlipped.pingHandler = { [weak helperStartupFlipped] in
            helperStartupFlipped?.status = .requiresApproval
            return .failure(.connectionInterrupted)
        }
        let modelStartupFlipped = AppModel(
            services: .mock(
                platform: .mock(preferences: prefsStartupFlipped, clock: ImmediateAdvancingClock()),
                helperClient: helperStartupFlipped
            )
        )

        modelStartupFlipped.start()
        await waitUntilRunning(modelStartupFlipped.core)

        #expect(helperStartupFlipped.unregisterCount == 0)
        #expect(helperStartupFlipped.registerCount == 0)
        #expect(helperStartupFlipped.openLoginItemsSettingsCount == 0)
        #expect(helperStartupFlipped.setSystemProxyCalls.isEmpty)
        #expect(helperStartupFlipped.publishDNSCalls.isEmpty)
        #expect(!modelStartupFlipped.takeover.isSystemProxyActive)
        #expect(!modelStartupFlipped.takeover.isTUNActive)
        #expect(!modelStartupFlipped.takeover.isAwaitingHelperApproval)
        #expect(modelStartupFlipped.takeover.notice == .tunApprovalDeclined)
        await modelStartupFlipped.stop()

        // 8. Helper .enabled answering from a different app bundle path on startup attempts silent
        //    replace + single Step 5 retry and surfaces .helperUnavailable when mismatch persists.
        let helperMismatch = MockHelperClient(
            status: .enabled,
            pingHandler: {
                .success(
                    HelperPingInfo(
                        protocolVersion: 1,
                        helperPID: 4242,
                        bundleIdentifier: "io.github.jojojotarou.mew",
                        hostAppBundlePath: "/Other/Worktree/Mew.app"
                    )
                )
            }
        )
        let runningInfoMismatch = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let coordinatorMismatch = TakeoverCoordinator(
            helperClient: helperMismatch,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(values: ["takeover.systemProxyEnabled": true]),
            clock: ImmediateAdvancingClock(),
            expectedHostAppBundlePath: "/Applications/Mew.app",
            coreState: { .running(runningInfoMismatch) },
            reloadCoreWithTUN: { _ in }
        )
        await coordinatorMismatch.restoreOnStartup()
        #expect(helperMismatch.pingCount == 3)
        #expect(helperMismatch.unregisterCount == 2)
        #expect(helperMismatch.registerCount == 2)
        #expect(!coordinatorMismatch.isSystemProxyActive)
        #expect(coordinatorMismatch.notice == .helperUnavailable)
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
        #expect(model.takeover.externalSystemProxyDisableCount == 0)
        #expect(model.takeover.notice == nil)

        // 2. Stale mismatched snapshot queued on stream while live currentSnapshot() already matches Mew must NOT auto-off.
        monitor.emit(staleMismatch)
        monitor.snapshot = matching
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(model.takeover.isSystemProxyActive)
        #expect(preferences[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 0)
        #expect(model.takeover.externalSystemProxyDisableCount == 0)
        #expect(model.takeover.notice == nil)

        // 3. Confirmed non-nil mismatch (both stream and currentSnapshot() disagree with Mew) DOES auto-off.
        monitor.emit(staleMismatch)
        while model.takeover.isSystemProxyActive || helper.restoreSystemProxyCount == 0 {
            await Task.yield()
        }
        #expect(!model.takeover.isSystemProxyActive)
        #expect(!preferences[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 1)
        #expect(model.takeover.externalSystemProxyDisableCount == 1)
        #expect(model.takeover.notice == nil)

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
                        tun: .init(enable: isTUN, device: isTUN ? "utun7" : "", ipv4Addresses: ["198.18.0.1/30"])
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

    @Test func unregisterRetriesRegisterLoopUntilLaunchdReleasesLabel() async {
        let clock = ImmediateAdvancingClock()
        let registerAttempts = OSAllocatedUnfairLock(initialState: 0)
        let helper = MockHelperClient(status: .enabled)
        // Return a mismatched bundle path before replaceRegistration so interactive takeover enters
        // unregister() + register() immediately without burning grace-window sleeps.
        helper.pingHandler = { [weak helper] in
            let path = (helper?.registerCount ?? 0) >= 3 ? "/Applications/Mew.app" : "/Old/Worktree/Mew.app"
            return .success(
                HelperPingInfo(
                    protocolVersion: 1,
                    helperPID: 4242,
                    bundleIdentifier: "io.github.jojojotarou.mew",
                    hostAppBundlePath: path
                )
            )
        }
        helper.registerHandler = { [weak helper] in
            let attempt = registerAttempts.withLock { value -> Int in
                value += 1
                return value
            }
            if attempt < 3 {
                return .failure(.unavailable)
            }
            helper?.status = .enabled
            return .success(())
        }
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let monitor = MockSystemProxyMonitor()
        helper.linkedSystemProxyMonitor = monitor
        let coordinator = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: monitor,
            preferences: MockPreferencesStore(),
            clock: clock,
            expectedHostAppBundlePath: "/Applications/Mew.app",
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        await coordinator.setSystemProxyEnabled(true)

        #expect(helper.unregisterCount == 1)
        #expect(helper.registerCount == 3)
        #expect(clock.recordedDurations == [.milliseconds(500), .milliseconds(500)])
        #expect(coordinator.isSystemProxyActive)
        #expect(coordinator.notice == nil)
    }

    @Test func requiresApprovalPollsInPlaceAndAutoCompletesSystemProxyAndTUN() async {
        // 1. System Proxy auto-completes once user enables Mew in Login Items on poll #2.
        let clock1 = SteppingTestClock()
        let monitor1 = MockSystemProxyMonitor()
        let helper1 = MockHelperClient(status: .requiresApproval, linkedSystemProxyMonitor: monitor1)
        let prefs1 = MockPreferencesStore()
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let coordinator1 = TakeoverCoordinator(
            helperClient: helper1,
            systemProxyMonitor: monitor1,
            preferences: prefs1,
            clock: clock1,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleeps1 = clock1.sleeps.makeAsyncIterator()
        let proxyTask = Task { await coordinator1.setSystemProxyEnabled(true) }

        let firstSleep = await sleeps1.next()
        #expect(firstSleep?.duration == .milliseconds(500))
        #expect(coordinator1.isAwaitingHelperApproval)
        #expect(coordinator1.isSystemProxyBusy)
        #expect(coordinator1.notice == .awaitingHelperApproval)
        #expect(helper1.openLoginItemsSettingsCount == 1)

        // Still requiresApproval on poll #1 -> sleeps 500ms again.
        firstSleep?.end()
        let secondSleep = await sleeps1.next()
        #expect(secondSleep?.duration == .milliseconds(500))
        #expect(coordinator1.isAwaitingHelperApproval)

        // User enables Mew in System Settings › Login Items -> status flips to .enabled.
        helper1.status = .enabled
        secondSleep?.end()
        await proxyTask.value

        #expect(!coordinator1.isAwaitingHelperApproval)
        #expect(!coordinator1.isSystemProxyBusy)
        #expect(coordinator1.isSystemProxyActive)
        #expect(coordinator1.notice == nil)
        #expect(prefs1[.systemProxyEnabled])
        #expect(helper1.setSystemProxyCalls.count == 1)

        // 2. TUN Mode auto-completes once approved in Login Items.
        let clock2 = SteppingTestClock()
        let helper2 = MockHelperClient(status: .requiresApproval)
        let prefs2 = MockPreferencesStore()
        let tunEnabled2 = OSAllocatedUnfairLock(initialState: false)
        let coordinator2 = TakeoverCoordinator(
            helperClient: helper2,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: prefs2,
            clock: clock2,
            coreState: {
                .running(
                    CoreRunningInfo(
                        profile: .standby,
                        ports: CorePorts(mixed: 7890, controller: 9090),
                        mode: .rule,
                        overrides: [],
                        tunEnabled: tunEnabled2.withLock { $0 },
                        tunConfiguration: .init(enable: true, device: "utun7", ipv4Addresses: ["198.18.0.1/30"])
                    )
                )
            },
            reloadCoreWithTUN: { tun in
                tunEnabled2.withLock { $0 = tun?.enabled == true }
            }
        )

        var sleeps2 = clock2.sleeps.makeAsyncIterator()
        let tunTask = Task { await coordinator2.setTUNEnabled(true) }
        let tunSleep = await sleeps2.next()
        #expect(tunSleep?.duration == .milliseconds(500))
        #expect(coordinator2.isAwaitingHelperApproval)
        #expect(coordinator2.isTUNBusy)
        #expect(coordinator2.notice == .awaitingHelperApproval)

        helper2.status = .enabled
        tunSleep?.end()
        await tunTask.value

        #expect(!coordinator2.isAwaitingHelperApproval)
        #expect(!coordinator2.isTUNBusy)
        #expect(coordinator2.isTUNActive)
        #expect(coordinator2.notice == nil)
        #expect(prefs2[.tunEnabled])
        #expect(helper2.publishDNSCalls == [["198.18.0.2"]])

        // 3. Status dropping to .notFound while waiting terminates immediately with .helperUnavailable.
        let clock3 = SteppingTestClock()
        let helper3 = MockHelperClient(status: .requiresApproval)
        let coordinator3 = TakeoverCoordinator(
            helperClient: helper3,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(),
            clock: clock3,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        var sleeps3 = clock3.sleeps.makeAsyncIterator()
        let notFoundTask = Task { await coordinator3.setSystemProxyEnabled(true) }
        let nfSleep = await sleeps3.next()
        helper3.status = .notFound
        nfSleep?.end()
        await notFoundTask.value

        #expect(!coordinator3.isAwaitingHelperApproval)
        #expect(!coordinator3.isSystemProxyActive)
        #expect(coordinator3.notice == .helperUnavailable)
    }

    @Test func postApprovalReadinessRetriesReplaceOnceWhileEnabledAndMismatchedHostBundleRecoversInteractively() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )

        // Part A: After user approves `.requiresApproval` -> `.enabled`, if Step 5 readiness ping
        // times out for 8s while still `.enabled`, coordinator performs ONE replaceRegistration
        // retry (mBar parity for launchd first-spawn signature race) and polls a second 8s window.
        let clockA = SteppingTestClock()
        let helperA = MockHelperClient(
            status: .requiresApproval,
            pingHandler: { .failure(.connectionInterrupted) }
        )
        let coordinatorA = TakeoverCoordinator(
            helperClient: helperA,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(),
            clock: clockA,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleepsA = clockA.sleeps.makeAsyncIterator()
        let taskA = Task { await coordinatorA.setSystemProxyEnabled(true) }
        let approvalSleepA = await sleepsA.next()
        #expect(approvalSleepA?.duration == .milliseconds(500))
        // Purged stale .requiresApproval before opening Settings.
        #expect(helperA.unregisterCount == 1)
        #expect(helperA.registerCount == 1)

        // User approves Mew in System Settings; helper never answers ping across both 8s windows.
        helperA.status = .enabled
        approvalSleepA?.end()
        // Window 1 (8s / 200ms = 40 sleeps) + single replaceRegistration + Window 2 (40 sleeps).
        for _ in 0..<80 {
            let pollSleep = await sleepsA.next()
            #expect(pollSleep?.duration == .milliseconds(200))
            // Panel stays protected while waiting for readiness after approval.
            #expect(coordinatorA.isAwaitingHelperApproval)
            pollSleep?.end()
        }
        await taskA.value

        #expect(helperA.unregisterCount == 2)
        #expect(helperA.registerCount == 2)
        #expect(!coordinatorA.isAwaitingHelperApproval)
        #expect(!coordinatorA.isSystemProxyActive)
        #expect(coordinatorA.notice == .helperUnavailable)

        // Part B: When an `.enabled` helper answers from another worktree/app path, interactive
        // toggle replaces registration once and succeeds once the current bundle's helper responds.
        let clockB = ImmediateAdvancingClock()
        let monitorB = MockSystemProxyMonitor()
        let helperB = MockHelperClient(status: .enabled, linkedSystemProxyMonitor: monitorB)
        helperB.pingHandler = { [weak helperB] in
            let bundlePath = (helperB?.registerCount ?? 0) >= 1 ? "/Applications/Mew.app" : "/Other/Worktree/Mew.app"
            return .success(
                HelperPingInfo(
                    protocolVersion: 1,
                    helperPID: 4242,
                    bundleIdentifier: "io.github.jojojotarou.mew",
                    hostAppBundlePath: bundlePath
                )
            )
        }
        let coordinatorB = TakeoverCoordinator(
            helperClient: helperB,
            systemProxyMonitor: monitorB,
            preferences: MockPreferencesStore(),
            clock: clockB,
            expectedHostAppBundlePath: "/Applications/Mew.app",
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        await coordinatorB.setSystemProxyEnabled(true)

        #expect(helperB.unregisterCount == 1)
        #expect(helperB.registerCount == 1)
        #expect(clockB.recordedDurations.isEmpty)
        #expect(coordinatorB.isSystemProxyActive)
        #expect(coordinatorB.notice == nil)
    }

    @Test func dismissNoticeAndQuitCancelApprovalWaitImmediatelyWithoutBlockingTeardown() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )

        // 1. Clicking × (dismissNotice) during approval wait cancels cleanly and leaves switch OFF.
        let clock1 = SteppingTestClock()
        let helper1 = MockHelperClient(status: .requiresApproval)
        let prefs1 = MockPreferencesStore()
        let coordinator1 = TakeoverCoordinator(
            helperClient: helper1,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: prefs1,
            clock: clock1,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        var sleeps1 = clock1.sleeps.makeAsyncIterator()
        let toggleTask1 = Task { await coordinator1.setSystemProxyEnabled(true) }
        _ = await sleeps1.next()
        #expect(coordinator1.isAwaitingHelperApproval)
        #expect(coordinator1.notice == .awaitingHelperApproval)

        coordinator1.dismissNotice()
        await toggleTask1.value

        #expect(!coordinator1.isAwaitingHelperApproval)
        #expect(!coordinator1.isSystemProxyBusy)
        #expect(!coordinator1.isSystemProxyActive)
        #expect(coordinator1.notice == nil)
        #expect(!prefs1[.systemProxyEnabled])
        #expect(helper1.setSystemProxyCalls.isEmpty)

        // 2. Quitting (`teardownOnQuit()`) during 120s approval wait cancels the sleep immediately
        //    so quit teardown NEVER blocks waiting on `performSerialized`.
        let clock2 = SteppingTestClock()
        let helper2 = MockHelperClient(status: .requiresApproval)
        let coordinator2 = TakeoverCoordinator(
            helperClient: helper2,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(),
            clock: clock2,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        var sleeps2 = clock2.sleeps.makeAsyncIterator()
        let toggleTask2 = Task { await coordinator2.setTUNEnabled(true) }
        _ = await sleeps2.next()
        #expect(coordinator2.isAwaitingHelperApproval)

        await coordinator2.teardownOnQuit()
        await toggleTask2.value

        #expect(!coordinator2.isAwaitingHelperApproval)
        #expect(!coordinator2.isTUNBusy)
        #expect(!coordinator2.isTUNActive)
    }

    @Test func cancellationDuringInFlightSystemProxyAndTUNRollsBackCleanlyWithoutPersistingPrefs() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )

        // 1. Task cancelled during in-flight setSystemProxy (even returning .remoteError) restores System Proxy unconditionally.
        let proxyGate = AsyncGate()
        let helper1 = MockHelperClient(
            status: .enabled,
            setSystemProxyHandler: { _, _, _ in
                await proxyGate.wait()
                return .failure(.remoteError(code: "proxyFailed", message: "apply failed after commit"))
            }
        )
        let prefs1 = MockPreferencesStore()
        let coordinator1 = TakeoverCoordinator(
            helperClient: helper1,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: prefs1,
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        let task1 = Task { await coordinator1.setSystemProxyEnabled(true) }
        await proxyGate.waitUntilEntered()
        task1.cancel()
        proxyGate.release()
        await task1.value

        #expect(helper1.restoreSystemProxyCount == 1)
        #expect(!coordinator1.isSystemProxyActive)
        #expect(!prefs1[.systemProxyEnabled])

        // 2. Task cancelled during in-flight setSystemProxy (succeeding) rolls back via restoreSystemProxy.
        let proxyGate2 = AsyncGate()
        let helper2 = MockHelperClient(
            status: .enabled,
            setSystemProxyHandler: { _, _, _ in
                await proxyGate2.wait()
                return .success(())
            }
        )
        let prefs2 = MockPreferencesStore()
        let coordinator2 = TakeoverCoordinator(
            helperClient: helper2,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: prefs2,
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        let task2 = Task { await coordinator2.setSystemProxyEnabled(true) }
        await proxyGate2.waitUntilEntered()
        task2.cancel()
        proxyGate2.release()
        await task2.value

        #expect(helper2.restoreSystemProxyCount == 1)
        #expect(!coordinator2.isSystemProxyActive)
        #expect(!prefs2[.systemProxyEnabled])

        // 3. Task cancelled during in-flight reloadCoreWithTUN rolls back DNS + reloads core with TUN off.
        let tunReloadGate = AsyncGate()
        let tunReloadCalls = OSAllocatedUnfairLock(initialState: [Bool]())
        let helper3 = MockHelperClient(status: .enabled)
        let prefs3 = MockPreferencesStore()
        let coordinator3 = TakeoverCoordinator(
            helperClient: helper3,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: prefs3,
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { tun in
                let enabled = tun?.enabled == true
                tunReloadCalls.withLock { $0.append(enabled) }
                if enabled {
                    await tunReloadGate.wait()
                }
            }
        )
        let task3 = Task { await coordinator3.setTUNEnabled(true) }
        await tunReloadGate.waitUntilEntered()
        task3.cancel()
        tunReloadGate.release()
        await task3.value

        #expect(tunReloadCalls.withLock { $0 } == [true, false])
        #expect(helper3.clearDNSCount == 1)
        #expect(!coordinator3.isTUNActive)
        #expect(!prefs3[.tunEnabled])

        // 4. Task cancelled during in-flight publishDNS clears DNS and reloads core with TUN off.
        let dnsGate = AsyncGate()
        let tunState4 = OSAllocatedUnfairLock(initialState: false)
        let tunReloadCalls4 = OSAllocatedUnfairLock(initialState: [Bool]())
        let helper4 = MockHelperClient(
            status: .enabled,
            publishDNSHandler: { _ in
                await dnsGate.wait()
                return .success(())
            }
        )
        let prefs4 = MockPreferencesStore()
        let coordinator4 = TakeoverCoordinator(
            helperClient: helper4,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: prefs4,
            clock: ImmediateAdvancingClock(),
            coreState: {
                .running(
                    CoreRunningInfo(
                        profile: .standby,
                        ports: CorePorts(mixed: 7890, controller: 9090),
                        mode: .rule,
                        overrides: [],
                        tunEnabled: tunState4.withLock { $0 },
                        tunConfiguration: .init(enable: true, device: "utun7", ipv4Addresses: ["198.18.0.1/30"])
                    )
                )
            },
            reloadCoreWithTUN: { tun in
                let enabled = tun?.enabled == true
                tunState4.withLock { $0 = enabled }
                tunReloadCalls4.withLock { $0.append(enabled) }
            }
        )
        let task4 = Task { await coordinator4.setTUNEnabled(true) }
        await dnsGate.waitUntilEntered()
        task4.cancel()
        dnsGate.release()
        await task4.value

        #expect(tunReloadCalls4.withLock { $0 } == [true, false])
        #expect(helper4.clearDNSCount == 1)
        #expect(!coordinator4.isTUNActive)
        #expect(!prefs4[.tunEnabled])
    }

    @Test func systemProxyAdoptionWaitsForConfigdAndRestoresOnTimeout() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let matchingSnapshot = SystemProxySnapshot(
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

        // 1. Snapshot lags behind SCPreferencesApplyChanges and arrives via SCDynamicStore event
        //    before the 4s timeout expires (zero polling sleeps).
        let clock1 = SteppingTestClock()
        let helper1 = MockHelperClient(status: .enabled)
        let monitor1 = MockSystemProxyMonitor(initialSnapshot: SystemProxySnapshot())
        let prefs1 = MockPreferencesStore()
        let coordinator1 = TakeoverCoordinator(
            helperClient: helper1,
            systemProxyMonitor: monitor1,
            preferences: prefs1,
            clock: clock1,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleeps1 = clock1.sleeps.makeAsyncIterator()
        let task1 = Task { await coordinator1.setSystemProxyEnabled(true) }

        let timeoutSleep1 = await sleeps1.next()
        #expect(timeoutSleep1?.duration == .seconds(4))
        #expect(coordinator1.isSystemProxyBusy)
        #expect(monitor1.subscriberCount == 1)
        // configd publishes the proxy snapshot; event stream resolves adoption immediately without ending the 4s timer.
        monitor1.emit(matchingSnapshot)
        await task1.value

        #expect(coordinator1.isSystemProxyActive)
        #expect(coordinator1.activeSystemProxyPort == 7890)
        #expect(prefs1[.systemProxyEnabled])
        #expect(coordinator1.notice == nil)
        #expect(helper1.restoreSystemProxyCount == 0)
        #expect(monitor1.subscriberCount == 0)

        // 2. Snapshot remains non-nil and mismatched for the full 4s timeout -> restores proxy and reports failure.
        let clock2 = ImmediateAdvancingClock()
        let helper2 = MockHelperClient(status: .enabled)
        let monitor2 = MockSystemProxyMonitor(initialSnapshot: SystemProxySnapshot())
        let prefs2 = MockPreferencesStore()
        let coordinator2 = TakeoverCoordinator(
            helperClient: helper2,
            systemProxyMonitor: monitor2,
            preferences: prefs2,
            clock: clock2,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        await coordinator2.setSystemProxyEnabled(true)

        #expect(clock2.recordedDurations == [.seconds(4)])
        #expect(!coordinator2.isSystemProxyActive)
        #expect(!prefs2[.systemProxyEnabled])
        #expect(helper2.restoreSystemProxyCount == 1)
        #expect(coordinator2.notice == .systemProxyFailed("System proxy was not applied."))

        // 3. Snapshot remaining `nil` for the full 4s timeout MUST fail adoption and roll back (never silently succeed).
        let clock3 = ImmediateAdvancingClock()
        let helper3 = MockHelperClient(status: .enabled)
        let monitor3 = MockSystemProxyMonitor(initialSnapshot: nil)
        let prefs3 = MockPreferencesStore()
        let coordinator3 = TakeoverCoordinator(
            helperClient: helper3,
            systemProxyMonitor: monitor3,
            preferences: prefs3,
            clock: clock3,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        await coordinator3.setSystemProxyEnabled(true)

        #expect(clock3.recordedDurations == [.seconds(4)])
        #expect(!coordinator3.isSystemProxyActive)
        #expect(!prefs3[.systemProxyEnabled])
        #expect(helper3.restoreSystemProxyCount == 1)
        #expect(coordinator3.notice == .systemProxyFailed("System proxy was not applied."))

        // 4. Snapshot with HTTP/HTTPS/SOCKS matching port 7890 but PAC (`autoConfigEnabled == true`) still active
        //    MUST fail adoption and roll back.
        let clock4 = ImmediateAdvancingClock()
        let helper4 = MockHelperClient(status: .enabled)
        var pacStillOn = matchingSnapshot
        pacStillOn.autoConfigEnabled = true
        let monitor4 = MockSystemProxyMonitor(initialSnapshot: pacStillOn)
        let prefs4 = MockPreferencesStore()
        let coordinator4 = TakeoverCoordinator(
            helperClient: helper4,
            systemProxyMonitor: monitor4,
            preferences: prefs4,
            clock: clock4,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        await coordinator4.setSystemProxyEnabled(true)

        #expect(clock4.recordedDurations == [.seconds(4)])
        #expect(!coordinator4.isSystemProxyActive)
        #expect(!prefs4[.systemProxyEnabled])
        #expect(helper4.restoreSystemProxyCount == 1)
        #expect(coordinator4.notice == .systemProxyFailed("System proxy was not applied."))
    }

    @Test func dismissNoticeDuringInFlightReadinessPingCancelsBeforeApplyingTakeover() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let clock = SteppingTestClock()
        let pingGate = AsyncGate()
        let monitor = MockSystemProxyMonitor()
        let helper = MockHelperClient(
            status: .requiresApproval,
            pingHandler: {
                await pingGate.wait()
                return .success(
                    HelperPingInfo(
                        protocolVersion: 1,
                        helperPID: 4242,
                        bundleIdentifier: "io.github.jojojotarou.mew",
                        hostAppBundlePath: "/Applications/Mew.app"
                    )
                )
            },
            linkedSystemProxyMonitor: monitor
        )
        let prefs = MockPreferencesStore()
        let coordinator = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: monitor,
            preferences: prefs,
            clock: clock,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleeps = clock.sleeps.makeAsyncIterator()
        let toggleTask = Task { await coordinator.setSystemProxyEnabled(true) }

        // Enter Login Items approval wait, then simulate user approving so Step 5 readiness ping starts.
        let approvalSleep = await sleeps.next()
        #expect(coordinator.isAwaitingHelperApproval)
        #expect(coordinator.notice == .awaitingHelperApproval)
        helper.status = .enabled
        approvalSleep?.end()

        // Hold inside Step 5 readiness ping while notice is still `.awaitingHelperApproval` and panel
        // dismissal protection remains active, then click ×.
        await pingGate.waitUntilEntered()
        #expect(coordinator.isAwaitingHelperApproval)
        #expect(coordinator.notice == .awaitingHelperApproval)
        coordinator.dismissNotice()
        #expect(!coordinator.isAwaitingHelperApproval)
        #expect(coordinator.notice == nil)

        // Release ping returning `.success`; takeover MUST remain OFF and preference MUST stay false.
        pingGate.release()
        await toggleTask.value

        #expect(!coordinator.isSystemProxyActive)
        #expect(!coordinator.isSystemProxyBusy)
        #expect(!prefs[.systemProxyEnabled])
        #expect(helper.setSystemProxyCalls.isEmpty)
        #expect(coordinator.notice == nil)
    }

    @Test func remoteErrorOnSetSystemProxyInvokesCompensatingRestoreOnInteractiveAndStartup() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )

        // 1. Interactive setSystemProxyEnabled(true) failing with .remoteError invokes restoreSystemProxy unconditionally.
        let prefsInteractive = MockPreferencesStore()
        let helperInteractive = MockHelperClient(
            status: .enabled,
            setSystemProxyHandler: { _, _, _ in
                .failure(.remoteError(code: "proxyFailed", message: "apply failed after commit"))
            }
        )
        let coordinatorInteractive = TakeoverCoordinator(
            helperClient: helperInteractive,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: prefsInteractive,
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        await coordinatorInteractive.setSystemProxyEnabled(true)
        #expect(helperInteractive.restoreSystemProxyCount == 1)
        #expect(!coordinatorInteractive.isSystemProxyActive)
        #expect(coordinatorInteractive.activeSystemProxyPort == nil)
        #expect(!prefsInteractive[.systemProxyEnabled])
        #expect(coordinatorInteractive.notice == .systemProxyFailed("apply failed after commit"))

        // 2. Startup restoreOnStartup() failing with .remoteError invokes restoreSystemProxy unconditionally.
        let prefsStartup = MockPreferencesStore(values: ["takeover.systemProxyEnabled": true])
        let helperStartup = MockHelperClient(
            status: .enabled,
            setSystemProxyHandler: { _, _, _ in
                .failure(.remoteError(code: "proxyFailed", message: "startup apply failed after commit"))
            }
        )
        let coordinatorStartup = TakeoverCoordinator(
            helperClient: helperStartup,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: prefsStartup,
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        await coordinatorStartup.restoreOnStartup()
        #expect(helperStartup.restoreSystemProxyCount == 1)
        #expect(!coordinatorStartup.isSystemProxyActive)
        #expect(coordinatorStartup.activeSystemProxyPort == nil)
        #expect(coordinatorStartup.notice == .systemProxyFailed("startup apply failed after commit"))

        // 3. Port reapply failing with .remoteError invokes restoreSystemProxy and clears preference.
        let prefsReapply = MockPreferencesStore()
        let monitorReapply = MockSystemProxyMonitor()
        let activePort = OSAllocatedUnfairLock(initialState: UInt16(7890))
        let helperReapply = MockHelperClient(status: .enabled, linkedSystemProxyMonitor: monitorReapply)
        let coordinatorReapply = TakeoverCoordinator(
            helperClient: helperReapply,
            systemProxyMonitor: monitorReapply,
            preferences: prefsReapply,
            clock: ImmediateAdvancingClock(),
            coreState: {
                .running(
                    CoreRunningInfo(
                        profile: .standby,
                        ports: CorePorts(mixed: activePort.withLock { $0 }, controller: 9090),
                        mode: .rule,
                        overrides: []
                    )
                )
            },
            reloadCoreWithTUN: { _ in }
        )
        await coordinatorReapply.setSystemProxyEnabled(true)
        #expect(coordinatorReapply.isSystemProxyActive)
        #expect(prefsReapply[.systemProxyEnabled])

        helperReapply.setSystemProxyHandler = { _, _, _ in
            .failure(.remoteError(code: "proxyFailed", message: "port reapply apply failed"))
        }
        activePort.withLock { $0 = 7899 }
        await coordinatorReapply.handleCoreReloadCompleted()
        #expect(helperReapply.restoreSystemProxyCount == 1)
        #expect(!coordinatorReapply.isSystemProxyActive)
        #expect(coordinatorReapply.activeSystemProxyPort == nil)
        #expect(!prefsReapply[.systemProxyEnabled])
        #expect(coordinatorReapply.notice == .systemProxyFailed("port reapply apply failed"))
    }

    @Test func portReapplyVerifiesConfigdAdoptionAndRollsBackOnTimeout() async {
        func snapshot(port: Int) -> SystemProxySnapshot {
            SystemProxySnapshot(
                httpEnabled: true,
                httpHost: "127.0.0.1",
                httpPort: port,
                httpsEnabled: true,
                httpsHost: "127.0.0.1",
                httpsPort: port,
                socksEnabled: true,
                socksHost: "127.0.0.1",
                socksPort: port
            )
        }

        // 1. Port reapply waits for configd to adopt the new port (7899) and succeeds once adopted.
        let clock1 = SteppingTestClock()
        let monitor1 = MockSystemProxyMonitor(initialSnapshot: snapshot(port: 7890))
        let helper1 = MockHelperClient(status: .enabled)
        let prefs1 = MockPreferencesStore()
        let currentPort1 = OSAllocatedUnfairLock(initialState: UInt16(7890))
        let coordinator1 = TakeoverCoordinator(
            helperClient: helper1,
            systemProxyMonitor: monitor1,
            preferences: prefs1,
            clock: clock1,
            coreState: {
                .running(
                    CoreRunningInfo(
                        profile: .standby,
                        ports: CorePorts(mixed: currentPort1.withLock { $0 }, controller: 9090),
                        mode: .rule,
                        overrides: []
                    )
                )
            },
            reloadCoreWithTUN: { _ in }
        )
        await coordinator1.setSystemProxyEnabled(true)
        #expect(coordinator1.isSystemProxyActive)
        #expect(coordinator1.activeSystemProxyPort == 7890)

        var sleeps1 = clock1.sleeps.makeAsyncIterator()
        currentPort1.withLock { $0 = 7899 }
        let reapplyTask1 = Task { await coordinator1.handleCoreReloadCompleted() }

        let s1 = await sleeps1.next()
        #expect(s1?.duration == .seconds(4))
        #expect(coordinator1.isSystemProxyBusy)
        monitor1.emit(snapshot(port: 7899))
        await reapplyTask1.value

        #expect(coordinator1.isSystemProxyActive)
        #expect(coordinator1.activeSystemProxyPort == 7899)
        #expect(prefs1[.systemProxyEnabled])
        #expect(helper1.restoreSystemProxyCount == 0)
        #expect(coordinator1.notice == nil)

        // 2. Port reapply times out when configd never adopts 7899 -> restores proxy, clears pref, sets notice.
        let clock2 = ImmediateAdvancingClock()
        let monitor2 = MockSystemProxyMonitor(initialSnapshot: snapshot(port: 7890))
        let helper2 = MockHelperClient(status: .enabled)
        let prefs2 = MockPreferencesStore()
        let currentPort2 = OSAllocatedUnfairLock(initialState: UInt16(7890))
        let coordinator2 = TakeoverCoordinator(
            helperClient: helper2,
            systemProxyMonitor: monitor2,
            preferences: prefs2,
            clock: clock2,
            coreState: {
                .running(
                    CoreRunningInfo(
                        profile: .standby,
                        ports: CorePorts(mixed: currentPort2.withLock { $0 }, controller: 9090),
                        mode: .rule,
                        overrides: []
                    )
                )
            },
            reloadCoreWithTUN: { _ in }
        )
        await coordinator2.setSystemProxyEnabled(true)
        #expect(coordinator2.isSystemProxyActive)

        currentPort2.withLock { $0 = 7899 }
        await coordinator2.handleCoreReloadCompleted()

        #expect(clock2.recordedDurations == [.seconds(4)])
        #expect(!coordinator2.isSystemProxyActive)
        #expect(coordinator2.activeSystemProxyPort == nil)
        #expect(!prefs2[.systemProxyEnabled])
        #expect(helper2.restoreSystemProxyCount == 1)
        #expect(coordinator2.notice == .systemProxyFailed("System proxy was not applied."))
    }

    @Test func beginStoppingCancelsInFlightHungPingImmediatelyAndUnblocksTeardownOnQuit() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )

        struct CancellablePingState {
            var entered = false
            var enteredWaiter: CheckedContinuation<Void, Never>?
            var pingContinuation: CheckedContinuation<Result<HelperPingInfo, HelperClientError>, Never>?
            var cancelled = false
        }
        let pingState = OSAllocatedUnfairLock(initialState: CancellablePingState())
        let helper = MockHelperClient(
            status: .enabled,
            pingHandler: {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        let (waiter, alreadyCancelled) = pingState.withLock {
                            state -> (CheckedContinuation<Void, Never>?, Bool) in
                            state.entered = true
                            let pending = state.enteredWaiter
                            state.enteredWaiter = nil
                            if state.cancelled {
                                return (pending, true)
                            }
                            state.pingContinuation = continuation
                            return (pending, false)
                        }
                        waiter?.resume()
                        if alreadyCancelled {
                            continuation.resume(returning: .failure(.connectionInterrupted))
                        }
                    }
                } onCancel: {
                    let pending = pingState.withLock {
                        state -> CheckedContinuation<Result<HelperPingInfo, HelperClientError>, Never>? in
                        state.cancelled = true
                        let cont = state.pingContinuation
                        state.pingContinuation = nil
                        return cont
                    }
                    pending?.resume(returning: .failure(.connectionInterrupted))
                }
            }
        )
        let coordinator = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(),
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        let toggleTask = Task { await coordinator.setSystemProxyEnabled(true) }
        await withCheckedContinuation { continuation in
            let alreadyEntered = pingState.withLock { state -> Bool in
                if state.entered { return true }
                state.enteredWaiter = continuation
                return false
            }
            if alreadyEntered {
                continuation.resume()
            }
        }

        // Quitting during an indefinitely hung ping() must cancel activeReadinessTask immediately so
        // teardownOnQuit() finishes in milliseconds rather than waiting for an XPC timeout.
        let startNanos = DispatchTime.now().uptimeNanoseconds
        await coordinator.teardownOnQuit()
        await toggleTask.value
        let elapsedMs = (DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000

        #expect(pingState.withLock { $0.cancelled })
        #expect(elapsedMs < 3_000)
        #expect(!coordinator.isSystemProxyActive)
        #expect(!coordinator.isSystemProxyBusy)
        #expect(helper.setSystemProxyCalls.isEmpty)
        #expect(helper.unregisterCount == 0)
        #expect(helper.registerCount == 0)
    }

    @Test func q9StartupDoesNotBypassRequiresApprovalWhenStaleHelperStillAnswersPing() async {
        // Regression test: if an older helper process still answers `ping()` while SMAppService
        // reports `.requiresApproval`, Q9 startup MUST check registrationStatus() first and refuse
        // to restore takeover without pinging, registering, or opening Login Items.
        let prefs = MockPreferencesStore(values: [
            "takeover.systemProxyEnabled": true,
            "takeover.tunEnabled": true,
        ])
        let helper = MockHelperClient(
            status: .requiresApproval,
            pingHandler: {
                .success(
                    HelperPingInfo(
                        protocolVersion: 1,
                        helperPID: 7777,
                        bundleIdentifier: "io.github.jojojotarou.mew",
                        hostAppBundlePath: "/Applications/Mew.app"
                    )
                )
            }
        )
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: prefs),
                helperClient: helper
            )
        )

        model.start()
        await waitUntilRunning(model.core)

        #expect(helper.pingCount == 0)
        #expect(helper.registerCount == 0)
        #expect(helper.unregisterCount == 0)
        #expect(helper.openLoginItemsSettingsCount == 0)
        #expect(helper.setSystemProxyCalls.isEmpty)
        #expect(helper.publishDNSCalls.isEmpty)
        #expect(!model.takeover.isSystemProxyActive)
        #expect(!model.takeover.isTUNActive)
        #expect(!model.takeover.isAwaitingHelperApproval)
        #expect(model.takeover.notice == .tunApprovalDeclined)
        await model.stop()
    }

    @Test func beginStoppingDrainsQueuedMutationWaitersImmediatelyWhileTeardownStillAcquiresQueue() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let activeGate = AsyncGate()
        let helper = MockHelperClient(
            status: .enabled,
            setSystemProxyHandler: { _, _, _ in
                await activeGate.wait()
                return .success(())
            }
        )
        let coordinator = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(),
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        // 1. Occupy the serialized mutation queue with an active setSystemProxyEnabled(true).
        let activeTask = Task { await coordinator.setSystemProxyEnabled(true) }
        await activeGate.waitUntilEntered()

        // 2. Queue three normal callers behind the active mutation and wait on explicit @MainActor
        //    signals so every caller is guaranteed to have suspended in `mutationQueue.waiters`.
        let executedCount = OSAllocatedUnfairLock(initialState: 0)
        let cancelledEntered = AsyncGate()
        let reloadEntered = AsyncGate()
        let tunEntered = AsyncGate()
        let cancelledTask = Task { @MainActor in
            cancelledEntered.release()
            await coordinator.performCoreReload { _ in
                executedCount.withLock { $0 += 1 }
            }
        }
        let queuedReloadTask = Task { @MainActor in
            reloadEntered.release()
            await coordinator.performCoreReload { _ in
                executedCount.withLock { $0 += 1 }
            }
        }
        let queuedTUNToggleTask = Task { @MainActor in
            tunEntered.release()
            await coordinator.setTUNEnabled(true)
        }
        await cancelledEntered.wait()
        await reloadEntered.wait()
        await tunEntered.wait()

        // 3. Cancelling a single queued waiter unblocks it immediately while activeGate is still held.
        cancelledTask.cancel()
        await cancelledTask.value

        // 4. beginStopping() drains all remaining normal waiters immediately WITHOUT waiting for activeGate.
        coordinator.beginStopping()
        await queuedReloadTask.value
        await queuedTUNToggleTask.value
        #expect(executedCount.withLock { $0 } == 0)
        #expect(helper.publishDNSCalls.isEmpty)

        // 5. teardownOnQuit() (allowDuringShutdown: true) still waits for the active mutation and
        //    acquires the queue cleanly once activeGate unwinds, restoring system proxy.
        let teardownEntered = AsyncGate()
        let teardownTask = Task { @MainActor in
            teardownEntered.release()
            await coordinator.teardownOnQuit()
        }
        await teardownEntered.wait()
        activeGate.release()
        await activeTask.value
        await teardownTask.value

        #expect(helper.restoreSystemProxyCount == 1)
        #expect(!coordinator.isSystemProxyActive)
    }

    @Test func cancelledMutationAfterQueueHandoffSkipsOperationAndReleasesQueue() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let monitor = MockSystemProxyMonitor()
        let prefs = MockPreferencesStore()
        let helper = MockHelperClient(status: .enabled, linkedSystemProxyMonitor: monitor)
        let coordinator = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: monitor,
            preferences: prefs,
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        // Enable System Proxy first so a cancelled disable must NOT clear active state or saved preference.
        await coordinator.setSystemProxyEnabled(true)
        #expect(coordinator.isSystemProxyActive)
        #expect(prefs[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 0)

        // 1. Hold the mutation queue on activeGate, then cancel the queued disableTask synchronously
        //    on the SAME @MainActor turn right after `performSerialized`'s `defer` pops & resumes it.
        let activeGate = AsyncGate()
        var handoffTask: Task<Void, Never>?
        let activeTask = Task { @MainActor in
            await coordinator.performCoreReload { _ in
                await activeGate.wait()
            }
            handoffTask?.cancel()
        }
        await activeGate.waitUntilEntered()

        // 2. Queue setSystemProxyEnabled(false) behind activeTask and synchronize on @MainActor so
        //    disableTask is guaranteed to be suspended in `mutationQueue.waiters` before release.
        let disableEntered = AsyncGate()
        let disableTask = Task { @MainActor in
            disableEntered.release()
            await coordinator.setSystemProxyEnabled(false)
        }
        handoffTask = disableTask
        await disableEntered.wait()

        // 3. Release activeGate -> activeTask hands off the turn to disableTask and cancels it before
        //    disableTask resumes on @MainActor.
        activeGate.release()
        await activeTask.value
        await disableTask.value

        #expect(coordinator.isSystemProxyActive)
        #expect(prefs[.systemProxyEnabled])
        #expect(helper.restoreSystemProxyCount == 0)

        // 4. Confirm the cancelled handoff still executed its `defer` and released the queue.
        let followerRan = OSAllocatedUnfairLock(initialState: false)
        await coordinator.performCoreReload { _ in
            followerRan.withLock { $0 = true }
        }
        #expect(followerRan.withLock { $0 })
    }

    @Test func systemSettingsCloseWithoutApprovalImmediatelyDeclinesApprovalWait() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )

        // 1. System Proxy: System Settings opens, then user closes it without enabling Mew ->
        //    wakes up immediately, checks once after 200ms grace period, stops spinner, shows declined.
        let clock1 = SteppingTestClock()
        let settingsMonitor1 = MockSystemSettingsMonitor(isRunning: false)
        let helper1 = MockHelperClient(
            status: .requiresApproval,
            openLoginItemsSettingsHandler: {
                settingsMonitor1.isSystemSettingsRunning = true
            }
        )
        let prefs1 = MockPreferencesStore()
        let coordinator1 = TakeoverCoordinator(
            helperClient: helper1,
            systemProxyMonitor: MockSystemProxyMonitor(),
            systemSettingsMonitor: settingsMonitor1,
            preferences: prefs1,
            clock: clock1,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleeps1 = clock1.sleeps.makeAsyncIterator()
        let proxyTask = Task { await coordinator1.setSystemProxyEnabled(true) }

        let firstPollSleep = await sleeps1.next()
        #expect(firstPollSleep?.duration == .milliseconds(500))
        #expect(coordinator1.isAwaitingHelperApproval)
        #expect(coordinator1.isSystemProxyBusy)
        #expect(coordinator1.notice == .awaitingHelperApproval)
        #expect(helper1.registerCount == 1)
        #expect(helper1.openLoginItemsSettingsCount == 1)

        // User closes System Settings without approving Mew -> cancels the 500ms sleep immediately
        // and enters the 200ms race-guard grace sleep.
        settingsMonitor1.simulateTermination()
        let graceSleep = await sleeps1.next()
        #expect(graceSleep?.duration == .milliseconds(200))
        graceSleep?.end()

        await proxyTask.value
        #expect(!coordinator1.isAwaitingHelperApproval)
        #expect(!coordinator1.isSystemProxyBusy)
        #expect(!coordinator1.isSystemProxyActive)
        #expect(!prefs1[.systemProxyEnabled])
        #expect(coordinator1.notice == .systemProxyApprovalDeclined)
        #expect(helper1.setSystemProxyCalls.isEmpty)
        #expect(settingsMonitor1.subscriberCount == 0)

        // 2. TUN Mode: same immediate decline path shows .tunApprovalDeclined.
        let clock2 = SteppingTestClock()
        let settingsMonitor2 = MockSystemSettingsMonitor(isRunning: false)
        let helper2 = MockHelperClient(
            status: .requiresApproval,
            openLoginItemsSettingsHandler: {
                settingsMonitor2.isSystemSettingsRunning = true
            }
        )
        let coordinator2 = TakeoverCoordinator(
            helperClient: helper2,
            systemProxyMonitor: MockSystemProxyMonitor(),
            systemSettingsMonitor: settingsMonitor2,
            preferences: MockPreferencesStore(),
            clock: clock2,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleeps2 = clock2.sleeps.makeAsyncIterator()
        let tunTask = Task { await coordinator2.setTUNEnabled(true) }
        _ = await sleeps2.next()
        #expect(coordinator2.isAwaitingHelperApproval)
        #expect(coordinator2.isTUNBusy)

        settingsMonitor2.simulateTermination()
        let graceSleep2 = await sleeps2.next()
        #expect(graceSleep2?.duration == .milliseconds(200))
        graceSleep2?.end()

        await tunTask.value
        #expect(!coordinator2.isAwaitingHelperApproval)
        #expect(!coordinator2.isTUNBusy)
        #expect(!coordinator2.isTUNActive)
        #expect(coordinator2.notice == .tunApprovalDeclined)
        #expect(settingsMonitor2.subscriberCount == 0)
    }

    @Test func systemSettingsInstantCloseAfterApprovalStillCompletesTakeover() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )

        // Case A: User toggles Mew ON in System Settings and closes System Settings immediately,
        // and SMAppService already reflects `.enabled` on the first post-termination check.
        let clockA = SteppingTestClock()
        let settingsMonitorA = MockSystemSettingsMonitor(isRunning: false)
        let proxyMonitorA = MockSystemProxyMonitor()
        let helperA = MockHelperClient(
            status: .requiresApproval,
            openLoginItemsSettingsHandler: {
                settingsMonitorA.isSystemSettingsRunning = true
            },
            linkedSystemProxyMonitor: proxyMonitorA
        )
        let prefsA = MockPreferencesStore()
        let coordinatorA = TakeoverCoordinator(
            helperClient: helperA,
            systemProxyMonitor: proxyMonitorA,
            systemSettingsMonitor: settingsMonitorA,
            preferences: prefsA,
            clock: clockA,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleepsA = clockA.sleeps.makeAsyncIterator()
        let taskA = Task { await coordinatorA.setSystemProxyEnabled(true) }
        _ = await sleepsA.next()
        #expect(coordinatorA.isAwaitingHelperApproval)

        helperA.status = .enabled
        settingsMonitorA.simulateTermination()
        await taskA.value

        #expect(!coordinatorA.isAwaitingHelperApproval)
        #expect(coordinatorA.isSystemProxyActive)
        #expect(prefsA[.systemProxyEnabled])
        #expect(coordinatorA.notice == nil)
        #expect(helperA.setSystemProxyCalls.count == 1)
        #expect(settingsMonitorA.subscriberCount == 0)

        // Case B: User toggles Mew ON and closes System Settings before SMAppService updates;
        // status flips to `.enabled` during the 200ms grace interval -> completes takeover cleanly!
        let clockB = SteppingTestClock()
        let settingsMonitorB = MockSystemSettingsMonitor(isRunning: false)
        let proxyMonitorB = MockSystemProxyMonitor()
        let helperB = MockHelperClient(
            status: .requiresApproval,
            openLoginItemsSettingsHandler: {
                settingsMonitorB.isSystemSettingsRunning = true
            },
            linkedSystemProxyMonitor: proxyMonitorB
        )
        let prefsB = MockPreferencesStore()
        let coordinatorB = TakeoverCoordinator(
            helperClient: helperB,
            systemProxyMonitor: proxyMonitorB,
            systemSettingsMonitor: settingsMonitorB,
            preferences: prefsB,
            clock: clockB,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleepsB = clockB.sleeps.makeAsyncIterator()
        let taskB = Task { await coordinatorB.setSystemProxyEnabled(true) }
        _ = await sleepsB.next()
        #expect(coordinatorB.isAwaitingHelperApproval)

        // Termination arrives while status is STILL .requiresApproval -> enters 200ms grace sleep.
        settingsMonitorB.simulateTermination()
        let graceSleepB = await sleepsB.next()
        #expect(graceSleepB?.duration == .milliseconds(200))
        // SMAppService catches up before the final check!
        helperB.status = .enabled
        graceSleepB?.end()

        await taskB.value
        #expect(!coordinatorB.isAwaitingHelperApproval)
        #expect(coordinatorB.isSystemProxyActive)
        #expect(prefsB[.systemProxyEnabled])
        #expect(coordinatorB.notice == nil)
        #expect(helperB.setSystemProxyCalls.count == 1)
        #expect(settingsMonitorB.subscriberCount == 0)
    }

    @Test func systemSettingsSlowLaunchOrStayingOpenDoesNotPrematurelyCancelApproval() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let clock = SteppingTestClock()
        let settingsMonitor = MockSystemSettingsMonitor(isRunning: false)
        let proxyMonitor = MockSystemProxyMonitor()
        let helper = MockHelperClient(
            status: .requiresApproval,
            linkedSystemProxyMonitor: proxyMonitor
        )
        let coordinator = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: proxyMonitor,
            systemSettingsMonitor: settingsMonitor,
            preferences: MockPreferencesStore(),
            clock: clock,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleeps = clock.sleeps.makeAsyncIterator()
        let task = Task { await coordinator.setSystemProxyEnabled(true) }

        // Poll #1: System Settings has NOT finished launching yet (`isRunning == false`, `sawSystemSettingsRunning == false`).
        // Must NOT cancel prematurely!
        let sleep1 = await sleeps.next()
        #expect(sleep1?.duration == .milliseconds(500))
        #expect(coordinator.isAwaitingHelperApproval)
        #expect(coordinator.notice == .awaitingHelperApproval)
        sleep1?.end()

        // Poll #2: Still launching (`isRunning == false`) -> still keeps waiting.
        let sleep2 = await sleeps.next()
        #expect(sleep2?.duration == .milliseconds(500))
        #expect(coordinator.isAwaitingHelperApproval)

        // Poll #3: System Settings is now running and stays open (e.g. Touch ID / password sheet active).
        settingsMonitor.isSystemSettingsRunning = true
        sleep2?.end()
        let sleep3 = await sleeps.next()
        #expect(sleep3?.duration == .milliseconds(500))
        #expect(coordinator.isAwaitingHelperApproval)

        // Poll #4: User completes authentication and enables Mew while System Settings stays open.
        helper.status = .enabled
        sleep3?.end()

        await task.value
        #expect(!coordinator.isAwaitingHelperApproval)
        #expect(coordinator.isSystemProxyActive)
        #expect(coordinator.notice == nil)
        #expect(helper.setSystemProxyCalls.count == 1)
        #expect(settingsMonitor.subscriberCount == 0)
    }

    @Test func delayedTerminationNotificationDuringGraceSleepDoesNotDiscardApprovalOrDeclinedNotice() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )

        // Case A: Poll observes `isSystemSettingsRunning == false` BEFORE the termination notification
        // arrives, enters the 200ms settle sleep, THEN the delayed notification arrives mid-sleep.
        // The settle sleep MUST NOT be cancelled, and approval flipped during grace still succeeds.
        let clockA = SteppingTestClock()
        let settingsMonitorA = MockSystemSettingsMonitor(isRunning: false)
        let proxyMonitorA = MockSystemProxyMonitor()
        let helperA = MockHelperClient(
            status: .requiresApproval,
            openLoginItemsSettingsHandler: {
                settingsMonitorA.isSystemSettingsRunning = true
            },
            linkedSystemProxyMonitor: proxyMonitorA
        )
        let prefsA = MockPreferencesStore()
        let coordinatorA = TakeoverCoordinator(
            helperClient: helperA,
            systemProxyMonitor: proxyMonitorA,
            systemSettingsMonitor: settingsMonitorA,
            preferences: prefsA,
            clock: clockA,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleepsA = clockA.sleeps.makeAsyncIterator()
        let taskA = Task { await coordinatorA.setSystemProxyEnabled(true) }
        let pollSleepA = await sleepsA.next()
        #expect(pollSleepA?.duration == .milliseconds(500))

        // Running-state check detects closure BEFORE notification arrives.
        settingsMonitorA.isSystemSettingsRunning = false
        pollSleepA?.end()

        let graceSleepA = await sleepsA.next()
        #expect(graceSleepA?.duration == .milliseconds(200))

        // Synchronize on termination observer cancellation before delivering the delayed notification.
        let cancelledA = await settingsMonitorA.waitForCancellation()
        #expect(cancelledA)
        #expect(settingsMonitorA.cancellationCount == 1)
        #expect(settingsMonitorA.subscriberCount == 0)
        settingsMonitorA.simulateTermination()
        helperA.status = .enabled
        graceSleepA?.end()

        await taskA.value
        #expect(!coordinatorA.isAwaitingHelperApproval)
        #expect(coordinatorA.isSystemProxyActive)
        #expect(prefsA[.systemProxyEnabled])
        #expect(coordinatorA.notice == nil)
        #expect(helperA.setSystemProxyCalls.count == 1)

        // Case B: Same delayed-notification ordering when user did NOT enable Mew -> must still surface
        // `.systemProxyApprovalDeclined` (never silently suppressed as `.cancelled`).
        let clockB = SteppingTestClock()
        let settingsMonitorB = MockSystemSettingsMonitor(isRunning: false)
        let helperB = MockHelperClient(
            status: .requiresApproval,
            openLoginItemsSettingsHandler: {
                settingsMonitorB.isSystemSettingsRunning = true
            }
        )
        let coordinatorB = TakeoverCoordinator(
            helperClient: helperB,
            systemProxyMonitor: MockSystemProxyMonitor(),
            systemSettingsMonitor: settingsMonitorB,
            preferences: MockPreferencesStore(),
            clock: clockB,
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleepsB = clockB.sleeps.makeAsyncIterator()
        let taskB = Task { await coordinatorB.setSystemProxyEnabled(true) }
        let pollSleepB = await sleepsB.next()
        settingsMonitorB.isSystemSettingsRunning = false
        pollSleepB?.end()

        let graceSleepB = await sleepsB.next()
        #expect(graceSleepB?.duration == .milliseconds(200))
        let cancelledB = await settingsMonitorB.waitForCancellation()
        #expect(cancelledB)
        #expect(settingsMonitorB.cancellationCount == 1)
        #expect(settingsMonitorB.subscriberCount == 0)
        settingsMonitorB.simulateTermination()
        graceSleepB?.end()

        await taskB.value
        #expect(!coordinatorB.isAwaitingHelperApproval)
        #expect(!coordinatorB.isSystemProxyActive)
        #expect(coordinatorB.notice == .systemProxyApprovalDeclined)
    }

    @Test func startupSilentRecoveryAbortsQuietlyIfApprovalRevokedBeforeReplaceRegistration() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let prefs = MockPreferencesStore(values: ["takeover.systemProxyEnabled": true])
        let helperRef = OSAllocatedUnfairLock<MockHelperClient?>(initialState: nil)
        let helper = MockHelperClient(
            status: .enabled,
            pingHandler: {
                // User revokes Login Items approval between startup's initial status read and replaceRegistration.
                helperRef.withLock { $0 }?.status = .requiresApproval
                return .failure(.connectionInterrupted)
            }
        )
        helperRef.withLock { $0 = helper }

        let coordinator = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: prefs,
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        await coordinator.restoreOnStartup()

        #expect(helper.unregisterCount == 0)
        #expect(helper.registerCount == 0)
        #expect(helper.openLoginItemsSettingsCount == 0)
        #expect(helper.setSystemProxyCalls.isEmpty)
        #expect(!coordinator.isSystemProxyActive)
        #expect(coordinator.notice == nil)
    }

    @Test func cancellationDuringUnregisterRepairsRegistrationWithoutProceedingToTakeover() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let prefs = MockPreferencesStore(values: ["takeover.systemProxyEnabled": true])
        let unregisterGate = AsyncGate()
        let helperRef = OSAllocatedUnfairLock<MockHelperClient?>(initialState: nil)
        let helper = MockHelperClient(
            status: .enabled,
            registerHandler: {
                helperRef.withLock { $0 }?.status = .enabled
                return .success(())
            },
            unregisterHandler: {
                await unregisterGate.wait()
                helperRef.withLock { $0 }?.status = .notRegistered
                return .success(())
            },
            pingHandler: {
                .failure(.connectionInterrupted)
            }
        )
        helperRef.withLock { $0 = helper }

        let coordinator = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: prefs,
            clock: ImmediateAdvancingClock(),
            expectedHostAppBundlePath: "/Applications/Mew.app",
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        let toggleTask = Task { await coordinator.setSystemProxyEnabled(true) }
        await unregisterGate.waitUntilEntered()

        // Cancel interactive recovery while `unregister()` is in flight on a previously `.enabled` helper.
        toggleTask.cancel()
        unregisterGate.release()
        await toggleTask.value

        // Bounded uncancelled repair MUST re-register so the approved helper is not left `.notRegistered`,
        // while readiness wait and takeover stay cancelled.
        #expect(helper.unregisterCount == 1)
        #expect(helper.registerCount == 1)
        #expect(helper.status == .enabled)
        #expect(helper.setSystemProxyCalls.isEmpty)
        #expect(helper.openLoginItemsSettingsCount == 0)
        #expect(!coordinator.isSystemProxyActive)
    }

    @Test func registerSigningFailureWhileRequiresApprovalSurfacesUnavailableInsteadOfOpeningLoginItems() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let helper = MockHelperClient(
            status: .requiresApproval,
            registerHandler: {
                // Simulates LiveHelperClient mapping kSMErrorInvalidSignature to `.unavailable`
                // even though the previously cached BTM status is still `.requiresApproval`.
                .failure(.unavailable)
            }
        )
        let coordinator = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(),
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        await coordinator.setSystemProxyEnabled(true)

        #expect(helper.registerCount >= 1)
        #expect(helper.openLoginItemsSettingsCount == 0)
        #expect(!coordinator.isAwaitingHelperApproval)
        #expect(!coordinator.isSystemProxyActive)
        #expect(coordinator.notice == .helperUnavailable)
    }

    @Test func startupRechecksEnabledStatusAfterSuccessfulInitialAndReadinessPings() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let pingOK = HelperPingInfo(
            protocolVersion: 1,
            helperPID: 8181,
            bundleIdentifier: "io.github.jojojotarou.mew",
            hostAppBundlePath: "/Applications/Mew.app"
        )

        // Case A: Approval is revoked while the initial startup fast-path ping succeeds.
        let helperARef = OSAllocatedUnfairLock<MockHelperClient?>(initialState: nil)
        let helperA = MockHelperClient(
            status: .enabled,
            pingHandler: {
                helperARef.withLock { $0 }?.status = .requiresApproval
                return .success(pingOK)
            }
        )
        helperARef.withLock { $0 = helperA }
        let coordinatorA = TakeoverCoordinator(
            helperClient: helperA,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(values: ["takeover.systemProxyEnabled": true]),
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        await coordinatorA.restoreOnStartup()
        #expect(helperA.pingCount == 1)
        #expect(helperA.setSystemProxyCalls.isEmpty)
        #expect(!coordinatorA.isSystemProxyActive)
        #expect(coordinatorA.notice == nil)

        // Case B: Initial ping fails, silent replace succeeds, then approval is revoked during the
        // readiness ping that answers `.success` -> must still refuse takeover quietly.
        let pingAttemptB = OSAllocatedUnfairLock(initialState: 0)
        let helperBRef = OSAllocatedUnfairLock<MockHelperClient?>(initialState: nil)
        let helperB = MockHelperClient(
            status: .enabled,
            registerHandler: {
                helperBRef.withLock { $0 }?.status = .enabled
                return .success(())
            },
            pingHandler: {
                let n = pingAttemptB.withLock { count -> Int in
                    count += 1
                    return count
                }
                if n == 1 {
                    return .failure(.connectionInterrupted)
                }
                helperBRef.withLock { $0 }?.status = .requiresApproval
                return .success(pingOK)
            }
        )
        helperBRef.withLock { $0 = helperB }
        let coordinatorB = TakeoverCoordinator(
            helperClient: helperB,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(values: ["takeover.systemProxyEnabled": true]),
            clock: ImmediateAdvancingClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        await coordinatorB.restoreOnStartup()
        #expect(helperB.pingCount == 2)
        #expect(helperB.setSystemProxyCalls.isEmpty)
        #expect(!coordinatorB.isSystemProxyActive)
        #expect(coordinatorB.notice == nil)
    }

    @Test func cancellationRepairCapsSleepToTwoSecondBudgetAndStopsWithoutExtraRetry() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let unregisterGate = AsyncGate()
        let clock = SteppingTestClock()
        let helperRef = OSAllocatedUnfairLock<MockHelperClient?>(initialState: nil)
        let helper = MockHelperClient(
            status: .enabled,
            registerHandler: {
                .failure(.unavailable)
            },
            unregisterHandler: {
                await unregisterGate.wait()
                helperRef.withLock { $0 }?.status = .notRegistered
                return .success(())
            },
            pingHandler: {
                .success(
                    HelperPingInfo(
                        protocolVersion: 1,
                        helperPID: 4242,
                        bundleIdentifier: "io.github.jojojotarou.mew",
                        hostAppBundlePath: "/Other/Worktree/Mew.app"
                    )
                )
            }
        )
        helperRef.withLock { $0 = helper }

        // Use a 600ms retry interval with the 2s repair cap so the last sleep MUST be capped to 200ms
        // (600 + 600 + 600 + 200 = 2000ms) and NO extra retry may start once elapsed reaches 2000ms.
        let coordinator = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(),
            clock: clock,
            expectedHostAppBundlePath: "/Applications/Mew.app",
            registerRetryInterval: .milliseconds(600),
            registerRetryTimeout: .seconds(5),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleeps = clock.sleeps.makeAsyncIterator()
        let toggleTask = Task { await coordinator.setSystemProxyEnabled(true) }
        await unregisterGate.waitUntilEntered()
        toggleTask.cancel()
        unregisterGate.release()

        let sleep1 = await sleeps.next()
        #expect(sleep1?.duration == .milliseconds(600))
        sleep1?.end()

        let sleep2 = await sleeps.next()
        #expect(sleep2?.duration == .milliseconds(600))
        sleep2?.end()

        let sleep3 = await sleeps.next()
        #expect(sleep3?.duration == .milliseconds(600))
        sleep3?.end()

        let sleep4 = await sleeps.next()
        #expect(sleep4?.duration == .milliseconds(200))
        sleep4?.end()

        await toggleTask.value
        // Exactly 4 register attempts (at t=0, 600ms, 1200ms, 1800ms); sleep4 caps at 200ms (t=2000ms)
        // and exits WITHOUT launching a 5th attempt past the 2s budget.
        #expect(helper.registerCount == 4)
        #expect(clock.now == SteppingTestClock.Instant(offset: .seconds(2)))
    }

    @Test func readinessInvalidationToRequiresApprovalUnloadsStaleJobAndRequestsReapprovalInteractively() async {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let pingOK = HelperPingInfo(
            protocolVersion: 1,
            helperPID: 9090,
            bundleIdentifier: "io.github.jojojotarou.mew",
            hostAppBundlePath: "/Applications/Mew.app"
        )

        // Case A (interactive): Helper starts `.enabled` (old BTM LWCR), initial ping fails
        // (new ad-hoc CDHash), replaceRegistration keeps `.enabled`, then Step 5 launchd
        // invalidates BTM to `.requiresApproval`. Coordinator must unload the stale crashing
        // job, re-register the fresh BTM item, open Login Items once, and succeed after approval.
        let clockA = SteppingTestClock()
        let monitorA = MockSystemProxyMonitor()
        let pingAttemptA = OSAllocatedUnfairLock(initialState: 0)
        let helperARef = OSAllocatedUnfairLock<MockHelperClient?>(initialState: nil)
        let helperA = MockHelperClient(
            status: .enabled,
            registerHandler: {
                let helper = helperARef.withLock { $0 }
                if (helper?.registerCount ?? 0) == 1 {
                    // First replaceRegistration sees old BTM item still `.enabled` (old LWCR).
                    helper?.status = .enabled
                    return .success(())
                }
                // Second replaceRegistration submits the newly invalidated BTM item (new LWCR).
                helper?.status = .requiresApproval
                return .failure(.notApproved)
            },
            pingHandler: {
                let n = pingAttemptA.withLock { count -> Int in
                    count += 1
                    return count
                }
                let helper = helperARef.withLock { $0 }
                if n == 1 {
                    // Initial ping fails (CDHash mismatch).
                    return .failure(.connectionInterrupted)
                }
                if n == 2 {
                    // Step 5 first ping: launchd hits Launch Constraint Violation -> BTM invalidates to .requiresApproval.
                    helper?.status = .requiresApproval
                    return .failure(.connectionInterrupted)
                }
                // After user approves the new BTM item, helper responds cleanly.
                return .success(pingOK)
            },
            linkedSystemProxyMonitor: monitorA
        )
        helperARef.withLock { $0 = helperA }
        let prefsA = MockPreferencesStore()
        let coordinatorA = TakeoverCoordinator(
            helperClient: helperA,
            systemProxyMonitor: monitorA,
            preferences: prefsA,
            clock: clockA,
            expectedHostAppBundlePath: "/Applications/Mew.app",
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        var sleepsA = clockA.sleeps.makeAsyncIterator()
        let taskA = Task { await coordinatorA.setSystemProxyEnabled(true) }
        let approvalSleepA = await sleepsA.next()
        #expect(approvalSleepA?.duration == .milliseconds(500))
        #expect(helperA.unregisterCount == 2)
        #expect(helperA.registerCount == 2)
        #expect(helperA.openLoginItemsSettingsCount == 1)
        #expect(coordinatorA.isAwaitingHelperApproval)
        #expect(coordinatorA.notice == .awaitingHelperApproval)

        helperA.status = .enabled
        approvalSleepA?.end()
        await taskA.value

        #expect(!coordinatorA.isAwaitingHelperApproval)
        #expect(coordinatorA.isSystemProxyActive)
        #expect(prefsA[.systemProxyEnabled])
        #expect(coordinatorA.notice == nil)

        // Case B (non-interactive startup): Same LWCR invalidation during Step 5 unloads the
        // crashing stale launchd job quietly without opening Login Items or showing an error notice.
        let pingAttemptB = OSAllocatedUnfairLock(initialState: 0)
        let helperBRef = OSAllocatedUnfairLock<MockHelperClient?>(initialState: nil)
        let helperB = MockHelperClient(
            status: .enabled,
            registerHandler: {
                let helper = helperBRef.withLock { $0 }
                if (helper?.registerCount ?? 0) == 1 {
                    helper?.status = .enabled
                    return .success(())
                }
                helper?.status = .requiresApproval
                return .failure(.notApproved)
            },
            pingHandler: {
                let n = pingAttemptB.withLock { count -> Int in
                    count += 1
                    return count
                }
                if n == 2 {
                    helperBRef.withLock { $0 }?.status = .requiresApproval
                }
                return .failure(.connectionInterrupted)
            }
        )
        helperBRef.withLock { $0 = helperB }
        let coordinatorB = TakeoverCoordinator(
            helperClient: helperB,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(values: ["takeover.systemProxyEnabled": true]),
            clock: ImmediateAdvancingClock(),
            expectedHostAppBundlePath: "/Applications/Mew.app",
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )

        await coordinatorB.restoreOnStartup()
        #expect(helperB.unregisterCount == 2)
        #expect(helperB.registerCount == 2)
        #expect(helperB.openLoginItemsSettingsCount == 0)
        #expect(helperB.status == .requiresApproval)
        #expect(!coordinatorB.isSystemProxyActive)
        #expect(!coordinatorB.isAwaitingHelperApproval)
        #expect(coordinatorB.notice == nil)
    }

    private func waitUntilRunning(_ core: CoreController) async {
        while true {
            if case .running = core.state { return }
            await Task.yield()
        }
    }
}

private final class ImmediateAdvancingClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        let offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct State {
        var elapsed: Duration = .zero
        var durations: [Duration] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var now: Instant { Instant(offset: state.withLock { $0.elapsed }) }
    var minimumResolution: Duration { .zero }

    var recordedDurations: [Duration] {
        state.withLock { $0.durations }
    }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try Task.checkCancellation()
        state.withLock { current in
            let delta = deadline.offset - current.elapsed
            if delta > .zero {
                current.durations.append(delta)
                current.elapsed = deadline.offset
            }
        }
        await Task.yield()
        try Task.checkCancellation()
    }
}

private final class SteppingTestClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        let offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    final class Sleep: Sendable {
        let duration: Duration
        private let clock: SteppingTestClock
        private let state = OSAllocatedUnfairLock<State>(initialState: .waiting)

        private enum State {
            case waiting
            case suspended(CheckedContinuation<Void, any Error>)
            case cancelled
            case ended
        }

        fileprivate init(duration: Duration, clock: SteppingTestClock) {
            self.duration = duration
            self.clock = clock
        }

        func end() {
            let result = state.withLock {
                state -> (advance: Bool, continuation: CheckedContinuation<Void, any Error>?) in
                switch state {
                case .waiting:
                    state = .ended
                    return (true, nil)
                case .suspended(let continuation):
                    state = .ended
                    return (true, continuation)
                case .cancelled, .ended:
                    return (false, nil)
                }
            }
            if result.advance {
                clock.elapsed.withLock { $0 += duration }
            }
            result.continuation?.resume()
        }

        fileprivate func suspend(_ continuation: CheckedContinuation<Void, any Error>) {
            let outcome = state.withLock { state -> Result<Void, any Error>? in
                switch state {
                case .waiting:
                    state = .suspended(continuation)
                    return nil
                case .cancelled:
                    return .failure(CancellationError())
                case .ended:
                    return .success(())
                case .suspended:
                    preconditionFailure("SteppingTestClock sleep suspended twice")
                }
            }
            if let outcome {
                continuation.resume(with: outcome)
            }
        }

        fileprivate func cancel() {
            let continuation = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                switch state {
                case .waiting:
                    state = .cancelled
                    return nil
                case .suspended(let continuation):
                    state = .cancelled
                    return continuation
                case .cancelled, .ended:
                    return nil
                }
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    let sleeps: AsyncStream<Sleep>
    private let started: AsyncStream<Sleep>.Continuation
    private let elapsed = OSAllocatedUnfairLock(initialState: Duration.zero)

    init() {
        (sleeps, started) = AsyncStream.makeStream(of: Sleep.self, bufferingPolicy: .unbounded)
    }

    var now: Instant { Instant(offset: elapsed.withLock { $0 }) }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let sleep = Sleep(duration: now.duration(to: deadline), clock: self)
        started.yield(sleep)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { sleep.suspend($0) }
        } onCancel: {
            sleep.cancel()
        }
    }
}

private final class AsyncGate: Sendable {
    private struct State {
        var entered = false
        var enteredWaiter: CheckedContinuation<Void, Never>?
        var releaseContinuation: CheckedContinuation<Void, Never>?
        var released = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func wait() async {
        await withCheckedContinuation { continuation in
            let (enteredWaiter, shouldResume) = state.withLock { current -> (CheckedContinuation<Void, Never>?, Bool) in
                current.entered = true
                let waiter = current.enteredWaiter
                current.enteredWaiter = nil
                if current.released {
                    return (waiter, true)
                }
                current.releaseContinuation = continuation
                return (waiter, false)
            }
            enteredWaiter?.resume()
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { continuation in
            let alreadyEntered = state.withLock { current -> Bool in
                if current.entered { return true }
                current.enteredWaiter = continuation
                return false
            }
            if alreadyEntered {
                continuation.resume()
            }
        }
    }

    func release() {
        let pending = state.withLock { current -> CheckedContinuation<Void, Never>? in
            current.released = true
            let cont = current.releaseContinuation
            current.releaseContinuation = nil
            return cont
        }
        pending?.resume()
    }
}
