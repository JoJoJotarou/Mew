import AppKit
import DesignSystem
import KeyboardShortcuts
import MenuBarFeature
import Mihomo
import Observation
import Platform
import Profiles
import Runtime
import SettingsFeature
import SwiftUI
import Testing
import os

@testable import AppRoot

@MainActor
struct MenuBarControllerTests {
    private let insets = PanelMetrics.shadowInsets
    private static let thirteenInch = NSRect(x: 0, y: 0, width: 1470, height: 830)

    private func makePlacement(on visible: NSRect = thirteenInch, statusItemX: CGFloat = 600) -> PanelPlacement {
        PanelPlacement(
            statusItemFrame: NSRect(x: statusItemX, y: visible.maxY, width: 24, height: 24),
            visibleFrame: visible,
            panelWidth: Metrics.panelWidth,
            shadowInsets: insets
        )
    }

    private func settle(_ windows: NSWindow?...) {
        _ = CFRunLoopRunInMode(.defaultMode, 0, true)
        for window in windows.compactMap({ $0 }) {
            window.contentView?.layoutSubtreeIfNeeded()
            window.updateConstraintsIfNeeded()
            window.layoutIfNeeded()
        }
    }

    private func openController(
        _ model: MenuBarModel,
        takeover: TakeoverCoordinator? = nil,
        visibleFrame: NSRect = thirteenInch,
        statusItemX: CGFloat = 600,
        workspaceCenter: NotificationCenter = NotificationCenter(),
        defaultCenter: NotificationCenter = NotificationCenter()
    ) -> (MenuBarController, PanelPlacement) {
        let controller = MenuBarController(
            model: model,
            takeover: takeover,
            workspaceNotificationCenter: workspaceCenter,
            defaultNotificationCenter: defaultCenter
        )
        controller.showsWindows = false
        controller.flyoutAnimator = { change, settled in
            change()
            settled()
        }
        let placement = makePlacement(on: visibleFrame, statusItemX: statusItemX)
        controller.open(at: placement)
        settle(controller.window)
        return (controller, placement)
    }

    @Test func openAndCloseKeepsWindowSizeFixed() {
        let model = MenuBarModel()
        let (controller, placement) = openController(model)

        #expect(controller.isPanelOpen)
        #expect(model.isPanelOpen)
        #expect(controller.window.frame.width == Metrics.panelWidth + insets.left + insets.right)
        #expect(controller.window.frame.height == placement.maxPanelHeight + insets.top + insets.bottom)
        #expect(controller.window.frame.maxY == placement.windowTopLeft.y)
        #expect(controller.panelFrameInWindow.height > 100)
        #expect(controller.panelFrameInWindow.maxY == controller.window.frame.height - insets.top)

        controller.closePanel()
        #expect(!controller.isPanelOpen)
        #expect(!model.isPanelOpen)
    }

    @Test func togglePanelSwitchesOpenStateAndExposesShortcutName() {
        #expect(KeyboardShortcuts.Name.togglePanel.rawValue == "togglePanel")
        #expect(KeyboardShortcuts.Name.togglePanel.initialShortcut == nil)

        let model = MenuBarModel()
        let controller = MenuBarController(
            model: model,
            workspaceNotificationCenter: NotificationCenter(),
            defaultNotificationCenter: NotificationCenter()
        )
        controller.showsWindows = false

        // Without install() or a placement override, togglePanel() stays closed safely.
        controller.togglePanel()
        #expect(!controller.isPanelOpen)
        #expect(!model.isPanelOpen)

        let placement = makePlacement()
        controller.panelPlacement = { placement }
        controller.togglePanel()
        settle(controller.window)
        #expect(controller.isPanelOpen)
        #expect(model.isPanelOpen)

        controller.togglePanel()
        #expect(!controller.isPanelOpen)
        #expect(!model.isPanelOpen)
    }

