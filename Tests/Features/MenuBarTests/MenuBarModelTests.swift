import CoreFoundation
import Mihomo
import Platform
import Profiles
import Runtime
import Testing
import os

@testable import MenuBarFeature

@MainActor
struct MenuBarModelTests {
    @Test func tracksCoreStateAndOpenCloseCallbacks() {
        final class StateBox {
            var state: CoreState = .stopped
        }
        let stateBox = StateBox()
        var openChanges: [Bool] = []
        var openedMain = 0
        var openedSettings = 0
        var quits = 0

        let model = MenuBarModel(
            coreState: { stateBox.state },
            onOpenMainWindow: { openedMain += 1 },
            onOpenSettings: { openedSettings += 1 },
            onQuit: { quits += 1 },
            onPanelOpenChange: { openChanges.append($0) }
        )

        #expect(!model.isCoreRunning)
        #expect(model.activeProfileSummary == nil)

        stateBox.state = .running(
            CoreRunningInfo(
                profile: .subscription(id: "sub-1", name: "Tokyo"),
                ports: CorePorts(mixed: 7890, controller: 9090),
                mode: .rule,
                overrides: []
            )
        )
        #expect(model.isCoreRunning)
        #expect(model.activeProfileSummary == .subscription(id: "sub-1", name: "Tokyo"))

        model.panelDidOpen()
        #expect(model.isPanelOpen)
        #expect(openChanges == [true])

        model.requestOpenMainWindow()
        #expect(openedMain == 1)
        #expect(!model.isPanelOpen)
        #expect(openChanges == [true, false])

        model.panelDidOpen()
        model.requestOpenSettings()
        #expect(openedSettings == 1)
        #expect(!model.isPanelOpen)

        model.panelDidOpen()
        model.requestQuit()
        #expect(quits == 1)
        #expect(!model.isPanelOpen)
    }

    @Test func flyoutPushPopAndEscapeFlow() {
        let model = MenuBarModel()
        model.panelDidOpen()

        model.toggleFlyout(.groups(selectedGroup: nil), anchorOffset: 100)
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        #expect(model.flyoutAnchorOffset == 100)

        model.pushGroup("Proxy")
        #expect(model.activeFlyout == .groups(selectedGroup: "Proxy"))

        #expect(model.escape())
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        #expect(model.isPanelOpen)

        #expect(model.escape())
        #expect(model.activeFlyout == nil)
        #expect(model.isPanelOpen)

        #expect(!model.escape())
        #expect(!model.isPanelOpen)
    }

    @Test func openFlyoutReassigningSameFlyoutClearsPendingFocusFlag() {
        let model = MenuBarModel()
        model.panelDidOpen()

        model.openFlyout(.subscriptions, anchorOffset: 80, focusFirst: true)
        #expect(model.keyboard.flyoutFocusedRowID == PanelRowID.subscriptionImportClipboard)

        // Reassigning the same flyout must not leave `pendingKeyboardFocusFirst` armed for the next open.
        model.openFlyout(.subscriptions, anchorOffset: 80, focusFirst: true)
        model.closeFlyout()
        model.openFlyout(.groups(selectedGroup: nil), anchorOffset: 100, focusFirst: false)
        #expect(model.keyboard.flyoutFocusedRowID == nil)
    }

    @Test func panelClickBeganPreventsImmediateReopenOfSameFlyoutKind() {
        let model = MenuBarModel()
        model.panelDidOpen()
        model.toggleFlyout(.subscriptions, anchorOffset: 80)
        #expect(model.activeFlyout == .subscriptions)

        model.panelClickBegan()
        #expect(model.activeFlyout == nil)

        model.toggleFlyout(.subscriptions, anchorOffset: 80)
        #expect(model.activeFlyout == nil)

        model.toggleFlyout(.core, anchorOffset: 136)
        #expect(model.activeFlyout == .core)
    }

