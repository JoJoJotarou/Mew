import CoreFoundation
import Foundation
import Mihomo
import Platform
import Profiles
import Runtime
import Testing

@testable import MenuBarFeature

@MainActor
struct CoreIssueMenuBarTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let runningInfo = CoreRunningInfo(
        profile: .subscription(id: "sub-1", name: "Tokyo"),
        ports: CorePorts(mixed: 7890, controller: 9090),
        mode: .rule,
        overrides: []
    )

    private func makeSubscription(
        id: String = "sub-1",
        name: String = "Tokyo",
        upload: Int64? = 10_000_000_000,
        download: Int64? = 20_000_000_000,
        total: Int64? = 100_000_000_000,
        expire: Date? = Date(timeIntervalSince1970: 1_800_000_000).addingTimeInterval(30 * 86_400),
        lastFailure: SubscriptionFailure? = nil
    ) -> Subscription {
        var sub = Subscription(id: id, name: name, url: URL(string: "https://example.com/\(id)")!)
        sub.lastFailure = lastFailure
        if upload != nil || download != nil || total != nil || expire != nil {
            sub.usage = SubscriptionUsage(upload: upload, download: download, total: total, expire: expire)
        }
        return sub
    }

    private func makeNode(_ name: String, delay: Int?) -> ProxyNode {
        let history = delay.map { [DelayPoint(time: "2026-12-08T00:00:00Z", delay: $0)] } ?? []
        return ProxyNode(name: name, type: "Shadowsocks", history: history, now: nil, all: nil, fixed: nil)
    }

    private func makeSession(snapshot: ProxySnapshot) async -> CoreSession {
        let client = MockMihomoClient(proxies: snapshot)
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        return session
    }

    @Test func aggregatesBlockingSubscriptionAndTimedOutIssuesInSeverityOrder() async {
        let snapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Proxy", all: ["Proxy"], fixed: nil),
            "Proxy": ProxyNode(
                name: "Proxy", type: "Selector", history: [], now: "Dead-01",
                all: ["DIRECT", "Dead-01", "Dead-02"], fixed: nil),
            "DIRECT": ProxyNode(name: "DIRECT", type: "Direct", history: [], now: nil, all: nil, fixed: nil),
            "Dead-01": makeNode("Dead-01", delay: 0),
            "Dead-02": makeNode("Dead-02", delay: 0),
        ])
        let session = await makeSession(snapshot: snapshot)

        let failedSub = makeSubscription(
            id: "sub-1",
            name: "Tokyo",
            lastFailure: SubscriptionFailure(date: Self.now.addingTimeInterval(-60), reason: .timedOut)
        )

        let model = MenuBarModel(
            session: session,
            coreState: { .running(Self.runningInfo) },
            subscriptions: { [failedSub] },
            subscriptionsLoadError: { "corrupt store" },
            activeSubscriptionID: { failedSub.id },
            now: { Self.now }
        )

        #expect(model.hasBlockingIssue)
        #expect(
            model.issues.map(\.kind) == [
                .subscriptionLoadFailed,
                .activeGroupAllTimedOut(groupName: "Proxy"),
            ]
        )
        #expect(model.issues.first?.severity == .blocking)

        // Action-less issue rows are disabled for keyboard focus.
        let flyoutRows = model.flyoutRows(for: .issues)
        #expect(flyoutRows.map(\.isEnabled) == [true, false])
    }

    @Test func excludesSubscriptionBadgeWarningsFromHeroAndSurfacesCoreFailures() async {
        final class Inputs {
            var coreState: CoreState = .stopped
            var sub: Subscription
            var updatingIDs: Set<String> = []
            init(sub: Subscription) { self.sub = sub }
        }
        let inputs = Inputs(sub: makeSubscription())
        let model = MenuBarModel(
            coreState: { inputs.coreState },
            subscriptions: { [inputs.sub] },
            activeSubscriptionID: { inputs.sub.id },
            updatingSubscriptionIDs: { inputs.updatingIDs },
            now: { Self.now }
        )

        // Intentional .stopped produces no CoreIssue on a healthy subscription.
        #expect(model.issues.isEmpty)
        #expect(!model.hasBlockingIssue)

        // Subscription badge alerts stay exclusively on the Subscription row (never duplicated in Hero).
        inputs.sub = makeSubscription(
            lastFailure: SubscriptionFailure(date: Self.now.addingTimeInterval(-60), reason: .timedOut)
        )
        #expect(model.issues.isEmpty)
        #expect(!model.hasBlockingIssue)

        inputs.sub = makeSubscription(expire: Self.now.addingTimeInterval(-60))
        #expect(model.issues.isEmpty)

        inputs.sub = makeSubscription(expire: Self.now.addingTimeInterval(3 * 86_400))
        #expect(model.issues.isEmpty)

        inputs.sub = makeSubscription(upload: 90_000_000_000, download: 0, total: 100_000_000_000)
        #expect(model.issues.isEmpty)

        inputs.sub = makeSubscription(upload: 100_000_000_000, download: 0, total: 100_000_000_000)
        #expect(model.issues.isEmpty)

        // Core failure produces a blocking issue.
        inputs.coreState = .failed(.samePort(7890))
        #expect(model.hasBlockingIssue)
        #expect(model.issues.map(\.kind) == [.invalidPort])
    }

    @Test func allTimedOutRequiresRunningCoreAndEveryTestableNodeTimedOut() async {
        // A selected timeout has its own warning while another node remains untested.
        let mixedSnapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Proxy",
                all: ["Proxy", "Dead-01"], fixed: nil),
            "Proxy": ProxyNode(
                name: "Proxy", type: "Selector", history: [], now: "Dead-01",
                all: ["Dead-01", "Fresh-01"], fixed: nil),
            "Dead-01": makeNode("Dead-01", delay: 0),
            "Fresh-01": makeNode("Fresh-01", delay: nil),
        ])
        let mixedSession = await makeSession(snapshot: mixedSnapshot)
        let mixedModel = MenuBarModel(session: mixedSession, coreState: { .running(Self.runningInfo) })
        #expect(mixedModel.issues.map(\.id) == ["proxyGroup.selectedNodeTimedOut.Dead-01"])

        // Global mode checks GLOBAL directly when all its testable nodes timed out.
        let globalDeadSnapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Dead-01",
                all: ["DIRECT", "Dead-01", "Dead-02"], fixed: nil),
            "DIRECT": ProxyNode(name: "DIRECT", type: "Direct", history: [], now: nil, all: nil, fixed: nil),
            "Dead-01": makeNode("Dead-01", delay: 0),
            "Dead-02": makeNode("Dead-02", delay: 0),
        ])
        let globalSession = await makeSession(snapshot: globalDeadSnapshot)
        let globalInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .global,
            overrides: []
        )
        let globalModel = MenuBarModel(session: globalSession, coreState: { .running(globalInfo) })
        #expect(globalModel.issues.map(\.kind) == [.activeGroupAllTimedOut(groupName: "GLOBAL")])

        // Direct mode has no proxy group warning.
        let directInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .direct,
            overrides: []
        )
        let directModel = MenuBarModel(session: globalSession, coreState: { .running(directInfo) })
        #expect(directModel.issues.isEmpty)
    }

    @Test func selectedGlobalNodeTimeoutKeepsTUNOnAndClearsAfterSuccessfulRetest() async {
        let snapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Chosen",
                all: ["Chosen", "Other"], fixed: nil),
            "Chosen": makeNode("Chosen", delay: 40),
            "Other": makeNode("Other", delay: 60),
        ])
        let client = MockMihomoClient(proxies: snapshot)
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil { await Task.yield() }
        let info = CoreRunningInfo(
            profile: .standby, ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .global, overrides: [])
        var tunOn = true
        let model = MenuBarModel(
            session: session, coreState: { .running(info) }, isTUNOn: { tunOn },
            onToggleTUN: { tunOn = $0 })
        #expect(model.issues.isEmpty)

        client.delayHandler = { _, _, _ in .failure(.timedOut) }
        model.testNode("Chosen")
        while model.isTesting("Chosen") { await Task.yield() }
        #expect(model.issues.map(\.kind) == [.selectedNodeTimedOut(nodeName: "Chosen")])
        #expect(model.issues.first?.severity == .warning)
        #expect(!model.hasBlockingIssue)
        #expect(model.isTUNOn)
        #expect(tunOn)

        client.delayHandler = { _, _, _ in .success(ProxyDelay(delay: 50)) }
        model.testNode("Chosen")
        while model.isTesting("Chosen") { await Task.yield() }
        #expect(model.issues.isEmpty)
        #expect(model.isTUNOn)
    }

    @Test(arguments: ["Selector", "URLTest", "Fallback", "LoadBalance"])
    func selectedNodeTimeoutRequiresExplicitPick(type: String) async {
        for pinned in [false, true] {
            let snapshot = ProxySnapshot(proxies: [
                "GLOBAL": ProxyNode(
                    name: "GLOBAL", type: "Selector", history: [], now: "Proxy",
                    all: ["Proxy"], fixed: nil),
                "Proxy": ProxyNode(
                    name: "Proxy", type: type, history: [], now: "Chosen",
                    all: ["Chosen", "Other"], fixed: pinned ? "Chosen" : nil),
                "Chosen": makeNode("Chosen", delay: 0),
                "Other": makeNode("Other", delay: 80),
            ])
            let session = await makeSession(snapshot: snapshot)
            let model = MenuBarModel(session: session, coreState: { .running(Self.runningInfo) })
            let expectsWarning = type == "Selector" || (pinned && type != "LoadBalance")
            #expect(model.issues.isEmpty == !expectsWarning)
        }
    }

    @Test func selectedNodeTimeoutUsesLatestHistoryAndIgnoresUnselectedTimeouts() async {
        for latestDelay in [50, 0] {
            let snapshot = ProxySnapshot(proxies: [
                "GLOBAL": ProxyNode(
                    name: "GLOBAL", type: "Selector", history: [], now: "Proxy",
                    all: ["Proxy"], fixed: nil),
                "Proxy": ProxyNode(
                    name: "Proxy", type: "Selector", history: [], now: "Chosen",
                    all: ["Chosen", "Other"], fixed: nil),
                "Chosen": ProxyNode(
                    name: "Chosen", type: "Shadowsocks",
                    history: [DelayPoint(time: "earlier", delay: 0), DelayPoint(time: "latest", delay: latestDelay)],
                    now: nil, all: nil, fixed: nil),
                "Other": makeNode("Other", delay: 0),
            ])
            let session = await makeSession(snapshot: snapshot)
            let model = MenuBarModel(session: session, coreState: { .running(Self.runningInfo) })
            if latestDelay == 0 {
                #expect(model.issues.map(\.kind) == [.activeGroupAllTimedOut(groupName: "Proxy")])
            } else {
                #expect(model.issues.isEmpty)
            }
        }
    }

    @Test func performIssueActionRoutesAllActionKinds() async {
        var openedSettings = 0
        var openedMain = 0
        var restarts = 0

        let model = MenuBarModel(
            coreState: { .failed(.process(.portInUse(port: 7890, use: .mixed))) },
            onRestartCore: { restarts += 1 },
            onOpenMainWindow: { openedMain += 1 },
            onOpenSettings: { openedSettings += 1 }
        )

        model.panelDidOpen()
        model.performIssueAction(.openSettings)
        #expect(openedSettings == 1)
        #expect(!model.isPanelOpen)

        model.panelDidOpen()
        model.performIssueAction(.openSubscriptions)
        #expect(openedMain == 1)
        #expect(!model.isPanelOpen)

        model.panelDidOpen()
        model.openFlyout(.issues, anchorOffset: 9)
        model.performIssueAction(.restartCore)
        #expect(restarts == 1)
        #expect(model.activeFlyout == nil)

        // Opening `.issues` when there are no issues is a no-op.
        let healthy = MenuBarModel()
        healthy.panelDidOpen()
        healthy.openFlyout(.issues, anchorOffset: 9)
        #expect(healthy.activeFlyout == nil)
    }

    @Test func issuesFlyoutSupportsKeyboardNavigationActivationAndEscDismissal() async {
        var openedSettings = 0
        var openedMain = 0
        let model = MenuBarModel(
            coreState: { .failed(.process(.portInUse(port: 7890, use: .mixed))) },
            subscriptionsLoadError: { "corrupt store" },
            now: { Self.now },
            onOpenMainWindow: { openedMain += 1 },
            onOpenSettings: { openedSettings += 1 }
        )

        // From main panel: ↓ focuses PanelRowID.issues, → opens Flyout.issues with first row focused.
        model.panelDidOpen()
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.issues)
        #expect(model.openFocusedSubmenu())
        #expect(model.activeFlyout == .issues)
        #expect(model.keyboard.isFlyoutOpen)
        #expect(model.keyboard.flyoutFocusedRowID == PanelRowID.issue("core.portInUse.7890"))

        // ↓ moves focus to second issue (store load failure), Return opens subscriptions and closes panel.
        #expect(model.moveFocusDown())
        #expect(model.keyboard.flyoutFocusedRowID == PanelRowID.issue("subscription.loadFailed"))
        #expect(model.activateFocusedRow())
        #expect(openedMain == 1)
        #expect(!model.isPanelOpen)

        // Reopen via keyboard → and verify Esc closes flyout first, then closes panel.
        model.panelDidOpen()
        #expect(model.moveFocusDown())
        #expect(model.openFocusedSubmenu())
        #expect(model.escape())
        #expect(model.activeFlyout == nil)
        #expect(model.isPanelOpen)

        #expect(!model.escape())
        #expect(!model.isPanelOpen)

        // Activating first row opens settings and closes panel.
        model.panelDidOpen()
        #expect(model.moveFocusDown())
        #expect(model.openFocusedSubmenu())
        #expect(model.activateFocusedRow())
        #expect(openedSettings == 1)
        #expect(!model.isPanelOpen)
    }

    @Test func singleActionableIssueActivatesInlineFromKeyboardAndActionlessIssueIsOmitted() async {
        var openedMain = 0
        let singleActionable = MenuBarModel(
            coreState: { .running(Self.runningInfo) },
            subscriptionsLoadError: { "corrupt store" },
            now: { Self.now },
            onOpenMainWindow: { openedMain += 1 }
        )
        singleActionable.panelDidOpen()
        #expect(singleActionable.mainPanelRows.first?.id == PanelRowID.issues)
        #expect(singleActionable.mainPanelRows.first?.opensFlyout == false)
        #expect(singleActionable.moveFocusDown())
        #expect(!singleActionable.openFocusedSubmenu())  // Single inline action, no flyout
        #expect(singleActionable.activateFocusedRow())
        #expect(openedMain == 1)

        // A lone action-less warning (all timed out) does not add an interactive row.
        let deadSnapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Dead-01", all: ["Dead-01"], fixed: nil),
            "Dead-01": makeNode("Dead-01", delay: 0),
        ])
        let deadSession = await makeSession(snapshot: deadSnapshot)
        let globalInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .global,
            overrides: []
        )
        let loneActionless = MenuBarModel(session: deadSession, coreState: { .running(globalInfo) })
        loneActionless.panelDidOpen()
        #expect(loneActionless.issues.count == 1)
        #expect(!loneActionless.mainPanelRows.contains { $0.id == PanelRowID.issues })
    }
}
