import AppRoot
import Foundation
import MenuBarFeature
import Mihomo
import Observation
import Platform
import Profiles
import Runtime
import SettingsFeature
import SubscriptionsFeature
import Testing
import os

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct AppModelTests {
    @Test func initHasNoLaunchSideEffects() {
        let appearance = MockAppearanceService()
        let updater = MockUpdaterService()
        let process = MockCoreProcess()
        let services = AppServices.mock(
            platform: PlatformServices.mock(updater: updater, appearance: appearance),
            coreProcess: process
        )

        let model = AppModel(services: services)

        _ = model
        #expect(appearance.applied.isEmpty)
        #expect(updater.startCount == 0)
        #expect(process.startCalls.isEmpty)
        #expect(model.core.state == .stopped)
        #expect(model.menuBar.coreState == .stopped)
    }

    @Test func startAppliesSavedAppearanceStartsUpdaterOnceAndLaunchesStandbyWithSavedPorts() async {
        let preferences = MockPreferencesStore(values: [
            "appearance": "dark",
            "mixedPort": 7895,
            "controllerPort": 9095,
        ])
        let appearance = MockAppearanceService()
        let updater = MockUpdaterService()
        let process = MockCoreProcess()
        let services = AppServices.mock(
            platform: PlatformServices.mock(updater: updater, preferences: preferences, appearance: appearance),
            coreProcess: process
        )
        let model = AppModel(services: services)

        model.start()
        model.start()

        #expect(appearance.applied == [.dark])
        #expect(updater.startCount == 1)

        await waitUntil(model.core) { state in
            if case .running = state { return true }
            return false
        }

        #expect(process.startCalls.count == 1)
        #expect(process.startCalls[0].ports == CorePorts(mixed: 7895, controller: 9095))
        guard case .running(let info) = model.core.state else {
            Issue.record("Expected running state, got \(model.core.state)")
            return
        }
        #expect(info.profile == .standby)
        #expect(info.ports == CorePorts(mixed: 7895, controller: 9095))
        #expect(model.settings.coreState == model.core.state)
        #expect(model.menuBar.coreState == model.core.state)
    }

    @Test func startLoadsAndStartsSavedActiveSubscriptionYAML() async throws {
        let subscription = Subscription(
            id: "sub-a", name: "Tokyo", url: try #require(URL(string: "https://example.com/a")))
        let yaml = Data("proxies:\n  - name: NodeA\n    type: direct\nrules:\n  - MATCH,DIRECT\n".utf8)
        let store = MockSubscriptionStore(subscriptions: [subscription], texts: ["sub-a": yaml])
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "sub-a"])
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                subscriptionStore: store,
                coreProcess: process
            ))

        model.start()

        await waitUntil(model.core) { state in
            if case .running = state { return true }
            return false
        }

        #expect(process.startCalls.count == 1)
        #expect(process.startCalls[0].configuration.contains("NodeA"))
        guard case .running(let info) = model.core.state else {
            Issue.record("Expected running state, got \(model.core.state)")
            return
        }
        #expect(info.profile == .subscription(id: "sub-a", name: "Tokyo"))
    }

    @Test func staleActiveSubscriptionClearsPreferenceAndStartsStandby() async throws {
        let other = Subscription(id: "sub-b", name: "Osaka", url: try #require(URL(string: "https://example.com/b")))
        let store = MockSubscriptionStore(subscriptions: [other])
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "missing-id"])
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                subscriptionStore: store,
                coreProcess: process
            ))

        await model.reloadCore()

        #expect(preferences[.activeSubscriptionID].isEmpty)
        guard case .running(let info) = model.core.state else {
            Issue.record("Expected standby running state, got \(model.core.state)")
            return
        }
        #expect(info.profile == .standby)
    }

    @Test func switchingActiveSubscriptionReloadsCoreWithNewYAML() async throws {
        let subA = Subscription(id: "sub-a", name: "Tokyo", url: try #require(URL(string: "https://example.com/a")))
        let subB = Subscription(id: "sub-b", name: "Singapore", url: try #require(URL(string: "https://example.com/b")))
        let yamlA = Data("proxies:\n  - name: TokyoNode\n    type: direct\nrules:\n  - MATCH,DIRECT\n".utf8)
        let yamlB = Data("proxies:\n  - name: SingaporeNode\n    type: direct\nrules:\n  - MATCH,DIRECT\n".utf8)
        let store = MockSubscriptionStore(
            subscriptions: [subA, subB],
            texts: ["sub-a": yamlA, "sub-b": yamlB]
        )
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "sub-a"])
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                subscriptionStore: store,
                coreProcess: process
            ))

        await model.reloadCore()
        #expect(process.startCalls.count == 1)
        #expect(process.startCalls[0].configuration.contains("TokyoNode"))

        model.subscriptions.load()
        model.subscriptions.selectActive(id: "sub-b")

        await waitUntil(model.core) { state in
            if case .running(let info) = state {
                return info.profile == .subscription(id: "sub-b", name: "Singapore")
            }
            return false
        }

        #expect(process.startCalls.count == 2)
        #expect(process.startCalls[1].configuration.contains("SingaporeNode"))
    }

    @Test func applyPortsReloadsCoreWithUpdatedPorts() async {
        let preferences = MockPreferencesStore()
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process
            ))

        await model.reloadCore()
        #expect(process.startCalls.count == 1)
        #expect(process.startCalls[0].ports == CorePorts(mixed: 7890, controller: 9090))

        model.settings.mixedPortText = "7899"
        model.settings.controllerPortText = "9099"
        model.settings.applyPorts()

        await waitUntil(model.core) { state in
            if case .running(let info) = state {
                return info.ports == CorePorts(mixed: 7899, controller: 9099)
            }
            return false
        }

        #expect(process.startCalls.count == 2)
        #expect(process.startCalls[1].ports == CorePorts(mixed: 7899, controller: 9099))

        // Clearing controller port reverts to Auto (0 -> nil) and allocates an ephemeral port.
        model.settings.controllerPortText = ""
        model.settings.applyPorts()

        await waitUntil(model.core) { _ in process.startCalls.count == 3 }
        #expect(preferences[.controllerPort] == 0)
        #expect(process.startCalls[2].ports.mixed == 7899)
        #expect(process.startCalls[2].ports.controller > 0)
        #expect(process.startCalls[2].ports.controller != 7899)
    }

    @Test func restartCoreReloadsCore() async {
        let process = MockCoreProcess()
        let model = AppModel(services: .mock(coreProcess: process))

        await model.reloadCore()
        #expect(process.startCalls.count == 1)

        model.settings.restartCore()

        await waitUntil(model.core) { state in
            if case .running = state {
                return process.startCalls.count == 2
            }
            return false
        }

        #expect(process.startCalls.count == 2)
    }

    @Test func missingActiveSubscriptionTextFailsExplicitlyAndStopsRunningCore() async throws {
        let subA = Subscription(id: "sub-a", name: "Tokyo", url: try #require(URL(string: "https://example.com/a")))
        let subB = Subscription(id: "sub-b", name: "Broken", url: try #require(URL(string: "https://example.com/b")))
        let yamlA = Data("rules:\n  - MATCH,DIRECT\n".utf8)
        let store = MockSubscriptionStore(
            subscriptions: [subA, subB],
            texts: ["sub-a": yamlA]
        )
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "sub-a"])
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                subscriptionStore: store,
                coreProcess: process
            ))

        await model.reloadCore()
        #expect(process.startCalls.count == 1)
        guard case .running = model.core.state else {
            Issue.record("Expected running state before switching to broken profile")
            return
        }

        model.subscriptions.load()
        model.subscriptions.selectActive(id: "sub-b")

        await waitUntil(model.core) { state in
            if case .failed(.profileReadFailed) = state { return true }
            return false
        }

        #expect(process.stopCount == 1)
        #expect(model.core.client == nil)
        #expect(
            model.core.state
                == .failed(
                    .profileReadFailed(.unreadable(path: "profiles/sub-b/subscription.yaml", problem: "missing"))))
    }

    @Test func loadSubscriptionsFailureFailsExplicitlyAndStopsRunningCore() async {
        let store = MockSubscriptionStore()
        let preferences = MockPreferencesStore()
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                subscriptionStore: store,
                coreProcess: process
            ))

        await model.reloadCore()
        guard case .running = model.core.state else {
            Issue.record("Expected running standby state")
            return
        }

        let corruptError = ProfileStoreError.corrupt(path: "subscriptions.json", problem: "corrupted")
        store.error = corruptError
        preferences[.activeSubscriptionID] = "sub-a"

        await model.reloadCore()

        #expect(process.stopCount == 1)
        #expect(model.core.client == nil)
        #expect(model.core.state == .failed(.profileReadFailed(corruptError)))
    }

    @Test func outOfRangeSavedPortsReportInvalidPort() async {
        let preferences = MockPreferencesStore(values: [
            "mixedPort": 70000,
            "controllerPort": 9090,
        ])
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process
            ))

        await model.reloadCore()

        #expect(process.startCalls.isEmpty)
        #expect(model.core.state == .failed(.invalidPort(0, use: .mixed)))

        preferences[.mixedPort] = 7890
        preferences[.controllerPort] = 70000
        await model.reloadCore()

        #expect(process.startCalls.isEmpty)
        #expect(model.core.state == .failed(.invalidPort(0, use: .controller)))
    }

    @Test func stopCancelsCoreAndResetsStateToStopped() async {
        let process = MockCoreProcess()
        let model = AppModel(services: .mock(coreProcess: process))

        await model.reloadCore()
        guard case .running = model.core.state else {
            Issue.record("Expected running state")
            return
        }

        await model.stop()

        #expect(model.core.state == .stopped)
        #expect(model.core.client == nil)
        #expect(process.stopCount == 1)

        // Late callbacks after stop() must not restart the core during termination.
        model.scheduleCoreReload()
        await Task.yield()
        #expect(model.core.state == .stopped)
        #expect(process.startCalls.count == 1)
    }

    @Test func openLogsFolderForwardsToServiceCallback() {
        var openCount = 0
        let model = AppModel(services: .mock(openLogsFolder: { openCount += 1 }))

        model.settings.openLogsFolder()

        #expect(openCount == 1)
    }

    @Test func subscriptionsPageReadsTheInjectedStoreOnlyWhenShown() throws {
        let subscription = Subscription(id: "a", name: "Tokyo", url: try #require(URL(string: "https://example.com/a")))
        let model = AppModel(services: .mock(subscriptionStore: MockSubscriptionStore(subscriptions: [subscription])))

        #expect(model.subscriptions.state == .idle)
        model.subscriptions.load()

        #expect(model.subscriptions.state == .loaded([subscription]))
    }

    @Test func subscriptionsPageUsesInjectedUpdaterAndPreferences() async throws {
        let preferences = MockPreferencesStore()
        let updater = MockSubscriptionUpdater()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                subscriptionStore: MockSubscriptionStore(),
                subscriptionUpdater: updater
            ))
        model.subscriptions.load()

        let error = await model.subscriptions.add(urlString: "https://example.com/sub", name: "Tokyo")

        #expect(error == nil)
        #expect(updater.calls.count == 1)
        #expect(!model.subscriptions.activeSubscriptionID.isEmpty)
        #expect(preferences[.activeSubscriptionID] == model.subscriptions.activeSubscriptionID)
    }

    @Test func reloadCoreUsesSavedOutboundModePreference() async {
        let preferences = MockPreferencesStore(values: ["outboundMode": "global"])
        let process = MockCoreProcess()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process
            ))

        #expect(model.menuBar.outboundMode == .global)

        await model.reloadCore()

        #expect(process.startCalls.count == 1)
        #expect(process.startCalls[0].configuration.contains("mode: global"))
        guard case .running(let info) = model.core.state else {
            Issue.record("Expected running state, got \(model.core.state)")
            return
        }
        #expect(info.mode == .global)
        #expect(model.menuBar.outboundMode == .global)
    }

    @Test func selectingOutboundModePatchesCoreAndPersistsAcrossReload() async throws {
        let preferences = MockPreferencesStore()
        let client = MockMihomoClient()
        let process = MockCoreProcess(defaultClient: client)
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process
            ))

        await model.reloadCore()
        #expect(model.menuBar.outboundMode == .rule)

        model.menuBar.selectMode(.direct)
        await waitUntil(model.core) { state in
            if case .running(let info) = state {
                return info.mode == .direct
            }
            return false
        }

        #expect(client.setModeCalls == ["direct"])
        #expect(preferences[.outboundMode] == "direct")
        #expect(model.menuBar.outboundMode == .direct)

        // Subsequent reloadCore launches with the persisted mode.
        process.startHandler = { _, ports in
            .success(
                MockMihomoClient(
                    configs: CoreConfigs(
                        mixedPort: Int(ports.mixed),
                        mode: "direct",
                        logLevel: "warning",
                        allowLan: false,
                        bindAddress: "127.0.0.1",
                        tun: .init(enable: false)
                    )))
        }
        await model.reloadCore()
        #expect(process.startCalls.count == 2)
        #expect(process.startCalls[1].configuration.contains("mode: direct"))
        guard case .running(let reloaded) = model.core.state else {
            Issue.record("Expected running state after reload, got \(model.core.state)")
            return
        }
        #expect(reloaded.mode == .direct)
        #expect(model.menuBar.outboundMode == .direct)
    }

    @Test func failedModeSwitchKeepsUISynchronizedWithCoreState() async {
        let preferences = MockPreferencesStore()
        let client = MockMihomoClient(
            setModeHandler: { _ in .failure(.rejected(status: 500, message: "controller error")) }
        )
        let process = MockCoreProcess(defaultClient: client)
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process
            ))

        await model.reloadCore()
        #expect(model.menuBar.outboundMode == .rule)

        await model.setOutboundMode(.global)

        #expect(client.setModeCalls == ["global"])
        #expect(preferences[.outboundMode] == "rule")
        #expect(model.menuBar.outboundMode == .rule)
        guard case .running(let info) = model.core.state else {
            Issue.record("Expected running state, got \(model.core.state)")
            return
        }
        #expect(info.mode == .rule)
    }

    @Test func rapidMenuBarSelectModeSerializesAndPersistsLatestMode() async {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<Void, MihomoError>, Never>?>(initialState: nil)
        let entered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let callIndex = OSAllocatedUnfairLock(initialState: 0)
        let preferences = MockPreferencesStore()
        let client = MockMihomoClient(
            setModeHandler: { _ in
                let index = callIndex.withLock { count -> Int in
                    count += 1
                    return count
                }
                if index == 1 {
                    return await withCheckedContinuation { continuation in
                        gate.withLock { $0 = continuation }
                        entered.withLock { $0.take() }?.resume()
                    }
                }
                return .success(())
            }
        )
        let process = MockCoreProcess(defaultClient: client)
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process
            ))

        await model.reloadCore()
        model.menuBar.selectMode(.global)
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                entered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }

        model.menuBar.selectMode(.direct)
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(client.setModeCalls == ["global"])

        gate.withLock { $0.take() }?.resume(returning: .success(()))

        await waitUntil(model.core) { state in
            if case .running(let info) = state {
                return info.mode == .direct
            }
            return false
        }
        while model.menuBar.pendingOutboundMode != nil {
            await Task.yield()
        }

        #expect(client.setModeCalls == ["global", "direct"])
        #expect(client.configsResult.mode == "direct")
        #expect(preferences[.outboundMode] == "direct")
        #expect(model.menuBar.outboundMode == .direct)
    }

    @Test func supersededLandedModeStaysPersistedWhenNewerModeFails() async {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<Void, MihomoError>, Never>?>(initialState: nil)
        let entered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let callIndex = OSAllocatedUnfairLock(initialState: 0)
        let preferences = MockPreferencesStore()
        let client = MockMihomoClient(
            setModeHandler: { _ in
                let index = callIndex.withLock { count -> Int in
                    count += 1
                    return count
                }
                if index == 1 {
                    return await withCheckedContinuation { continuation in
                        gate.withLock { $0 = continuation }
                        entered.withLock { $0.take() }?.resume()
                    }
                }
                return .failure(.rejected(status: 500, message: "controller error"))
            }
        )
        let process = MockCoreProcess(defaultClient: client)
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                coreProcess: process
            ))

        await model.reloadCore()
        model.menuBar.selectMode(.global)
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                entered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }

        model.menuBar.selectMode(.direct)
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(client.setModeCalls == ["global"])

        gate.withLock { $0.take() }?.resume(returning: .success(()))

        while model.menuBar.pendingOutboundMode != nil {
            await Task.yield()
        }

        #expect(client.setModeCalls == ["global", "direct"])
        #expect(client.configsResult.mode == "global")
        #expect(preferences[.outboundMode] == "global")
        #expect(model.menuBar.outboundMode == .global)
        guard case .running(let info) = model.core.state else {
            Issue.record("Expected running state, got \(model.core.state)")
            return
        }
        #expect(info.mode == .global)
    }

    @Test func coreSessionAttachesOnRunningRefreshesOnPanelOpenAndDetachesOnStop() async throws {
        let snapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Proxy", all: ["Proxy", "DIRECT"], fixed: nil),
            "Proxy": ProxyNode(
                name: "Proxy", type: "Selector", history: [], now: "HK-01", all: ["HK-01", "DIRECT"], fixed: nil),
            "HK-01": ProxyNode(
                name: "HK-01", type: "Shadowsocks", history: [DelayPoint(time: "t1", delay: 42)], now: nil, all: nil,
                fixed: nil, udp: true),
            "DIRECT": ProxyNode(
                name: "DIRECT", type: "Direct", history: [], now: nil, all: nil, fixed: nil, udp: true),
        ])
        let client = MockMihomoClient(proxies: snapshot)
        let process = MockCoreProcess(defaultClient: client)
        let model = AppModel(services: .mock(coreProcess: process))

        #expect(!model.session.isAttached)
        #expect(model.menuBar.proxyGroups.isEmpty)

        await model.reloadCore()
        #expect(model.session.isAttached)
        while model.session.proxies == nil {
            await Task.yield()
        }
        #expect(model.menuBar.proxyGroups.map(\.name) == ["Proxy"])
        let initialCalls = client.proxiesCallCount
        #expect(initialCalls >= 1)

        // Switching outbound mode keeps the same CoreSession attached instead of detaching.
        await model.setOutboundMode(.direct)
        #expect(model.session.isAttached)
        #expect(model.session.proxies == snapshot)

        // Opening the panel refreshes proxies when running.
        model.menuBar.panelDidOpen()
        while client.proxiesCallCount == initialCalls {
            await Task.yield()
        }
        #expect(client.proxiesCallCount == initialCalls + 1)

        // Stopping detaches CoreSession and clears live proxies.
        await model.stop()
        #expect(!model.session.isAttached)
        #expect(model.session.proxies == nil)
        #expect(model.menuBar.proxyGroups.isEmpty)
    }

    @Test func startLoadsSubscriptionsIntoMenuBarWithoutOpeningMainWindow() async throws {
        let sub = Subscription(id: "sub-a", name: "Tokyo", url: try #require(URL(string: "https://example.com/a")))
        let yaml = Data("rules:\n  - MATCH,DIRECT\n".utf8)
        let store = MockSubscriptionStore(subscriptions: [sub], texts: ["sub-a": yaml])
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "sub-a"])
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                subscriptionStore: store
            )
        )

        #expect(model.menuBar.subscriptions.isEmpty)
        model.start()

        #expect(model.menuBar.subscriptions == [sub])
        #expect(model.menuBar.activeSubscriptionID == "sub-a")

        await waitUntil(model.core) { state in
            if case .running = state { return true }
            return false
        }
    }

    @Test func menuBarSubscriptionActionsDriveSubscriptionsModelAndReloadCore() async throws {
        let subA = Subscription(id: "sub-a", name: "Tokyo", url: try #require(URL(string: "https://example.com/a")))
        let subB = Subscription(id: "sub-b", name: "Singapore", url: try #require(URL(string: "https://example.com/b")))
        let yamlA = Data("proxies:\n  - name: TokyoNode\n    type: direct\nrules:\n  - MATCH,DIRECT\n".utf8)
        let yamlB = Data("proxies:\n  - name: SingaporeNode\n    type: direct\nrules:\n  - MATCH,DIRECT\n".utf8)
        let store = MockSubscriptionStore(subscriptions: [subA, subB], texts: ["sub-a": yamlA, "sub-b": yamlB])
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "sub-a"])
        let process = MockCoreProcess()
        let updatedDate = Date(timeIntervalSince1970: 1_850_000_000)
        let updater = MockSubscriptionUpdater { sub in
            var next = sub
            next.lastUpdated = updatedDate
            next.lastFailure = nil
            next.consecutiveFailures = 0
            return .success(next)
        }
        final class ClipboardBox {
            var text: String? = "https://imported.example.com/sub"
        }
        let clipboard = ClipboardBox()

        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                subscriptionStore: store,
                subscriptionUpdater: updater,
                coreProcess: process
            ),
            clipboardText: { clipboard.text }
        )

        model.start()
        await waitUntil(model.core) { state in
            if case .running(let info) = state {
                return info.profile == .subscription(id: "sub-a", name: "Tokyo")
            }
            return false
        }
        #expect(process.startCalls.count == 1)

        // 1. Selecting a subscription in MenuBarModel switches SubscriptionsModel & reloads core.
        model.menuBar.selectSubscription("sub-b")
        #expect(model.subscriptions.activeSubscriptionID == "sub-b")
        await waitUntil(model.core) { state in
            if case .running(let info) = state {
                return info.profile == .subscription(id: "sub-b", name: "Singapore")
            }
            return false
        }
        #expect(process.startCalls.count == 2)
        #expect(process.startCalls[1].configuration.contains("SingaporeNode"))

        // 2. Updating active subscription via MenuBarModel updates store & reloads core.
        model.menuBar.updateSubscription("sub-b")
        while model.menuBar.updatingSubscriptionIDs.contains("sub-b") {
            await Task.yield()
        }
        #expect(store.subscriptions.first(where: { $0.id == "sub-b" })?.lastUpdated == updatedDate)
        await waitUntil(model.core) { _ in process.startCalls.count == 3 }

        // 3. Updating all via MenuBarModel updates all subscriptions.
        model.menuBar.updateAllSubscriptions()
        while model.menuBar.isUpdatingAllSubscriptions {
            await Task.yield()
        }
        #expect(store.subscriptions.allSatisfy { $0.lastUpdated == updatedDate })
        await waitUntil(model.core) { _ in process.startCalls.count == 4 }

        // 4. Importing from clipboard via MenuBarModel adds through SubscriptionsModel.
        model.menuBar.importSubscriptionFromClipboard()
        while model.menuBar.isImportingFromClipboard {
            await Task.yield()
        }
        #expect(model.menuBar.clipboardImportError == nil)
        #expect(model.menuBar.subscriptions.count == 3)
        #expect(model.subscriptions.state == SubscriptionsModel.State.loaded(store.subscriptions))
        #expect(store.subscriptions.last?.name == "imported.example.com")

        // 5. Invalid clipboard URL surfaces error from SubscriptionsModel without mutating store.
        clipboard.text = "http://not-https.example.com/sub"
        model.menuBar.importSubscriptionFromClipboard()
        while model.menuBar.isImportingFromClipboard {
            await Task.yield()
        }
        #expect(model.menuBar.clipboardImportError != nil)
        #expect(store.subscriptions.count == 3)
    }

    @Test func panelOpenCloseControlsHeroStreamDemandsAndFeedsTrafficLedger() async throws {
        let streams = MockMihomoStreams()
        let client = StreamingMockClient(streams: streams)
        let process = MockCoreProcess(startHandler: { _, _ in .success(client) })
        let ledgerStore = MockTrafficLedgerStore()
        let fixedDate = Date(timeIntervalSinceReferenceDate: 750_000_000)
        let day = LocalDay(date: fixedDate, calendar: .current)
        ledgerStore.ledgers[day] = DailyTrafficLedger(
            day: day,
            hourly: [9: TrafficBytes(upload: 1_000, download: 4_000)],
            byExit: ["HK-01": TrafficBytes(upload: 1_000, download: 4_000)]
        )

        var events = streams.lifecycleEvents.makeAsyncIterator()
        let model = AppModel(
            services: .mock(
                platform: .mock(now: { fixedDate }),
                coreProcess: process,
                trafficLedgerStore: ledgerStore
            )
        )

        model.start()
        // Wait until core is running; AppModel holds ledger demands so Today's traffic records
        // continuously even while the menu bar panel stays closed.
        await waitUntil(model.core) { state in
            if case .running = state { return true }
            return false
        }
        #expect(model.trafficLedger.today.total == TrafficBytes(upload: 1_000, download: 4_000))
        let ledgerDemandsActive = await waitCondition {
            model.session.activeDemands == Set<CoreSession.StreamDemand>([.traffic, .connections])
        }
        #expect(ledgerDemandsActive)
        let opened1 = try #require(await events.next())
        let opened2 = try #require(await events.next())
        #expect(opened1 == .openedTraffic || opened2 == .openedTraffic)
        #expect(streams.activeTrafficCount == 1)
        #expect(streams.activeConnectionsCount == 1)

        // Traffic & connections arriving while the panel is CLOSED still record into today's ledger.
        streams.sendTraffic(TrafficSample(up: 0, down: 0, upTotal: 100, downTotal: 200))
        streams.sendTraffic(TrafficSample(up: 50, down: 300, upTotal: 150, downTotal: 500))
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 200,
                uploadTotal: 100,
                memory: 1_024,
                connections: [makeConnection(id: "c1", chains: ["HK-01"], upload: 100, download: 200)]
            ))
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 500,
                uploadTotal: 150,
                memory: 1_024,
                connections: [makeConnection(id: "c1", chains: ["HK-01"], upload: 150, download: 500)]
            ))

        let recordedClosedTotal = await waitCondition {
            model.trafficLedger.today.total == TrafficBytes(upload: 1_050, download: 4_300)
                && model.trafficLedger.today.byExit["HK-01"] == TrafficBytes(upload: 1_050, download: 4_300)
        }
        #expect(recordedClosedTotal)

        // Opening and closing the panel adds/removes "menuBar.hero" without opening duplicate streams.
        model.menuBar.panelDidOpen()
        #expect(streams.trafficOpenCount == 1)
        #expect(streams.connectionsOpenCount == 1)
        model.menuBar.panelDidClose()
        #expect(model.session.activeDemands == Set<CoreSession.StreamDemand>([.traffic, .connections]))
        #expect(streams.activeTrafficCount == 1)
        #expect(streams.activeConnectionsCount == 1)

        // Core restart resets session baseline without losing today's accumulated total.
        await model.reloadCore()
        let reopened = await waitCondition {
            streams.trafficOpenCount == 2 && streams.connectionsOpenCount == 2
                && streams.activeTrafficCount == 1 && streams.activeConnectionsCount == 1
        }
        #expect(reopened)
        streams.sendTraffic(TrafficSample(up: 0, down: 0, upTotal: 500_000, downTotal: 900_000))
        streams.sendTraffic(TrafficSample(up: 10, down: 20, upTotal: 500_010, downTotal: 900_020))
        let recordedAfterReload = await waitCondition {
            model.trafficLedger.today.total == TrafficBytes(upload: 1_060, download: 4_320)
        }
        #expect(recordedAfterReload)

        // Stop releases all demands, closes streams, and flushes persisted ledger.
        await model.stop()
        #expect(model.session.activeDemands.isEmpty)
        let streamsClosed = await waitCondition {
            streams.activeTrafficCount == 0 && streams.activeConnectionsCount == 0
        }
        #expect(streamsClosed)
        #expect(ledgerStore.saveCallCount >= 1)
    }

    @Test func menuBarWiresBottomMenuAndCoreMaintenanceServices() async throws {
        let preferences = MockPreferencesStore(values: ["mixedPort": 7895])
        let updater = MockUpdaterService(canCheckForUpdates: true, availableUpdateVersion: "2.1.0")
        let sub = Subscription(id: "sub-fake", name: "FakeIP", url: try #require(URL(string: "https://example.com/a")))
        let yaml = Data("dns:\n  enable: true\n  enhanced-mode: fake-ip\nrules:\n  - MATCH,DIRECT\n".utf8)
        let store = MockSubscriptionStore(subscriptions: [sub], texts: ["sub-fake": yaml])
        preferences[.activeSubscriptionID] = "sub-fake"
        let client = MockMihomoClient(
            configs: CoreConfigs(
                mixedPort: 7895,
                mode: "rule",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            )
        )
        let process = MockCoreProcess(defaultClient: client)
        let geoDate = Date(timeIntervalSince1970: 1_799_990_000)
        var copied: [String] = []
        var openedLogs = 0

        let model = AppModel(
            services: .mock(
                platform: .mock(updater: updater, preferences: preferences),
                subscriptionStore: store,
                coreProcess: process,
                openLogsFolder: { openedLogs += 1 },
                geoUpdatedAt: { geoDate },
                copyToPasteboard: { copied.append($0) }
            )
        )

        #expect(model.menuBar.availableUpdateVersion == "2.1.0")
        #expect(model.menuBar.canCheckForUpdates)
        model.menuBar.requestCheckForUpdates()
        #expect(updater.checkCount == 1)

        await model.reloadCore()
        #expect(model.menuBar.usesFakeIP)
        #expect(model.menuBar.activeMixedPort == 7895)

        model.menuBar.copyTerminalProxyCommand()
        #expect(copied == [TerminalProxyCommand.command(mixedPort: 7895)])

        model.menuBar.requestOpenLogsFolder()
        #expect(openedLogs == 1)

        model.menuBar.requestRestartCore()
        await waitUntil(model.core) { _ in process.startCalls.count == 2 }
        #expect(process.startCalls.count == 2)
    }

    @Test func settingsGeoUpdatePropagatesThroughAppModelAndSharesTimestampWithMenuBar() async {
        let initialGeoDate = Date(timeIntervalSince1970: 1_799_900_000)
        let firstNow = Date(timeIntervalSince1970: 1_800_000_000)
        let currentNow = OSAllocatedUnfairLock(initialState: firstNow)
        let client = MockMihomoClient()
        let process = MockCoreProcess(defaultClient: client)
        let model = AppModel(
            services: .mock(
                platform: .mock(now: { currentNow.withLock { $0 } }),
                coreProcess: process,
                geoUpdatedAt: { initialGeoDate }
            )
        )

        #expect(model.settings.geoUpdatedAt == initialGeoDate)

        // Core stopped: settings manual update is ignored.
        model.settings.updateGeoData()
        await Task.yield()
        #expect(client.updateGeoDataCallCount == 0)

        await model.reloadCore()
        #expect(model.settings.coreState == model.core.state)

        // Failure from MihomoClient propagates as localized error and keeps initial timestamp.
        client.updateGeoDataHandler = { .failure(.timedOut) }
        model.settings.updateGeoData()
        let failedSettled = await waitCondition {
            !model.settings.isUpdatingGeo && model.settings.geoUpdateError != nil
        }
        #expect(failedSettled)
        #expect(client.updateGeoDataCallCount == 1)
        #expect(model.settings.geoUpdateError != nil)
        #expect(model.settings.geoUpdatedAt == initialGeoDate)

        // Success from Settings clears error, updates timestamp, and shares it with MenuBar.
        client.updateGeoDataHandler = { .success(()) }
        model.settings.updateGeoData()
        let succeededSettled = await waitCondition {
            !model.settings.isUpdatingGeo && model.settings.geoUpdatedAt == firstNow
        }
        #expect(succeededSettled)
        #expect(client.updateGeoDataCallCount == 2)
        #expect(model.settings.geoUpdateError == nil)

        model.menuBar.panelDidOpen()
        model.menuBar.openFlyout(.core, anchorOffset: 240)
        #expect(model.menuBar.geoUpdatedAt == firstNow)

        // Updating GEO from MenuBar propagates back to Settings.
        let laterNow = Date(timeIntervalSince1970: 1_800_001_000)
        currentNow.withLock { $0 = laterNow }
        model.menuBar.updateGeoData()
        let menuBarUpdated = await waitCondition {
            model.menuBar.geoUpdateStatus == .idle && model.settings.geoUpdatedAt == laterNow
        }
        #expect(menuBarUpdated)
        #expect(client.updateGeoDataCallCount == 3)
        #expect(model.menuBar.geoUpdatedAt == laterNow)
        #expect(model.settings.geoUpdatedAt == laterNow)
    }

    @Test func concurrentGeoUpdatesAcrossSettingsAndMenuBarCoalesceAndCancelOnStop() async {
        let initialGeoDate = Date(timeIntervalSince1970: 1_799_900_000)
        let firstNow = Date(timeIntervalSince1970: 1_800_000_000)
        let client = MockMihomoClient()
        let process = MockCoreProcess(defaultClient: client)
        let model = AppModel(
            services: .mock(
                platform: .mock(now: { firstNow }),
                coreProcess: process,
                geoUpdatedAt: { initialGeoDate }
            )
        )

        await model.reloadCore()
        model.menuBar.panelDidOpen()
        model.menuBar.openFlyout(.core, anchorOffset: 240)

        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<Void, MihomoError>, Never>?>(initialState: nil)
        client.updateGeoDataHandler = {
            await withCheckedContinuation { continuation in
                gate.withLock { $0 = continuation }
            }
        }

        // Trigger both Settings and MenuBar simultaneously -> must coalesce to ONE client call.
        model.settings.updateGeoData()
        model.menuBar.updateGeoData()
        let entered = await waitCondition { gate.withLock { $0 != nil } }
        #expect(entered)
        #expect(client.updateGeoDataCallCount == 1)

        let resumeFirst = gate.withLock { current -> CheckedContinuation<Result<Void, MihomoError>, Never>? in
            let next = current
            current = nil
            return next
        }
        resumeFirst?.resume(returning: .success(()))

        let bothDone = await waitCondition {
            !model.settings.isUpdatingGeo && model.menuBar.geoUpdateStatus == .idle
        }
        #expect(bothDone)
        #expect(client.updateGeoDataCallCount == 1)
        #expect(model.settings.geoUpdatedAt == firstNow)
        #expect(model.menuBar.geoUpdatedAt == firstNow)

        // Start another update and call stop() mid-flight -> cancels cleanly without updating timestamp.
        let stopGate = OSAllocatedUnfairLock<CheckedContinuation<Result<Void, MihomoError>, Never>?>(initialState: nil)
        client.updateGeoDataHandler = {
            await withCheckedContinuation { continuation in
                stopGate.withLock { $0 = continuation }
            }
        }
        model.settings.updateGeoData()
        let secondEntered = await waitCondition { stopGate.withLock { $0 != nil } }
        #expect(secondEntered)

        let stopTask = Task { await model.stop() }
        await Task.yield()
        let resumeStop = stopGate.withLock { current -> CheckedContinuation<Result<Void, MihomoError>, Never>? in
            let next = current
            current = nil
            return next
        }
        resumeStop?.resume(returning: .failure(.cancelled))
        await stopTask.value

        #expect(!model.settings.isUpdatingGeo)
        #expect(model.menuBar.geoUpdateStatus == .idle)
    }

    @Test func unreachableStreamsAndControllerDetachSessionAndRestoreProxy() async throws {
        let streams = MockMihomoStreams()
        let client = StreamingMockClient(streams: streams)
        let process = MockCoreProcess(startHandler: { _, _ in .success(client) })
        let helper = MockHelperClient(status: .enabled)
        let model = AppModel(services: .mock(coreProcess: process, helperClient: helper))
        model.start()
        try #require(await waitCondition { streams.activeTrafficCount == 1 && streams.activeConnectionsCount == 1 })
        await model.takeover.setSystemProxyEnabled(true)
        try #require(model.takeover.isSystemProxyActive)

        client.base.configsHandler = { .failure(.unreachable("connection refused")) }
        streams.failTraffic(.unreachable("socket closed"))
        streams.failConnections(.unreachable("socket closed"))

        #expect(await waitCondition { model.core.state == .failed(.verificationFailed("connection refused")) })
        #expect(await waitCondition { !model.takeover.isSystemProxyActive && helper.restoreSystemProxyCount == 1 })
        #expect(!model.session.isAttached)
        #expect(model.session.streamHealth == .inactive)
        await model.stop()
    }

    @Test func streamDropWithReachableControllerResumesTraffic() async throws {
        let clock = DebounceTestClock()
        let streams = MockMihomoStreams(clock: clock)
        let client = StreamingMockClient(streams: streams)
        let process = MockCoreProcess(startHandler: { _, _ in .success(client) })
        let model = AppModel(services: .mock(coreProcess: process))
        model.start()
        try #require(await waitCondition { streams.activeTrafficCount == 1 })
        let checks = client.base.configsCallCount
        streams.failTraffic(.unreachable("socket reset"))
        #expect(await waitCondition { client.base.configsCallCount > checks })
        var sleeps = clock.sleeps.makeAsyncIterator()
        let retry = try #require(await sleeps.next())
        retry.end()
        try #require(await waitCondition { streams.activeTrafficCount == 1 })
        streams.sendTraffic(.zero)
        #expect(await waitCondition { model.session.trafficHealth == .live })
        #expect(process.startCalls.count == 1)
        await model.stop()
    }

    @Test func lateStreamHealthCheckCannotStopReplacementCore() async throws {
        let streams = MockMihomoStreams()
        let client = StreamingMockClient(streams: streams)
        let process = MockCoreProcess(startHandler: { _, _ in .success(client) })
        let model = AppModel(services: .mock(coreProcess: process))
        await model.reloadCore()
        try #require(await waitCondition { streams.activeConnectionsCount == 1 })

        let (checks, pending) = AsyncStream.makeStream(of: CheckedContinuation<Void, Never>.self)
        client.base.configsHandler = {
            await withCheckedContinuation { pending.yield($0) }
            return .failure(.unreachable("previous core stopped"))
        }
        streams.failConnections(.unreachable("socket closed"))
        var iterator = checks.makeAsyncIterator()
        let check = try #require(await iterator.next())
        let replacement = MockMihomoStreams()
        process.startHandler = { _, _ in .success(StreamingMockClient(streams: replacement)) }
        await model.reloadCore()
        let running = model.core.state
        check.resume()

        try #require(await waitCondition { replacement.activeTrafficCount == 1 })
        replacement.sendTraffic(.zero)
        #expect(await waitCondition { model.session.trafficHealth == .live })
        #expect(model.core.state == running)
        await model.stop()
    }

    @Test func wakeAndSatisfiedNetworkChangeReconnectStreamsCoalesceBurstsAndInvokeHook() async {
        let clock = DebounceTestClock(recordedDuration: .milliseconds(250))
        var sleeps = clock.sleeps.makeAsyncIterator()
        let lifecycle = MockSystemLifecycleMonitor()
        let streams = MockMihomoStreams()
        let client = StreamingMockClient(streams: streams)
        let process = MockCoreProcess(startHandler: { _, _ in .success(client) })
        var hookEvents: [SystemLifecycleEvent] = []

        let model = AppModel(
            services: .mock(
                platform: .mock(lifecycle: lifecycle, clock: clock),
                coreProcess: process
            )
        )
        model.onLifecycleRefresh = { event in
            hookEvents.append(event)
        }

        model.start()
        #expect(lifecycle.subscriberCount == 1)

        await waitUntil(model.core) { state in
            if case .running = state { return true }
            return false
        }
        let initialStreamsOpened = await waitCondition {
            streams.trafficOpenCount == 1 && streams.connectionsOpenCount == 1
                && streams.activeTrafficCount == 1 && streams.activeConnectionsCount == 1
        }
        #expect(initialStreamsOpened)

        // Establish a TrafficLedger baseline before reconnect; reconnect must NOT reset it.
        streams.sendTraffic(TrafficSample(up: 0, down: 0, upTotal: 1_000, downTotal: 2_000))
        streams.sendTraffic(TrafficSample(up: 100, down: 200, upTotal: 1_100, downTotal: 2_200))
        let recordedBeforeWake = await waitCondition {
            model.trafficLedger.today.total == TrafficBytes(upload: 100, download: 200)
        }
        #expect(recordedBeforeWake)

        // .willSleep and .networkChanged(isSatisfied: false) must not crash or reconnect streams.
        lifecycle.emit(.willSleep)
        lifecycle.emit(.networkChanged(isSatisfied: false))
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(streams.trafficOpenCount == 1)
        #expect(streams.connectionsOpenCount == 1)
        #expect(hookEvents.isEmpty)

        // Rapid burst: .didWake followed by .networkChanged(isSatisfied: true) coalesces into one refresh.
        lifecycle.emit(.didWake)
        let firstDebounce = await sleeps.next()
        #expect(firstDebounce != nil)

        lifecycle.emit(.networkChanged(isSatisfied: true))
        let secondDebounce = await sleeps.next()
        #expect(secondDebounce != nil)
        #expect(streams.trafficOpenCount == 1)
        #expect(hookEvents.isEmpty)

        secondDebounce?.end()
        let coalescedReconnected = await waitCondition {
            streams.trafficOpenCount == 2 && streams.connectionsOpenCount == 2
                && streams.activeTrafficCount == 1 && streams.activeConnectionsCount == 1
                && hookEvents == [.networkChanged(isSatisfied: true)]
        }
        #expect(coalescedReconnected)

        // Standalone .didWake triggers another reconnect and hook invocation.
        lifecycle.emit(.didWake)
        let wakeDebounce = await sleeps.next()
        wakeDebounce?.end()
        let wakeReconnected = await waitCondition {
            streams.trafficOpenCount == 3 && streams.connectionsOpenCount == 3
                && hookEvents == [.networkChanged(isSatisfied: true), .didWake]
        }
        #expect(wakeReconnected)

        // Post-reconnect cumulative totals continue seamlessly from the existing ledger baseline.
        streams.sendTraffic(TrafficSample(up: 50, down: 150, upTotal: 1_150, downTotal: 2_350))
        let recordedAfterWake = await waitCondition {
            model.trafficLedger.today.total == TrafficBytes(upload: 150, download: 350)
        }
        #expect(recordedAfterWake)

        await model.stop()
        #expect(lifecycle.subscriberCount == 0)
    }

    @Test func stopStopsLifecycleObservationAndCancelsPendingDebounce() async {
        let clock = DebounceTestClock(recordedDuration: .milliseconds(250))
        var sleeps = clock.sleeps.makeAsyncIterator()
        let lifecycle = MockSystemLifecycleMonitor()
        let streams = MockMihomoStreams()
        let client = StreamingMockClient(streams: streams)
        let process = MockCoreProcess(startHandler: { _, _ in .success(client) })
        var hookEvents: [SystemLifecycleEvent] = []

        let model = AppModel(
            services: .mock(
                platform: .mock(lifecycle: lifecycle, clock: clock),
                coreProcess: process
            )
        )
        model.onLifecycleRefresh = { event in
            hookEvents.append(event)
        }

        model.start()
        #expect(lifecycle.subscriberCount == 1)

        await waitUntil(model.core) { state in
            if case .running = state { return true }
            return false
        }
        let initialStreamsOpened = await waitCondition {
            streams.trafficOpenCount == 1 && streams.connectionsOpenCount == 1
        }
        #expect(initialStreamsOpened)

        // Schedule a pending debounce, then stop before it fires.
        lifecycle.emit(.didWake)
        let pendingDebounce = await sleeps.next()
        #expect(pendingDebounce != nil)

        await model.stop()
        #expect(lifecycle.subscriberCount == 0)
        #expect(lifecycle.cancellationCount == 1)
        #expect(streams.trafficOpenCount == 1)
        #expect(hookEvents.isEmpty)

        // Events emitted after stop() must be ignored.
        lifecycle.emit(.didWake)
        lifecycle.emit(.networkChanged(isSatisfied: true))
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(streams.trafficOpenCount == 1)
        #expect(hookEvents.isEmpty)
    }

    private func makeConnection(id: String, chains: [String], upload: Int, download: Int) -> Connection {
        Connection(
            id: id,
            upload: upload,
            download: download,
            start: "2026-12-08T00:00:00Z",
            chains: chains,
            rule: "MATCH",
            rulePayload: "",
            metadata: ConnectionMetadata(
                network: "tcp",
                type: "HTTPS",
                sourceIP: "127.0.0.1",
                sourcePort: "1234",
                destinationIP: "1.1.1.1",
                destinationPort: "443",
                host: "example.com",
                process: "",
                processPath: ""
            )
        )
    }

    @Test func losingDNSWithoutANetworkChangeIsDetectedWhileTUNIsActive() async throws {
        let clock = DebounceTestClock(recordedDuration: .seconds(60))
        let verifier = MockTUNVerifier()
        let model = AppModel(services: .mock(platform: .mock(clock: clock, tunVerifier: verifier)))
        await model.reloadCore()
        await model.takeover.setTUNEnabled(true)
        #expect(model.menuBar.isTUNOn)
        verifier.result = .init(interfaceReady: true, routesReady: true, dnsReady: false)
        let timerStarted = await waitCondition { clock.hasRecordedSleep }
        if timerStarted {
            var sleeps = clock.sleeps.makeAsyncIterator()
            let tick = try #require(await sleeps.next())
            tick.end()
        }
        #expect(await waitCondition { !model.menuBar.isTUNOn && model.menuBar.takeoverNotice != nil })
        #expect(try await model.core.client?.configs().tun.enable == false)
        await model.stop()
    }

    private func waitCondition(maxYields: Int = 500, _ predicate: () -> Bool) async -> Bool {
        for _ in 0..<maxYields {
            if predicate() { return true }
            await Task.yield()
        }
        return predicate()
    }

    private func waitUntil(
        _ controller: CoreController,
        matches predicate: (CoreState) -> Bool
    ) async {
        while !predicate(controller.state) {
            await withCheckedContinuation { continuation in
                let resumed = OSAllocatedUnfairLock(initialState: false)
                withObservationTracking {
                    _ = controller.state
                } onChange: {
                    if resumed.withLock({
                        let shouldResume = !$0
                        $0 = true
                        return shouldResume
                    }) {
                        continuation.resume()
                    }
                }
                if predicate(controller.state),
                    resumed.withLock({
                        let shouldResume = !$0
                        $0 = true
                        return shouldResume
                    })
                {
                    continuation.resume()
                }
            }
        }
    }
}