    @Test func keyboardNavigationOpensPushesAndActivatesRows() async throws {
        var openedSettings = 0
        let snapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Proxy", all: ["Proxy", "Auto", "DIRECT"],
                fixed: nil),
            "Proxy": ProxyNode(
                name: "Proxy", type: "Selector", history: [], now: "HK-01", all: ["DIRECT", "HK-01"], fixed: nil),
            "Auto": ProxyNode(
                name: "Auto", type: "URLTest", history: [], now: "HK-01", all: ["HK-01"], fixed: nil),
            "HK-01": ProxyNode(
                name: "HK-01", type: "Shadowsocks", history: [DelayPoint(time: "t1", delay: 42)], now: nil, all: nil,
                fixed: nil, udp: true),
            "DIRECT": ProxyNode(name: "DIRECT", type: "Direct", history: [], now: nil, all: nil, fixed: nil, udp: true),
        ])
        let client = MockMihomoClient(proxies: snapshot)
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }

        let info = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let model = MenuBarModel(
            session: session,
            coreState: { .running(info) },
            onOpenSettings: { openedSettings += 1 }
        )
        model.panelDidOpen()

        // Navigate down to Proxy Groups (2nd row) and open with →.
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptions)
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.groups)
        #expect(model.openFocusedSubmenu())
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        #expect(model.keyboard.focusedRowID == PanelRowID.group("Proxy"))

        // Push into group with →.
        #expect(model.openFocusedSubmenu())
        #expect(model.activeFlyout == .groups(selectedGroup: "Proxy"))
        #expect(model.keyboard.focusedRowID == PanelRowID.node("DIRECT"))

        // Return selects the focused node through CoreSession.
        #expect(model.activateFocusedRow())
        while client.selectCalls.isEmpty {
            await Task.yield()
        }
        #expect(client.selectCalls == [MockMihomoClient.SelectCall(proxy: "DIRECT", group: "Proxy")])

        // ← steps back to groups, ← again closes flyout back to main panel.
        #expect(model.goBackFromKeyboard())
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        #expect(model.keyboard.focusedRowID == PanelRowID.group("Proxy"))
        #expect(model.goBackFromKeyboard())
        #expect(model.activeFlyout == nil)
        #expect(model.keyboard.focusedRowID == PanelRowID.groups)

        // Navigate to Settings… and press Return.
        _ = model.moveFocusDown()  // core
        _ = model.moveFocusDown()  // settings
        #expect(model.keyboard.focusedRowID == PanelRowID.settings)
        #expect(model.activateFocusedRow())
        #expect(openedSettings == 1)
        #expect(!model.isPanelOpen)
    }

    @Test func outboundModeTracksCoreStateAndFallsBackWhenStopped() {
        final class Box {
            var state: CoreState = .stopped
            var preferredMode: ProxyMode = .global
        }
        let box = Box()
        let model = MenuBarModel(
            coreState: { box.state },
            outboundMode: { box.preferredMode }
        )

        #expect(!model.isCoreRunning)
        #expect(model.outboundMode == .global)

        box.state = .running(
            CoreRunningInfo(
                profile: .standby,
                ports: CorePorts(mixed: 7890, controller: 9090),
                mode: .direct,
                overrides: []
            )
        )
        #expect(model.outboundMode == .direct)
    }

    @Test func selectModeRequiresRunningCoreAndDistinctMode() async {
        final class Box {
            var state: CoreState = .stopped
            var selected: [ProxyMode] = []
        }
        let box = Box()
        let model = MenuBarModel(
            coreState: { box.state },
            onSelectMode: { box.selected.append($0) }
        )

        model.selectMode(.global)
        await Task.yield()
        #expect(box.selected.isEmpty)

        box.state = .running(
            CoreRunningInfo(
                profile: .standby,
                ports: CorePorts(mixed: 7890, controller: 9090),
                mode: .rule,
                overrides: []
            )
        )
        model.selectMode(.rule)
        await Task.yield()
        #expect(box.selected.isEmpty)

        model.selectMode(.global)
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(box.selected == [.global])
    }

    @Test func selectModeShowsOptimisticSelectionAndSnapsBackOnFailure() async {
        final class Box {
            var state = CoreState.running(
                CoreRunningInfo(
                    profile: .standby,
                    ports: CorePorts(mixed: 7890, controller: 9090),
                    mode: .rule,
                    overrides: []
                )
            )
            var continuations: [CheckedContinuation<Void, Never>] = []
            var entered: CheckedContinuation<Void, Never>?
            var shouldCommit = false
        }
        let box = Box()
        let model = MenuBarModel(
            coreState: { box.state },
            onSelectMode: { mode in
                await withCheckedContinuation { continuation in
                    box.continuations.append(continuation)
                    box.entered?.resume()
                    box.entered = nil
                }
                if box.shouldCommit {
                    box.state = .running(
                        CoreRunningInfo(
                            profile: .standby,
                            ports: CorePorts(mixed: 7890, controller: 9090),
                            mode: mode,
                            overrides: []
                        )
                    )
                }
            }
        )

        // 1. Failure leaves core state on .rule and snaps outboundMode back after settling.
        model.selectMode(.global)
        #expect(model.pendingOutboundMode == .global)
        #expect(model.outboundMode == .global)
        if box.continuations.isEmpty {
            await withCheckedContinuation { box.entered = $0 }
        }
        box.continuations.removeFirst().resume()
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(model.outboundMode == .rule)
        #expect(model.keyboard.mainRows == model.currentMainPanelRows())

        // 2. Success keeps outboundMode on .direct once core state updates.
        box.shouldCommit = true
        model.selectMode(.direct)
        #expect(model.pendingOutboundMode == .direct)
        #expect(model.outboundMode == .direct)
        if box.continuations.isEmpty {
            await withCheckedContinuation { box.entered = $0 }
        }
        box.continuations.removeFirst().resume()
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(model.outboundMode == .direct)

        // 3. Rapid superseding click back to live mode stays on the newer selection until latest settles.
        box.shouldCommit = false
        model.selectMode(.global)
        #expect(model.pendingOutboundMode == .global)
        if box.continuations.isEmpty {
            await withCheckedContinuation { box.entered = $0 }
        }
        model.selectMode(.direct)
        #expect(model.pendingOutboundMode == .direct)
        #expect(model.outboundMode == .direct)
        if box.continuations.count < 2 {
            await withCheckedContinuation { box.entered = $0 }
        }

        // Resuming the older .global request must not clear the newer .direct pending mode.
        box.continuations.removeFirst().resume()
        await Task.yield()
        #expect(model.pendingOutboundMode == .direct)

        box.continuations.removeFirst().resume()
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(model.outboundMode == .direct)
    }

    @Test func systemProxyAndTunExposeExplicitUnavailableReasonsBeforeM3() {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let model = MenuBarModel(coreState: { .running(runningInfo) })

        #expect(!model.systemProxyUnavailableReason.isEmpty)
        #expect(!model.tunUnavailableReason.isEmpty)
    }

    @Test func nodeOrderingKeepsPoliciesAndInfoNodesVerbatimAndSortsOnlyBelowHairline() async {
        let snapshot = ProxySnapshot(proxies: [
            "GLOBAL": makeGroup("GLOBAL", type: "Selector", all: ["Proxy", "Auto"], now: "Proxy"),
            "Proxy": makeGroup(
                "Proxy",
                type: "Selector",
                all: [
                    "Node 10",
                    "剩余流量：58.14 GB",
                    "Auto",
                    "Node 2",
                    "DIRECT",
                    "官网：https://example.com",
                    "REJECT",
                    "Untested",
                ],
                now: "Auto"
            ),
            "Auto": makeGroup("Auto", type: "URLTest", all: ["Node 2", "Node 10"], now: "Node 2"),
            "Node 10": makeNode("Node 10", delay: 220),
            "Node 2": makeNode("Node 2", delay: 45),
            "剩余流量：58.14 GB": makeNode("剩余流量：58.14 GB", delay: 0),
            "官网：https://example.com": makeNode("官网：https://example.com", delay: nil),
            "Untested": makeNode("Untested", delay: nil),
            "DIRECT": makeNode("DIRECT", type: "Direct", delay: nil),
            "REJECT": makeNode("REJECT", type: "Reject", delay: nil),
        ])
        let model = await makeRunningMenuBarModel(snapshot: snapshot)

        // Q6=B: Info-looking nodes are NOT filtered out; policies stay first in original group order.
        let subscriptionOrder = model.listedMembers(ofGroup: "Proxy")
        #expect(
            subscriptionOrder == [
                "Auto", "DIRECT", "REJECT",
                "Node 10", "剩余流量：58.14 GB", "Node 2", "官网：https://example.com", "Untested",
            ]
        )
        #expect(model.policyDividerIndex(in: subscriptionOrder) == 3)

        // Q7=A: When a group's current pick is another group, resolve directly to that group & its leaf latency.
        #expect(model.group(named: "Proxy")?.now == "Auto")
        #expect(model.pickPath(of: "Proxy") == ["Auto", "Node 2"])
        #expect(model.latency(of: "Proxy") == .milliseconds(45))

        // Sort by latency: policies stay untouched above hairline; below hairline: ms ascending, timeout (0), untested.
        model.cycleNodeOrder()
        #expect(model.nodeOrder == .latency)
        #expect(
            model.listedMembers(ofGroup: "Proxy") == [
                "Auto", "DIRECT", "REJECT",
                "Node 2", "Node 10", "剩余流量：58.14 GB", "官网：https://example.com", "Untested",
            ]
        )

        // Sort by name: localizedStandardCompare puts "Node 2" before "Node 10" while keeping policies above hairline.
        model.cycleNodeOrder()
        #expect(model.nodeOrder == .name)
        let byName = model.listedMembers(ofGroup: "Proxy")
        #expect(Array(byName.prefix(3)) == ["Auto", "DIRECT", "REJECT"])
        let node2Index = byName.firstIndex(of: "Node 2") ?? Int.max
        let node10Index = byName.firstIndex(of: "Node 10") ?? -1
        #expect(node2Index < node10Index)

        // Preferences persistence: reading back from PreferencesStore matches .name.
        let preferences = MockPreferencesStore()
        let persisted = await makeRunningMenuBarModel(snapshot: snapshot, preferences: preferences)
        persisted.cycleNodeOrder()
        #expect(preferences[.nodeOrder] == .latency)
    }

    @Test func searchThresholdFilteringAndEscapeOrder() async {
        let members = (1...10).map { "Node \($0)" }
        var proxies: [String: ProxyNode] = [
            "GLOBAL": makeGroup("GLOBAL", type: "Selector", all: ["Small", "Large"], now: "Small"),
            "Small": makeGroup("Small", type: "Selector", all: ["Node 1", "DIRECT"], now: "Node 1"),
            "Large": makeGroup("Large", type: "Selector", all: ["DIRECT"] + members, now: "Node 1"),
            "DIRECT": makeNode("DIRECT", type: "Direct", delay: nil),
        ]
        for name in members {
            proxies[name] = makeNode(name, delay: 50)
        }
        let preferences = MockPreferencesStore()
        let model = await makeRunningMenuBarModel(snapshot: ProxySnapshot(proxies: proxies), preferences: preferences)

        #expect(model.nodeSearchThreshold == 10)
        #expect(!model.showsSearch(inGroup: "Small"))
        #expect(model.showsSearch(inGroup: "Large"))

        preferences[.nodeSearchThreshold] = 2
        #expect(model.showsSearch(inGroup: "Small"))

        model.panelDidOpen()
        model.openFlyout(.groups(selectedGroup: "Large"), anchorOffset: 100)
        model.memberQuery = "Node 10"
        #expect(model.listedMembers(ofGroup: "Large") == ["Node 10"])

        // Esc clears non-empty search first without leaving the pushed group.
        #expect(model.escape())
        #expect(model.memberQuery.isEmpty)
        #expect(model.activeFlyout == .groups(selectedGroup: "Large"))

        // Second Esc pops back to groups list; third closes flyout; fourth closes panel.
        #expect(model.escape())
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        #expect(model.escape())
        #expect(model.activeFlyout == nil)
        #expect(!model.escape())
        #expect(!model.isPanelOpen)
    }

    @Test func delayGradingAndSelectAndUnpinActions() async {
        #expect(ProxyLatency.milliseconds(50).grade == .good)
        #expect(ProxyLatency.milliseconds(149).grade == .good)
        #expect(ProxyLatency.milliseconds(150).grade == .fair)
        #expect(ProxyLatency.milliseconds(299).grade == .fair)
        #expect(ProxyLatency.milliseconds(300).grade == .warning)
        #expect(ProxyLatency.milliseconds(599).grade == .warning)
        #expect(ProxyLatency.milliseconds(600).grade == .critical)
        #expect(ProxyLatency.timeout.grade == .critical)

        let snapshot = ProxySnapshot(proxies: [
            "GLOBAL": makeGroup("GLOBAL", type: "Selector", all: ["Auto", "Balance"], now: "Auto"),
            "Auto": makeGroup("Auto", type: "URLTest", all: ["NodeA", "NodeB"], now: "NodeB", fixed: "NodeB"),
            "Balance": makeGroup("Balance", type: "LoadBalance", all: ["NodeA", "NodeB"], now: nil),
            "NodeA": makeNode("NodeA", delay: 30),
            "NodeB": makeNode("NodeB", delay: 80),
        ])
        let client = MockMihomoClient(proxies: snapshot)
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let info = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let model = MenuBarModel(session: session, coreState: { .running(info) })

        // LoadBalance refuses selection.
        model.selectMember("NodeA", inGroup: "Balance")
        await Task.yield()
        #expect(client.selectCalls.isEmpty)

        // Selecting in URLTest calls session.select.
        model.selectMember("NodeA", inGroup: "Auto")
        while client.selectCalls.isEmpty {
            await Task.yield()
        }
        #expect(client.selectCalls == [MockMihomoClient.SelectCall(proxy: "NodeA", group: "Auto")])

        // Unpinning pinned URLTest calls session.unpin.
        model.unpinGroup("Auto")
        while client.unpinCalls.isEmpty {
            await Task.yield()
        }
        #expect(client.unpinCalls == ["Auto"])
    }

    @Test func testAllSkipsBuiltInsAndGroupsBoundsConcurrencyUpdatesProgressivelyAndCancels() async {
        let nodeNames = (1...12).map { "Node-\($0)" }
        var proxies: [String: ProxyNode] = [
            "GLOBAL": makeGroup("GLOBAL", type: "Selector", all: ["Proxy", "SubGroup"], now: "Proxy"),
            "Proxy": makeGroup(
                "Proxy",
                type: "Selector",
                all: ["DIRECT", "REJECT", "SubGroup"] + nodeNames,
                now: "Node-1"
            ),
            "SubGroup": makeGroup("SubGroup", type: "URLTest", all: ["Node-1"], now: "Node-1"),
            "DIRECT": makeNode("DIRECT", type: "Direct", delay: nil),
            "REJECT": makeNode("REJECT", type: "Reject", delay: nil),
        ]
        for name in nodeNames {
            proxies[name] = makeNode(name, delay: nil)
        }

        let tracker = OSAllocatedUnfairLock(initialState: (active: 0, maxSeen: 0, completed: [String]()))
        let gates = OSAllocatedUnfairLock<[String: CheckedContinuation<Result<ProxyDelay, MihomoError>, Never>]>(
            initialState: [:])
        let (enteredStream, enteredContinuation) = AsyncStream.makeStream(of: String.self)

        let client = MockMihomoClient(
            proxies: ProxySnapshot(proxies: proxies),
            delayHandler: { proxy, _, _ in
                tracker.withLock { state in
                    state.active += 1
                    state.maxSeen = max(state.maxSeen, state.active)
                }
                return await withCheckedContinuation { continuation in
                    gates.withLock { $0[proxy] = continuation }
                    enteredContinuation.yield(proxy)
                }
            }
        )
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let info = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let model = MenuBarModel(
            session: session,
            coreState: { .running(info) },
            maxDelayTestConcurrency: 4
        )
        model.panelDidOpen()
        model.openFlyout(.groups(selectedGroup: "Proxy"), anchorOffset: 100)

        model.testAll(inGroup: "Proxy")
        #expect(model.isTestingAll)
        #expect(model.testingNodes == Set(nodeNames))

        // Wait for the initial batch of 4 concurrent tests to enter.
        var enteredIter = enteredStream.makeAsyncIterator()
        var startedBatch: [String] = []
        for _ in 0..<4 {
            if let name = await enteredIter.next() {
                startedBatch.append(name)
            }
        }
        #expect(startedBatch.count == 4)
        #expect(tracker.withLock { $0.maxSeen } == 4)

        // Complete the first node -> progressive update lands immediately before the rest finish!
        let first = startedBatch[0]
        tracker.withLock { $0.active -= 1 }
        gates.withLock { $0.removeValue(forKey: first) }?.resume(returning: .success(ProxyDelay(delay: 77)))
        while model.latency(of: first) == nil {
            await Task.yield()
        }
        #expect(model.latency(of: first) == .milliseconds(77))
        #expect(!model.isTesting(first))
        #expect(model.isTestingAll)

        // Wait for the 5th node to start, then pop back to groups -> cancels remaining tests cleanly!
        _ = await enteredIter.next()
        #expect(tracker.withLock { $0.maxSeen } <= 4)

        model.popGroup()
        #expect(!model.isTestingAll)
        #expect(model.testingNodes.isEmpty)

        // Drain any remaining suspended gates so tasks unwind cleanly.
        let remaining = gates.withLock { dict -> [CheckedContinuation<Result<ProxyDelay, MihomoError>, Never>] in
            let values = Array(dict.values)
            dict.removeAll()
            return values
        }
        for continuation in remaining {
            continuation.resume(returning: .failure(.cancelled))
        }
        #expect(client.delayCalls.allSatisfy { nodeNames.contains($0.proxy) })
    }

    @Test func directModeHidesGroupsRowAndClosesOpenGroupsFlyout() {
        final class Box {
            var state = CoreState.running(
                CoreRunningInfo(
                    profile: .standby,
                    ports: CorePorts(mixed: 7890, controller: 9090),
                    mode: .rule,
                    overrides: []
                )
            )
        }
        let box = Box()
        let model = MenuBarModel(coreState: { box.state })

        #expect(model.currentMainPanelRows().contains { $0.id == PanelRowID.groups })
        model.panelDidOpen()
        model.openFlyout(.groups(selectedGroup: nil), anchorOffset: 100)
        #expect(model.activeFlyout == .groups(selectedGroup: nil))

        model.selectMode(.direct)
        #expect(model.activeFlyout == nil)
        #expect(!model.currentMainPanelRows().contains { $0.id == PanelRowID.groups })
    }

    @Test func testAllCancelsOverlappingSingleNodeTestWithoutDuplicateRequestsOrPrematureClear() async {
        let firstGate = OSAllocatedUnfairLock<CheckedContinuation<Result<ProxyDelay, MihomoError>, Never>?>(
            initialState: nil)
        let secondGate = OSAllocatedUnfairLock<CheckedContinuation<Result<ProxyDelay, MihomoError>, Never>?>(
            initialState: nil)
        let firstEntered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let callCounts = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])

        let client = MockMihomoClient(
            proxies: ProxySnapshot(proxies: [
                "GLOBAL": makeGroup("GLOBAL", type: "Selector", all: ["Proxy"], now: "Proxy"),
                "Proxy": makeGroup("Proxy", type: "Selector", all: ["Node-1", "Node-2"], now: "Node-1"),
                "Node-1": makeNode("Node-1", delay: nil),
                "Node-2": makeNode("Node-2", delay: nil),
            ]),
            delayHandler: { proxy, _, _ in
                let call = callCounts.withLock { counts -> Int in
                    let next = (counts[proxy] ?? 0) + 1
                    counts[proxy] = next
                    return next
                }
                if proxy == "Node-1", call == 1 {
                    return await withCheckedContinuation { continuation in
                        firstGate.withLock { $0 = continuation }
                        firstEntered.withLock { $0.take() }?.resume()
                    }
                }
                if proxy == "Node-1", call == 2 {
                    return await withCheckedContinuation { continuation in
                        secondGate.withLock { $0 = continuation }
                    }
                }
                return .success(ProxyDelay(delay: 50))
            }
        )
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let info = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let model = MenuBarModel(session: session, coreState: { .running(info) })
        model.panelDidOpen()
        model.openFlyout(.groups(selectedGroup: "Proxy"), anchorOffset: 100)

        // Start a single-node test on Node-1 and wait until it is in flight.
        model.testNode("Node-1")
        await withCheckedContinuation { continuation in
            let shouldWait = firstGate.withLock { $0 == nil }
            if shouldWait {
                firstEntered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }
        #expect(model.isTesting("Node-1"))

        // Trigger Test All while single-node test is still in flight: Test All takes ownership.
        model.testAll(inGroup: "Proxy")
        #expect(model.isTestingAll)
        #expect(model.isTesting("Node-1"))

        // Wait until Test All's Node-1 request is suspended, then let the cancelled single test unwind.
        while secondGate.withLock({ $0 == nil }) {
            await Task.yield()
        }
        firstGate.withLock { $0.take() }?.resume(returning: .failure(.cancelled))
        for _ in 0..<5 {
            await Task.yield()
        }

        // Cancelled single test's defer must NOT clear Node-1's spinner owned by Test All.
        #expect(model.isTesting("Node-1"))
        #expect(model.isTestingAll)

        // Complete Test All's Node-1 measurement.
        secondGate.withLock { $0.take() }?.resume(returning: .success(ProxyDelay(delay: 64)))
        while model.isTestingAll {
            await Task.yield()
        }
        #expect(!model.isTesting("Node-1"))
        #expect(model.latency(of: "Node-1") == .milliseconds(64))
        #expect(model.latency(of: "Node-2") == .milliseconds(50))
    }

    @Test func modeSwitchingUpdatesRowsAndClosesIncompatibleFlyouts() async {
        final class Box {
            var state = CoreState.running(
                CoreRunningInfo(
                    profile: .standby,
                    ports: CorePorts(mixed: 7890, controller: 9090),
                    mode: .rule,
                    overrides: []
                )
            )
        }
        let box = Box()
        let model = MenuBarModel(
            coreState: { box.state },
            onSelectMode: { mode in
                box.state = .running(
                    CoreRunningInfo(
                        profile: .standby,
                        ports: CorePorts(mixed: 7890, controller: 9090),
                        mode: mode,
                        overrides: []
                    )
                )
            }
        )

        #expect(model.currentMainPanelRows().contains { $0.id == PanelRowID.groups })
        #expect(!model.currentMainPanelRows().contains { $0.id == PanelRowID.globalNode })

        // Leaving .rule for .global closes .groups and swaps row to .globalNode.
        model.panelDidOpen()
        model.openFlyout(.groups(selectedGroup: nil), anchorOffset: 100)
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        model.selectMode(.global)
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(model.activeFlyout == nil)
        #expect(model.currentMainPanelRows().contains { $0.id == PanelRowID.globalNode })
        #expect(!model.currentMainPanelRows().contains { $0.id == PanelRowID.groups })

        // Leaving .global for .rule or .direct closes .global.
        model.openFlyout(.global, anchorOffset: 100)
        #expect(model.activeFlyout == .global)
        model.selectMode(.rule)
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(model.activeFlyout == nil)

        // Compatible flyouts (.subscriptions, .core) stay open across mode changes.
        model.openFlyout(.subscriptions, anchorOffset: 80)
        model.selectMode(.global)
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(model.activeFlyout == .subscriptions)

        // Leaving .global for .direct closes .global and hides both proxy rows.
        model.openFlyout(.global, anchorOffset: 100)
        model.selectMode(.direct)
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(model.activeFlyout == nil)
        #expect(!model.currentMainPanelRows().contains { $0.id == PanelRowID.groups })
        #expect(!model.currentMainPanelRows().contains { $0.id == PanelRowID.globalNode })
    }

    @Test func globalModeHandlesAbsentEmptyAndNonMeasurableSelections() async {
        // Absent GLOBAL group: no selection, no latency, search hidden.
        let emptyClient = MockMihomoClient(proxies: ProxySnapshot(proxies: [:]))
        let emptySession = CoreSession(clock: MockClock())
        emptySession.attach(client: emptyClient, streams: MockMihomoStreams())
        while emptySession.proxies == nil {
            await Task.yield()
        }
        let emptyModel = MenuBarModel(
            session: emptySession,
            coreState: {
                .running(
                    CoreRunningInfo(
                        profile: .standby,
                        ports: CorePorts(mixed: 7890, controller: 9090),
                        mode: .global,
                        overrides: []
                    )
                )
            }
        )
        emptyModel.panelDidOpen()
        emptyModel.openFlyout(.global, anchorOffset: 100)
        #expect(emptyModel.globalSelection == nil)
        #expect(emptyModel.globalLatency == nil)
        #expect(!emptyModel.showsActiveNodeSearch)

        // GLOBAL pointing to DIRECT yields selection "DIRECT" and nil latency.
        let directSnapshot = ProxySnapshot(proxies: [
            "GLOBAL": makeGroup("GLOBAL", type: "Selector", all: ["DIRECT", "REJECT"], now: "DIRECT"),
            "DIRECT": makeNode("DIRECT", type: "Direct", delay: nil),
            "REJECT": makeNode("REJECT", type: "Reject", delay: nil),
        ])
        let directClient = MockMihomoClient(proxies: directSnapshot)
        let directSession = CoreSession(clock: MockClock())
        directSession.attach(client: directClient, streams: MockMihomoStreams())
        while directSession.proxies == nil {
            await Task.yield()
        }
        let directModel = MenuBarModel(
            session: directSession,
            coreState: {
                .running(
                    CoreRunningInfo(
                        profile: .standby,
                        ports: CorePorts(mixed: 7890, controller: 9090),
                        mode: .global,
                        overrides: []
                    )
                )
            }
        )
        #expect(directModel.globalSelection == "DIRECT")
        #expect(directModel.globalLatency == nil)
    }

    @Test func globalModeSelectionOrderingAndLatencyResolution() async {
        let snapshot = ProxySnapshot(proxies: [
            "GLOBAL": makeGroup(
                "GLOBAL",
                type: "Selector",
                all: [
                    "Node 10",
                    "剩余流量：58.14 GB",
                    "Proxy",
                    "Node 2",
                    "DIRECT",
                    "REJECT",
                    "PASS",
                    "COMPATIBLE",
                    "Untested",
                ],
                now: "Proxy"
            ),
            "Proxy": makeGroup("Proxy", type: "Selector", all: ["Node 2", "Node 10"], now: "Node 2"),
            "Node 10": makeNode("Node 10", delay: 220),
            "Node 2": makeNode("Node 2", delay: 45),
            "剩余流量：58.14 GB": makeNode("剩余流量：58.14 GB", delay: 0),
            "Untested": makeNode("Untested", delay: nil),
            "DIRECT": makeNode("DIRECT", type: "Direct", delay: nil),
            "REJECT": makeNode("REJECT", type: "Reject", delay: nil),
            "PASS": makeNode("PASS", type: "Pass", delay: nil),
            "COMPATIBLE": makeNode("COMPATIBLE", type: "Compatible", delay: nil),
        ])
        let client = MockMihomoClient(proxies: snapshot)
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let info = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .global,
            overrides: []
        )
        let model = MenuBarModel(session: session, coreState: { .running(info) })

        // Global selection resolves through referenced group to its leaf delay.
        #expect(model.globalSelection == "Proxy")
        #expect(model.globalLatency == .milliseconds(45))

        // Subscription order: groups & built-ins above hairline in original order, nodes verbatim below.
        let subscriptionOrder = model.listedMembers(ofGroup: MenuBarModel.globalGroupName)
        #expect(
            subscriptionOrder == [
                "Proxy", "DIRECT", "REJECT", "PASS", "COMPATIBLE",
                "Node 10", "剩余流量：58.14 GB", "Node 2", "Untested",
            ]
        )
        #expect(model.policyDividerIndex(in: subscriptionOrder) == 5)

        // Latency sort applies below hairline only.
        model.cycleNodeOrder()
        #expect(
            model.listedMembers(ofGroup: MenuBarModel.globalGroupName) == [
                "Proxy", "DIRECT", "REJECT", "PASS", "COMPATIBLE",
                "Node 2", "Node 10", "剩余流量：58.14 GB", "Untested",
            ]
        )

        // Name sort puts "Node 2" before "Node 10" while keeping policies first.
        model.cycleNodeOrder()
        let byName = model.listedMembers(ofGroup: MenuBarModel.globalGroupName)
        #expect(Array(byName.prefix(5)) == ["Proxy", "DIRECT", "REJECT", "PASS", "COMPATIBLE"])
        let node2Index = byName.firstIndex(of: "Node 2") ?? Int.max
        let node10Index = byName.firstIndex(of: "Node 10") ?? -1
        #expect(node2Index < node10Index)

        // Selecting a node in Global mode calls session.select(member, in: "GLOBAL").
        model.panelDidOpen()
        model.openFlyout(.global, anchorOffset: 100)
        #expect(model.activateRow(rowID: PanelRowID.node("Node 2")))
        while client.selectCalls.isEmpty {
            await Task.yield()
        }
        #expect(client.selectCalls == [MockMihomoClient.SelectCall(proxy: "Node 2", group: "GLOBAL")])
    }

    @Test func globalModeSearchFocusEscapeAndBoundedTestAll() async {
        let nodeNames = (1...6).map { "Global-\($0)" }
        var proxies: [String: ProxyNode] = [
            "GLOBAL": makeGroup(
                "GLOBAL",
                type: "Selector",
                all: ["Proxy", "DIRECT"] + nodeNames,
                now: "Global-1"
            ),
            "Proxy": makeGroup("Proxy", type: "Selector", all: nodeNames, now: "Global-1"),
            "DIRECT": makeNode("DIRECT", type: "Direct", delay: nil),
        ]
        for name in nodeNames {
            proxies[name] = makeNode(name, delay: nil)
        }

        let tracker = OSAllocatedUnfairLock(initialState: (active: 0, maxSeen: 0))
        let gates = OSAllocatedUnfairLock<[String: CheckedContinuation<Result<ProxyDelay, MihomoError>, Never>]>(
            initialState: [:])
        let (enteredStream, enteredContinuation) = AsyncStream.makeStream(of: String.self)

        let client = MockMihomoClient(
            proxies: ProxySnapshot(proxies: proxies),
            delayHandler: { proxy, _, _ in
                tracker.withLock { state in
                    state.active += 1
                    state.maxSeen = max(state.maxSeen, state.active)
                }
                return await withCheckedContinuation { continuation in
                    gates.withLock { $0[proxy] = continuation }
                    enteredContinuation.yield(proxy)
                }
            }
        )
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let info = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .global,
            overrides: []
        )
        let model = MenuBarModel(
            session: session,
            coreState: { .running(info) },
            maxDelayTestConcurrency: 3
        )
        model.panelDidOpen()

        // Opening .global exposes search even below nodeSearchThreshold.
        model.openFlyout(.global, anchorOffset: 100)
        #expect(model.showsActiveNodeSearch)
        #expect(model.requestSearchFocus())
        #expect(model.searchFocusRequestID == 1)

        // Filtering narrows listedMembers and Esc clears query first before closing flyout.
        model.memberQuery = "Global-6"
        #expect(model.listedMembers(ofGroup: MenuBarModel.globalGroupName) == ["Global-6"])
        #expect(model.escape())
        #expect(model.memberQuery.isEmpty)
        #expect(model.activeFlyout == .global)

        // Bounded-concurrency Test All skips Proxy and DIRECT, tests only nodes, and cancels on close.
        model.testAll(inGroup: MenuBarModel.globalGroupName)
        #expect(model.isTestingAll)
        #expect(model.testingNodes == Set(nodeNames))

        var enteredIter = enteredStream.makeAsyncIterator()
        var startedBatch: [String] = []
        for _ in 0..<3 {
            if let name = await enteredIter.next() {
                startedBatch.append(name)
            }
        }
        #expect(startedBatch.count == 3)
        #expect(tracker.withLock { $0.maxSeen } == 3)

        let first = startedBatch[0]
        tracker.withLock { $0.active -= 1 }
        gates.withLock { $0.removeValue(forKey: first) }?.resume(returning: .success(ProxyDelay(delay: 55)))
        while model.latency(of: first) == nil {
            await Task.yield()
        }
        #expect(model.latency(of: first) == .milliseconds(55))
        #expect(!model.isTesting(first))

        // Closing the .global flyout cancels remaining delay tests cleanly.
        #expect(model.escape())
        #expect(model.activeFlyout == nil)
        #expect(!model.isTestingAll)
        #expect(model.testingNodes.isEmpty)

        let remaining = gates.withLock { dict -> [CheckedContinuation<Result<ProxyDelay, MihomoError>, Never>] in
            let values = Array(dict.values)
            dict.removeAll()
            return values
        }
        for continuation in remaining {
            continuation.resume(returning: .failure(.cancelled))
        }
        #expect(client.delayCalls.allSatisfy { nodeNames.contains($0.proxy) })
    }

    @Test func proxyFlyoutLayoutCalculatesGlobalNodesHeightAndCapsToWholeRows() {
        let small = ProxyFlyoutLayout.globalNodes(count: 4)
        let expectedHead: CGFloat = 8 + 28 + 4 + 1
        #expect(small.head == expectedHead)
        #expect(small.contentTop == 4)
        #expect(small.height(cappedAt: 600) == expectedHead + 4 + 4 * 28 + 8)

        // Capping trims to whole rows within maxHeight.
        let large = ProxyFlyoutLayout.globalNodes(count: 30)
        let maxHeight: CGFloat = 200
        let capped = large.height(cappedAt: maxHeight)
        #expect(capped <= maxHeight)
        let rowsShown = (capped - expectedHead - 4 - 8) / 28
        #expect(rowsShown == rowsShown.rounded(.down))
        #expect(rowsShown >= 1)
        #expect(capped + 28 > maxHeight)
    }

    private func makeRunningMenuBarModel(
        snapshot: ProxySnapshot,
        preferences: MockPreferencesStore? = nil
    ) async -> MenuBarModel {
        let client = MockMihomoClient(proxies: snapshot)
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let info = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        return MenuBarModel(
            session: session,
            preferences: preferences,
            coreState: { .running(info) }
        )
    }

    private func makeGroup(
        _ name: String, type: String, all: [String], now: String?, fixed: String? = nil
    ) -> ProxyNode {
        ProxyNode(name: name, type: type, history: [], now: now, all: all, fixed: fixed)
    }

    private func makeNode(_ name: String, type: String = "Shadowsocks", delay: Int?) -> ProxyNode {
        let history = delay.map { [DelayPoint(time: "2026-12-08T00:00:00Z", delay: $0)] } ?? []
        return ProxyNode(name: name, type: type, history: history, now: nil, all: nil, fixed: nil, udp: true)
    }
}