    @Test func shortcutListenerReplacesPreviousSubscriptionWithoutDuplicateTogglesAndCancelsOnDeinit() async {
        let (stream1, cont1) = AsyncStream.makeStream(of: Void.self)
        let (stream2, cont2) = AsyncStream.makeStream(of: Void.self)
        let terminated1 = OSAllocatedUnfairLock(initialState: false)
        let terminated2 = OSAllocatedUnfairLock(initialState: false)
        cont1.onTermination = { _ in terminated1.withLock { $0 = true } }
        cont2.onTermination = { _ in terminated2.withLock { $0 = true } }

        let placement = makePlacement()
        let model = MenuBarModel()
        var controller: MenuBarController? = MenuBarController(
            model: model,
            workspaceNotificationCenter: NotificationCenter(),
            defaultNotificationCenter: NotificationCenter()
        )
        controller?.showsWindows = false
        controller?.panelPlacement = { placement }

        // Installing a second listener must cancel the first so an event never double-toggles.
        controller?.installShortcutListener(events: { stream1 })
        controller?.installShortcutListener(events: { stream2 })
        #expect(controller?.hasActiveShortcutListener == true)

        cont2.yield(())
        for _ in 0..<50 where controller?.isPanelOpen == false {
            await Task.yield()
        }
        #expect(controller?.isPanelOpen == true)
        #expect(terminated1.withLock { $0 })

        // Releasing controller cancels the active listener cleanly in deinit.
        controller?.closePanel()
        controller = nil
        for _ in 0..<50 where !terminated2.withLock({ $0 }) {
            await Task.yield()
        }
        #expect(terminated2.withLock { $0 })
    }

    @Test func flyoutOpensSwapsAndPushesSameWindowForGroups() throws {
        let model = MenuBarModel()
        let (controller, _) = openController(model)

        model.toggleFlyout(.subscriptions, anchorOffset: 100)
        let subWindow = try #require(controller.flyoutWindow)
        settle(controller.window, subWindow)
        #expect(subWindow.contentView != nil)
        #expect(controller.flyoutPlacement?.side == .right)

        // Swapping to `.groups` tears down the old flyout window and opens a new one.
        model.panelClickBegan()
        model.toggleFlyout(.groups(selectedGroup: nil), anchorOffset: 128)
        let groupsWindow = try #require(controller.flyoutWindow)
        settle(controller.window, groupsWindow)
        #expect(groupsWindow !== subWindow)
        #expect(subWindow.contentView == nil)
        #expect(groupsWindow.contentView != nil)

        // Pushing into a group keeps the exact same `.groups` window.
        model.pushGroup("Proxy")
        settle(controller.window, groupsWindow)
        #expect(controller.flyoutWindow === groupsWindow)
        #expect(model.activeFlyout == .groups(selectedGroup: "Proxy"))

        // Esc steps back inside the same window, then closes the flyout, then closes the panel.
        controller.escape()
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        #expect(controller.flyoutWindow === groupsWindow)

        controller.escape()
        #expect(model.activeFlyout == nil)
        #expect(controller.flyoutWindow == nil)
        #expect(groupsWindow.contentView == nil)
        #expect(controller.isPanelOpen)

        controller.escape()
        #expect(!controller.isPanelOpen)
    }

    @Test func clicksInTransparentRoomClosePanel() throws {
        let model = MenuBarModel()
        let (controller, _) = openController(model)

        model.toggleFlyout(.groups(selectedGroup: nil), anchorOffset: 120)
        let flyoutWindow = try #require(controller.flyoutWindow)
        settle(controller.window, flyoutWindow)
        let flyoutRect = try #require(controller.flyoutFrameInWindow)

        // Click inside flyout content acts without closing.
        #expect(!controller.handleClick(in: flyoutWindow, at: NSPoint(x: flyoutRect.midX, y: flyoutRect.midY)))
        #expect(controller.isPanelOpen)
        #expect(controller.flyoutWindow === flyoutWindow)

        // Click inside main panel closes flyout first but keeps panel open.
        let panelRect = controller.panelFrameInWindow
        #expect(!controller.handleClick(in: controller.window, at: NSPoint(x: panelRect.midX, y: panelRect.maxY - 20)))
        #expect(controller.isPanelOpen)
        #expect(controller.flyoutWindow == nil)

        // Click in main panel transparent room closes panel and consumes event.
        #expect(controller.handleClick(in: controller.window, at: NSPoint(x: panelRect.midX, y: 2)))
        #expect(!controller.isPanelOpen)

        // Reopen with flyout and click in flyout transparent room -> closes both and consumes event.
        controller.open(at: makePlacement())
        settle(controller.window)
        model.toggleFlyout(.subscriptions, anchorOffset: 100)
        let reopenedFlyout = try #require(controller.flyoutWindow)
        settle(controller.window, reopenedFlyout)
        #expect(controller.handleClick(in: reopenedFlyout, at: NSPoint(x: flyoutRect.midX, y: 2)))
        #expect(!controller.isPanelOpen)
        #expect(controller.flyoutWindow == nil)
    }