private final class StreamingMockClient: MihomoClient, MihomoStreams, Sendable {
    let base = MockMihomoClient()
    private let mockStreams: MockMihomoStreams

    init(streams: MockMihomoStreams) {
        self.mockStreams = streams
    }

    func version() async throws(MihomoError) -> CoreVersion { try await base.version() }
    func select(_ proxy: String, in group: String) async throws(MihomoError) { try await base.select(proxy, in: group) }
    func unpin(group: String) async throws(MihomoError) { try await base.unpin(group: group) }
    func configs() async throws(MihomoError) -> CoreConfigs { try await base.configs() }
    func setMode(_ mode: String) async throws(MihomoError) { try await base.setMode(mode) }
    func setTUNEnabled(_ enabled: Bool) async throws(MihomoError) { try await base.setTUNEnabled(enabled) }
    func proxies() async throws(MihomoError) -> ProxySnapshot { try await base.proxies() }
    func proxy(named name: String) async throws(MihomoError) -> ProxyNode { try await base.proxy(named: name) }
    func rules() async throws(MihomoError) -> RuleList { try await base.rules() }
    func connections() async throws(MihomoError) -> ConnectionSnapshot { try await base.connections() }
    func proxyProviders() async throws(MihomoError) -> ProxyProviderList { try await base.proxyProviders() }
    func ruleProviders() async throws(MihomoError) -> RuleProviderList { try await base.ruleProviders() }
    func delay(of proxy: String, url: String, timeout: Duration) async throws(MihomoError) -> ProxyDelay {
        try await base.delay(of: proxy, url: url, timeout: timeout)
    }
    func groupDelay(of group: String, url: String, timeout: Duration) async throws(MihomoError) -> GroupDelays {
        try await base.groupDelay(of: group, url: url, timeout: timeout)
    }
    func loadConfiguration(_ yaml: String, timeout: Duration) async throws(MihomoError) {
        try await base.loadConfiguration(yaml, timeout: timeout)
    }
    func closeAllConnections() async throws(MihomoError) { try await base.closeAllConnections() }
    func updateGeoData() async throws(MihomoError) { try await base.updateGeoData() }
    func updateRuleProvider(named name: String) async throws(MihomoError) {
        try await base.updateRuleProvider(named: name)
    }
    func updateProxyProvider(named name: String) async throws(MihomoError) {
        try await base.updateProxyProvider(named: name)
    }
    func flushDNSCache() async throws(MihomoError) { try await base.flushDNSCache() }
    func flushFakeIPCache() async throws(MihomoError) { try await base.flushFakeIPCache() }

    func traffic() -> MihomoStream<TrafficSample> { mockStreams.traffic() }
    func memory() -> MihomoStream<MemorySample> { mockStreams.memory() }
    func connections(interval: Duration) -> MihomoStream<ConnectionSnapshot> {
        mockStreams.connections(interval: interval)
    }
    func logs(level: LogMessage.Level) -> MihomoStream<LogMessage> { mockStreams.logs(level: level) }
}

private final class DebounceTestClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        let offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    final class Sleep: Sendable {
        let duration: Duration
        private let clock: DebounceTestClock
        private let state = OSAllocatedUnfairLock<State>(initialState: .waiting)

        private enum State {
            case waiting
            case suspended(CheckedContinuation<Void, any Error>)
            case cancelled
            case ended
        }

        fileprivate init(duration: Duration, clock: DebounceTestClock) {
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
                    preconditionFailure("DebounceTestClock sleep suspended twice")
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
    private let recordedDuration: Duration?
    private let recorded = OSAllocatedUnfairLock(initialState: false)
    var hasRecordedSleep: Bool { recorded.withLock { $0 } }
    private let elapsed = OSAllocatedUnfairLock(initialState: Duration.zero)

    init(recordedDuration: Duration? = nil) {
        self.recordedDuration = recordedDuration
        (sleeps, started) = AsyncStream.makeStream(of: Sleep.self, bufferingPolicy: .unbounded)
    }

    var now: Instant { Instant(offset: elapsed.withLock { $0 }) }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let duration = now.duration(to: deadline)
        let sleep = Sleep(duration: duration, clock: self)
        if recordedDuration == nil || recordedDuration == duration {
            recorded.withLock { $0 = true }
            started.yield(sleep)
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { sleep.suspend($0) }
        } onCancel: {
            sleep.cancel()
        }
    }
}