    @Test func workspaceActiveAppSpaceAndScreenNotificationsClosePanel() {
        let workspaceCenter = NotificationCenter()
        let defaultCenter = NotificationCenter()
        let model = MenuBarModel()

        // 1. Another app becoming active closes the panel (whereas current app does not).
        let (controller1, placement) = openController(
            model,
            workspaceCenter: workspaceCenter,
            defaultCenter: defaultCenter
        )
        workspaceCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current]
        )
        #expect(controller1.isPanelOpen)

        if let samePIDApp = NSRunningApplication(processIdentifier: NSRunningApplication.current.processIdentifier) {
            workspaceCenter.post(
                name: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                userInfo: [NSWorkspace.applicationUserInfoKey: samePIDApp]
            )
            #expect(controller1.isPanelOpen)
        }

        let otherApp = NSWorkspace.shared.runningApplications.first {
            $0.processIdentifier != NSRunningApplication.current.processIdentifier
        }
        workspaceCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: otherApp.map { [NSWorkspace.applicationUserInfoKey: $0] }
        )
        #expect(!controller1.isPanelOpen)

        // 2. Space change closes the panel.
        controller1.open(at: placement)
        #expect(controller1.isPanelOpen)
        workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(!controller1.isPanelOpen)

        // 3. Display / screen parameter change closes the panel.
        controller1.open(at: placement)
        #expect(controller1.isPanelOpen)
        defaultCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(!controller1.isPanelOpen)
    }

    @Test func panelStaysOpenDuringHelperApprovalAndDismissesNormallyAfterward() async {
        let workspaceCenter = NotificationCenter()
        let defaultCenter = NotificationCenter()
        let helper = MockHelperClient(status: .requiresApproval)
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let takeover = TakeoverCoordinator(
            helperClient: helper,
            systemProxyMonitor: MockSystemProxyMonitor(),
            preferences: MockPreferencesStore(),
            clock: MockClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        let model = MenuBarModel(
            coreState: { .running(runningInfo) },
            isSystemProxyOn: { takeover.isSystemProxyActive },
            isSystemProxyBusy: { takeover.isSystemProxyBusy },
            takeoverNotice: { takeover.notice }
        )
        let (controller, placement) = openController(
            model,
            takeover: takeover,
            workspaceCenter: workspaceCenter,
            defaultCenter: defaultCenter
        )

        // Start enabling System Proxy; coordinator suspends inside Login Items approval wait.
        let toggleTask = Task { await takeover.setSystemProxyEnabled(true) }
        while !takeover.isAwaitingHelperApproval {
            await Task.yield()
        }
        #expect(takeover.notice == .awaitingHelperApproval)
        #expect(controller.isPanelOpen)

        // 1. Global outside mouse click must NOT close the panel while awaiting approval.
        #expect(!controller.handleGlobalMouseDown())
        #expect(controller.isPanelOpen)

        // 2. System Settings (another app) becoming active must NOT close the panel while awaiting approval.
        let otherApp = NSWorkspace.shared.runningApplications.first {
            $0.processIdentifier != NSRunningApplication.current.processIdentifier
        }
        workspaceCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: otherApp.map { [NSWorkspace.applicationUserInfoKey: $0] }
        )
        #expect(controller.isPanelOpen)

        // 3. Cancel approval -> isAwaitingHelperApproval flips back to false immediately.
        takeover.dismissNotice()
        await toggleTask.value
        #expect(!takeover.isAwaitingHelperApproval)
        #expect(controller.isPanelOpen)

        // 4. Now another app activating closes the panel normally.
        workspaceCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: otherApp.map { [NSWorkspace.applicationUserInfoKey: $0] }
        )
        #expect(!controller.isPanelOpen)

        // 5. Reopen and verify global outside click also closes the panel normally.
        controller.open(at: placement)
        #expect(controller.isPanelOpen)
        #expect(controller.handleGlobalMouseDown())
        #expect(!controller.isPanelOpen)

        // 6. Panel stays open across the post-approval readiness ping until takeover finishes,
        //    then dismisses normally afterward.
        struct GateState {
            var entered = false
            var enteredWaiter: CheckedContinuation<Void, Never>?
            var release: CheckedContinuation<Void, Never>?
            var released = false
        }
        let pingGate = OSAllocatedUnfairLock(initialState: GateState())
        let proxyMonitor = MockSystemProxyMonitor()
        let gatedHelper = MockHelperClient(
            status: .requiresApproval,
            pingHandler: {
                await withCheckedContinuation { continuation in
                    let (waiter, immediate) = pingGate.withLock {
                        state -> (CheckedContinuation<Void, Never>?, Bool) in
                        state.entered = true
                        let w = state.enteredWaiter
                        state.enteredWaiter = nil
                        if state.released { return (w, true) }
                        state.release = continuation
                        return (w, false)
                    }
                    waiter?.resume()
                    if immediate { continuation.resume() }
                }
                return .success(
                    HelperPingInfo(
                        protocolVersion: 1,
                        helperPID: 4242,
                        bundleIdentifier: "io.github.jojojotarou.mew",
                        hostAppBundlePath: "/Applications/Mew.app"
                    )
                )
            },
            linkedSystemProxyMonitor: proxyMonitor
        )
        let gatedTakeover = TakeoverCoordinator(
            helperClient: gatedHelper,
            systemProxyMonitor: proxyMonitor,
            preferences: MockPreferencesStore(),
            clock: MockClock(),
            coreState: { .running(runningInfo) },
            reloadCoreWithTUN: { _ in }
        )
        let gatedModel = MenuBarModel(
            coreState: { .running(runningInfo) },
            isSystemProxyOn: { gatedTakeover.isSystemProxyActive },
            isSystemProxyBusy: { gatedTakeover.isSystemProxyBusy },
            takeoverNotice: { gatedTakeover.notice }
        )
        let (gatedController, _) = openController(
            gatedModel,
            takeover: gatedTakeover,
            workspaceCenter: workspaceCenter,
            defaultCenter: defaultCenter
        )

        // Transition status to .enabled inside openLoginItemsSettings so approval immediately
        // completes and enters Step 5 readiness ping.
        gatedHelper.openLoginItemsSettingsHandler = { [weak gatedHelper] in
            gatedHelper?.status = .enabled
        }
        let gatedTask = Task { await gatedTakeover.setSystemProxyEnabled(true) }
        await withCheckedContinuation { continuation in
            let already = pingGate.withLock { state -> Bool in
                if state.entered { return true }
                state.enteredWaiter = continuation
                return false
            }
            if already { continuation.resume() }
        }

        // Still inside post-approval readiness ping -> panel MUST stay open on outside click / app switch.
        #expect(gatedTakeover.isAwaitingHelperApproval)
        #expect(!gatedController.handleGlobalMouseDown())
        #expect(gatedController.isPanelOpen)
        workspaceCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: otherApp.map { [NSWorkspace.applicationUserInfoKey: $0] }
        )
        #expect(gatedController.isPanelOpen)

        // Release readiness ping -> System Proxy finishes enabling -> protection clears -> panel dismisses normally.
        let releaseCont = pingGate.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            let c = state.release
            state.release = nil
            return c
        }
        releaseCont?.resume()
        await gatedTask.value
        #expect(gatedTakeover.isSystemProxyActive)
        #expect(!gatedTakeover.isAwaitingHelperApproval)
        #expect(gatedController.handleGlobalMouseDown())
        #expect(!gatedController.isPanelOpen)
    }

    @Test func keyboardRoutingRespectsTextViewFirstResponderExceptEscapeAndShortcuts() throws {
        var openedSettings = 0
        var quits = 0
        let sub = Subscription(
            id: "sub-1",
            name: "Tokyo",
            url: try #require(URL(string: "https://example.com/sub"))
        )
        let model = MenuBarModel(
            subscriptions: { [sub] },
            activeSubscriptionID: { sub.id },
            onOpenSettings: { openedSettings += 1 }
        )
        let (controller, _) = openController(model)
        controller.quit = { quits += 1 }

        // Normal navigation keys work when panel is key without NSTextView.
        #expect(controller.handleKey(try keyDown(keyCode: 125), in: controller.window))  // ↓
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptions)
        #expect(controller.handleKey(try keyDown(keyCode: 124), in: controller.window))  // →
        let flyout = try #require(controller.flyoutWindow)
        #expect(model.activeFlyout == .subscriptions)

        // Put an NSTextView as first responder in the flyout window.
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        flyout.contentView?.addSubview(textView)
        flyout.makeFirstResponder(textView)
        try #require(flyout.firstResponder is NSTextView)

        // Typing and arrow/return keys are NOT swallowed when editing text.
        #expect(!controller.handleKey(try keyDown(characters: "a", keyCode: 0), in: flyout))
        #expect(!controller.handleKey(try keyDown(keyCode: 125), in: flyout))  // ↓
        #expect(!controller.handleKey(try keyDown(keyCode: 123), in: flyout))  // ←
        #expect(!controller.handleKey(try keyDown(keyCode: 36), in: flyout))  // Return

        // ⌘, and ⌘Q and Esc STILL work even with NSTextView as first responder.
        #expect(controller.handleKey(try keyDown(characters: ",", modifiers: .command, keyCode: 43), in: flyout))
        #expect(openedSettings == 1)

        controller.open(at: makePlacement())
        settle(controller.window)
        #expect(
            controller.handleKey(try keyDown(characters: "q", modifiers: .command, keyCode: 12), in: controller.window))
        #expect(quits == 1)

        controller.open(at: makePlacement())
        model.toggleFlyout(.core, anchorOffset: 150)
        let coreFlyout = try #require(controller.flyoutWindow)
        let coreTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        coreFlyout.contentView?.addSubview(coreTextView)
        coreFlyout.makeFirstResponder(coreTextView)
        #expect(controller.handleKey(try keyDown(keyCode: 53), in: coreFlyout))  // Esc
        #expect(model.activeFlyout == nil)
        #expect(controller.isPanelOpen)
    }

    @Test func statusIconStateTracksCoreTransitionsAndStopsAfterDeinit() async {
        let inputs = ObservableStatusInputs()
        let model = MenuBarModel(
            coreState: { inputs.coreState },
            subscriptionsLoadError: { inputs.subscriptionsLoadError },
            isSystemProxyOn: { inputs.isSystemProxyOn },
            isTUNOn: { inputs.isTUNOn }
        )
        var controller: MenuBarController? = MenuBarController(
            model: model,
            workspaceNotificationCenter: NotificationCenter(),
            defaultNotificationCenter: NotificationCenter()
        )
        controller?.showsWindows = false
        #expect(controller?.currentStatusIconState == .stopped)

        let ports = CorePorts(mixed: 7890, controller: 9090)
        let runningInfo = CoreRunningInfo(profile: .standby, ports: ports, mode: .rule, overrides: [])

        // .stopped -> .starting stays .stopped
        let afterStarting = await observeNextIconState(of: controller) {
            inputs.coreState = .starting(profile: .standby, ports: ports)
        }
        #expect(afterStarting == .stopped)

        // .starting -> .running -> .running
        let afterRunning = await observeNextIconState(of: controller) {
            inputs.coreState = .running(runningInfo)
        }
        #expect(afterRunning == .running)

        // Enabling System Proxy or TUN while running transitions icon to .active, disabling restores .running.
        let afterSystemProxy = await observeNextIconState(of: controller) {
            inputs.isSystemProxyOn = true
        }
        #expect(afterSystemProxy == .active)

        let afterSystemProxyOff = await observeNextIconState(of: controller) {
            inputs.isSystemProxyOn = false
        }
        #expect(afterSystemProxyOff == .running)

        let afterTUN = await observeNextIconState(of: controller) {
            inputs.isTUNOn = true
        }
        #expect(afterTUN == .active)

        let afterTUNOff = await observeNextIconState(of: controller) {
            inputs.isTUNOn = false
        }
        #expect(afterTUNOff == .running)

        // Blocking subscription store load error while running flips status icon to .error,
        // clearing it restores .running.
        let afterBlocking = await observeNextIconState(of: controller) {
            inputs.subscriptionsLoadError = "Could not read subscriptions.json"
        }
        #expect(afterBlocking == .error)

        let afterCleared = await observeNextIconState(of: controller) {
            inputs.subscriptionsLoadError = nil
        }
        #expect(afterCleared == .running)

        // Core failure -> .error
        let afterFailed = await observeNextIconState(of: controller) {
            inputs.coreState = .failed(.samePort(7890))
        }
        #expect(afterFailed == .error)

        // Recovery back to .stopped
        let afterStopped = await observeNextIconState(of: controller) {
            inputs.coreState = .stopped
        }
        #expect(afterStopped == .stopped)

        // Deallocating controller stops observation cleanly when inputs mutate afterward.
        weak let weakController = controller
        controller = nil
        #expect(weakController == nil)
        inputs.coreState = .running(runningInfo)
        await Task.yield()
    }

    private func observeNextIconState(
        of controller: MenuBarController?,
        during mutation: () -> Void
    ) async -> StatusIconState? {
        guard let controller else { return nil }
        return await withCheckedContinuation { continuation in
            controller.onStatusIconStateUpdated = { state in
                controller.onStatusIconStateUpdated = nil
                continuation.resume(returning: state)
            }
            mutation()
        }
    }

    @Test func keyboardOnlyFilterAndSelectWorksInGroupsNodeSearch() async throws {
        let memberNames = (1...10).map { String(format: "HK-%02d", $0) }
        var proxies: [String: ProxyNode] = [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Proxy", all: ["Proxy"], fixed: nil),
            "Proxy": ProxyNode(
                name: "Proxy", type: "Selector", history: [], now: "HK-01", all: memberNames, fixed: nil),
        ]
        for name in memberNames {
            proxies[name] = ProxyNode(name: name, type: "Shadowsocks", history: [], now: nil, all: nil, fixed: nil)
        }
        let client = MockMihomoClient(proxies: ProxySnapshot(proxies: proxies))
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let model = MenuBarModel(session: session, coreState: { .running(runningInfo) })
        let (controller, _) = openController(model)

        model.openFlyout(.groups(selectedGroup: "Proxy"), anchorOffset: 100)
        let flyout = try #require(controller.flyoutWindow)
        #expect(model.showsActiveNodeSearch)

        // ⌘F requests focus in the active node search field.
        #expect(model.searchFocusRequestID == 0)
        #expect(controller.handleKey(try keyDown(characters: "f", modifiers: .command, keyCode: 3), in: flyout))
        #expect(model.searchFocusRequestID == 1)

        // Simulate the search field's NSTextView field editor holding first responder.
        let searchEditor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        flyout.contentView?.addSubview(searchEditor)
        flyout.makeFirstResponder(searchEditor)
        try #require(flyout.firstResponder is NSTextView)

        // Typing and ← cursor movement still go to the text field.
        #expect(!controller.handleKey(try keyDown(characters: "0", keyCode: 29), in: flyout))
        #expect(!controller.handleKey(try keyDown(keyCode: 123), in: flyout))  // ←

        // Filter to a single node, then ↓ and Return select it without leaving the keyboard.
        model.memberQuery = "05"
        #expect(controller.handleKey(try keyDown(keyCode: 125), in: flyout))  // ↓
        #expect(model.keyboard.flyoutFocusedRowID == PanelRowID.node("HK-05"))
        #expect(controller.handleKey(try keyDown(keyCode: 36), in: flyout))  // Return
        while client.selectCalls.isEmpty {
            await Task.yield()
        }
        #expect(client.selectCalls.last?.proxy == "HK-05")
        #expect(client.selectCalls.last?.group == "Proxy")

        // Esc clears search query first, then pops back to groups.
        #expect(controller.handleKey(try keyDown(keyCode: 53), in: flyout))
        #expect(model.memberQuery.isEmpty)
        #expect(model.activeFlyout == .groups(selectedGroup: "Proxy"))
        #expect(controller.handleKey(try keyDown(keyCode: 53), in: flyout))
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
    }

    @Test func keyboardOnlyOpenFilterSelectAndDismissWorksInGlobalMode() async throws {
        let memberNames = ["HK-01", "HK-02", "JP-01", "SG-01"]
        var proxies: [String: ProxyNode] = [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "HK-01", all: ["DIRECT"] + memberNames, fixed: nil),
            "DIRECT": ProxyNode(name: "DIRECT", type: "Direct", history: [], now: nil, all: nil, fixed: nil),
        ]
        for name in memberNames {
            proxies[name] = ProxyNode(name: name, type: "Shadowsocks", history: [], now: nil, all: nil, fixed: nil)
        }
        let client = MockMihomoClient(proxies: ProxySnapshot(proxies: proxies))
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .global,
            overrides: []
        )
        let model = MenuBarModel(session: session, coreState: { .running(runningInfo) })
        let (controller, _) = openController(model)

        // Move focus past Outbound Mode (1st) and Subscriptions (2nd) to GlobalNodeRow (3rd) and open .global flyout with →.
        #expect(controller.handleKey(try keyDown(keyCode: 125), in: controller.window))  // ↓ outboundMode
        #expect(controller.handleKey(try keyDown(keyCode: 125), in: controller.window))  // ↓ subscriptions
        #expect(controller.handleKey(try keyDown(keyCode: 125), in: controller.window))  // ↓ globalNode
        #expect(model.keyboard.focusedRowID == PanelRowID.globalNode)
        #expect(controller.handleKey(try keyDown(keyCode: 124), in: controller.window))  // →
        let flyout = try #require(controller.flyoutWindow)
        #expect(model.activeFlyout == .global)
        #expect(model.showsActiveNodeSearch)

        // ⌘F requests focus in the Global search field.
        #expect(model.searchFocusRequestID == 0)
        #expect(controller.handleKey(try keyDown(characters: "f", modifiers: .command, keyCode: 3), in: flyout))
        #expect(model.searchFocusRequestID == 1)

        // Simulate the search field's NSTextView holding first responder.
        let searchEditor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        flyout.contentView?.addSubview(searchEditor)
        flyout.makeFirstResponder(searchEditor)
        try #require(flyout.firstResponder is NSTextView)

        // Filter to JP-01, then ↓ and Return select it in GLOBAL; Space triggers single-node test when not editing.
        model.memberQuery = "JP"
        #expect(controller.handleKey(try keyDown(keyCode: 125), in: flyout))  // ↓
        #expect(model.keyboard.flyoutFocusedRowID == PanelRowID.node("JP-01"))
        #expect(controller.handleKey(try keyDown(keyCode: 36), in: flyout))  // Return
        while client.selectCalls.isEmpty {
            await Task.yield()
        }
        #expect(client.selectCalls.last == MockMihomoClient.SelectCall(proxy: "JP-01", group: "GLOBAL"))

        // Clear text editor first responder and verify Space triggers delay test on focused node.
        flyout.makeFirstResponder(nil)
        #expect(controller.handleKey(try keyDown(characters: " ", keyCode: 49), in: flyout))  // Space
        while client.delayCalls.isEmpty {
            await Task.yield()
        }
        #expect(client.delayCalls.last?.proxy == "JP-01")

        // Esc clears search query first, then closes the .global flyout, then closes the panel.
        #expect(controller.handleKey(try keyDown(keyCode: 53), in: flyout))
        #expect(model.memberQuery.isEmpty)
        #expect(model.activeFlyout == .global)
        #expect(controller.handleKey(try keyDown(keyCode: 53), in: flyout))
        #expect(model.activeFlyout == nil)
        #expect(controller.isPanelOpen)
        #expect(controller.handleKey(try keyDown(keyCode: 53), in: controller.window))
        #expect(!controller.isPanelOpen)
    }

    @Test func coreFlyoutWindowResizesWhenConditionalProvidersLoad() async throws {
        let client = MockMihomoClient(
            proxyProviders: ProxyProviderList(providers: [
                "airport": ProxyProvider(
                    name: "airport",
                    type: "Proxy",
                    vehicleType: "HTTP",
                    proxies: [],
                    updatedAt: "2026-12-06T10:00:00Z"
                )
            ]),
            ruleProviders: RuleProviderList(providers: [
                "reject": RuleProvider(
                    name: "reject",
                    type: "Rule",
                    vehicleType: "HTTP",
                    behavior: "Domain",
                    ruleCount: 10,
                    updatedAt: "2026-12-06T10:00:00Z"
                )
            ])
        )
        let info = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: [],
            usesFakeIP: true
        )
        let model = MenuBarModel(
            coreState: { .running(info) },
            coreClient: { client }
        )
        let (controller, _) = openController(model)

        model.toggleFlyout(.core, anchorOffset: 240)
        let flyoutWindow = try #require(controller.flyoutWindow)
        settle(controller.window, flyoutWindow)
        let initialHeight = try #require(controller.flyoutPlacement?.panelFrame.height)

        await model.refreshCoreMaintenance()
        settle(controller.window, flyoutWindow)
        let expandedHeight = try #require(controller.flyoutPlacement?.panelFrame.height)

        #expect(expandedHeight == initialHeight + 2 * Metrics.rowHeight)
    }

    @Test func subscriptionsFlyoutWindowResizesWhenClipboardImportAddsSubscription() async throws {
        let first = Subscription(
            id: "sub-1",
            name: "Tokyo",
            url: try #require(URL(string: "https://example.com/tokyo"))
        )
        let second = Subscription(
            id: "sub-2",
            name: "Osaka",
            url: try #require(URL(string: "https://example.com/osaka"))
        )
        let store = ObservableSubscriptions([first])
        let model = MenuBarModel(
            subscriptions: { store.list },
            activeSubscriptionID: { first.id },
            clipboardText: { second.url.absoluteString },
            onImportSubscriptionFromClipboard: { _ in
                store.list.append(second)
                return nil
            }
        )
        let (controller, _) = openController(model)

        model.toggleFlyout(.subscriptions, anchorOffset: 100)
        let flyoutWindow = try #require(controller.flyoutWindow)
        settle(controller.window, flyoutWindow)
        let initialPlacementHeight = try #require(controller.flyoutPlacement?.panelFrame.height)
        let initialWindowHeight = flyoutWindow.frame.height

        model.importSubscriptionFromClipboard()
        while model.isImportingFromClipboard {
            await Task.yield()
        }
        settle(controller.window, flyoutWindow)

        let expandedPlacementHeight = try #require(controller.flyoutPlacement?.panelFrame.height)
        let expandedFrameHeight = try #require(controller.flyoutFrameInWindow?.height)
        #expect(expandedPlacementHeight == initialPlacementHeight + Metrics.twoLineRowHeight)
        #expect(expandedFrameHeight == expandedPlacementHeight)
        #expect(flyoutWindow.frame.height == initialWindowHeight + Metrics.twoLineRowHeight)
        #expect(controller.flyoutWindow === flyoutWindow)
        #expect(model.activeFlyout == .subscriptions)
    }

    @Test func keyboardOnlyOpensNavigatesAndDismissesIssuesFlyoutFromMainPanel() async throws {
        var openedSettings = 0
        var openedMain = 0
        let model = MenuBarModel(
            coreState: { .failed(.process(.portInUse(port: 7890, use: .mixed))) },
            subscriptionsLoadError: { "Could not read subscriptions.json" },
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            onOpenMainWindow: { openedMain += 1 },
            onOpenSettings: { openedSettings += 1 }
        )
        let (controller, _) = openController(model)

        // ↓ focuses Hero issues row at top of main panel; → opens Flyout.issues.
        #expect(controller.handleKey(try keyDown(keyCode: 125), in: controller.window))  // ↓
        #expect(model.keyboard.focusedRowID == PanelRowID.issues)
        #expect(controller.handleKey(try keyDown(keyCode: 124), in: controller.window))  // →
        let flyout = try #require(controller.flyoutWindow)
        #expect(model.activeFlyout == .issues)
        #expect(model.keyboard.flyoutFocusedRowID == PanelRowID.issue("core.portInUse.7890"))

        // ↓ moves to second issue (store load failure), Return opens subscriptions and closes panel.
        #expect(controller.handleKey(try keyDown(keyCode: 125), in: flyout))  // ↓
        #expect(model.keyboard.flyoutFocusedRowID == PanelRowID.issue("subscription.loadFailed"))
        #expect(controller.handleKey(try keyDown(keyCode: 36), in: flyout))  // Return
        #expect(openedMain == 1)
        #expect(!controller.isPanelOpen)

        // Reopen, → opens flyout, ← returns focus to main panel issues row, Return opens flyout, Return opens Settings.
        controller.open(at: makePlacement())
        settle(controller.window)
        #expect(controller.handleKey(try keyDown(keyCode: 125), in: controller.window))  // ↓
        #expect(controller.handleKey(try keyDown(keyCode: 124), in: controller.window))  // →
        let flyout2 = try #require(controller.flyoutWindow)
        #expect(controller.handleKey(try keyDown(keyCode: 123), in: flyout2))  // ←
        #expect(model.activeFlyout == nil)
        #expect(model.keyboard.focusedRowID == PanelRowID.issues)

        #expect(controller.handleKey(try keyDown(keyCode: 36), in: controller.window))  // Return opens flyout
        let flyout3 = try #require(controller.flyoutWindow)
        #expect(controller.handleKey(try keyDown(keyCode: 36), in: flyout3))  // Return opens Settings
        #expect(openedSettings == 1)
        #expect(!controller.isPanelOpen)
    }

    private func keyDown(
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        keyCode: UInt16
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }
}

@MainActor
@Observable
private final class ObservableStatusInputs {
    var coreState: CoreState = .stopped
    var subscriptionsLoadError: String?
    var isSystemProxyOn = false
    var isTUNOn = false
}

@MainActor
@Observable
private final class ObservableSubscriptions {
    var list: [Subscription]
    init(_ list: [Subscription]) { self.list = list }
}
