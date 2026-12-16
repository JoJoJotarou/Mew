import AppKit
import DesignSystem
import Mihomo
import Platform
import Profiles
import RenderSupport
import Runtime
import SwiftUI
import Testing

@testable import MenuBarFeature

@MainActor
struct MenuBarViewRenderTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func panelRunning() async throws {
        let model = await makeSessionModel()
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelRunningDark() async throws {
        let model = await makeSessionModel()
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelTakeoverActive() async throws {
        let model = await makeSessionModel(isSystemProxyOn: true, isTUNOn: true)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelTakeoverActiveDark() async throws {
        let model = await makeSessionModel(isSystemProxyOn: true, isTUNOn: true)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelAwaitingHelperApprovalNotice() async throws {
        let model = await makeSessionModel(
            isSystemProxyBusy: true,
            takeoverNotice: .awaitingHelperApproval
        )
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelAwaitingHelperApprovalNoticeDark() async throws {
        let model = await makeSessionModel(
            isSystemProxyBusy: true,
            takeoverNotice: .awaitingHelperApproval
        )
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelSystemProxyApprovalDeclinedNotice() async throws {
        let model = await makeSessionModel(takeoverNotice: .systemProxyApprovalDeclined)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelSystemProxyApprovalDeclinedNoticeDark() async throws {
        let model = await makeSessionModel(takeoverNotice: .systemProxyApprovalDeclined)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelHelperUnavailableNotice() async throws {
        let model = await makeSessionModel(takeoverNotice: .helperUnavailable)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelHelperUnavailableNoticeDark() async throws {
        let model = await makeSessionModel(takeoverNotice: .helperUnavailable)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelDirectMode() throws {
        let model = makeRunningModel(mode: .direct)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelDirectModeDark() throws {
        let model = makeRunningModel(mode: .direct)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelGlobalMode() async throws {
        let model = await makeSessionModel(mode: .global)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelGlobalModeDark() async throws {
        let model = await makeSessionModel(mode: .global)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelUpdateAvailable() throws {
        let model = makeRunningModel(availableUpdateVersion: "1.2.0")
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelUpdateAvailableDark() throws {
        let model = makeRunningModel(availableUpdateVersion: "1.2.0")
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelStopped() throws {
        let model = MenuBarModel(coreState: { .stopped })
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelStoppedDark() throws {
        let model = MenuBarModel(coreState: { .stopped })
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func heroCurve() async throws {
        let model = await makeSessionModel(chartStyle: .curve)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroCurveDark() async throws {
        let model = await makeSessionModel(chartStyle: .curve)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func heroDotMatrix() async throws {
        let model = await makeSessionModel(chartStyle: .dotMatrix)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroSteps() async throws {
        let model = await makeSessionModel(chartStyle: .steps)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroPulse() async throws {
        let model = await makeSessionModel(chartStyle: .pulse)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroFlightArc() async throws {
        let model = await makeSessionModel(chartStyle: .flightArc)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroFlightArcDark() async throws {
        let model = await makeSessionModel(chartStyle: .flightArc)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func heroCurveIdle() async throws {
        let model = await makeSessionModel(chartStyle: .curve, sendTrafficSamples: false)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroCurveIdleDark() async throws {
        let model = await makeSessionModel(chartStyle: .curve, sendTrafficSamples: false)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func heroStepsIdle() async throws {
        let model = await makeSessionModel(chartStyle: .steps, sendTrafficSamples: false)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroPulseIdle() async throws {
        let model = await makeSessionModel(chartStyle: .pulse, sendTrafficSamples: false)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroPortInUse() throws {
        let model = MenuBarModel(coreState: { .failed(.process(.portInUse(port: 7890, use: .mixed))) })
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroPortInUseDark() throws {
        let model = MenuBarModel(coreState: { .failed(.process(.portInUse(port: 7890, use: .mixed))) })
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func heroStopped() throws {
        let model = MenuBarModel(coreState: { .stopped })
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroStoppedDark() throws {
        let model = MenuBarModel(coreState: { .stopped })
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func heroWarningIssue() async throws {
        let model = await makeWarningIssueModel()
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroWarningIssueDark() async throws {
        let model = await makeWarningIssueModel()
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func heroMultipleIssues() throws {
        let model = makeMultipleIssuesModel()
        #expect(model.issues.count == 2)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroMultipleIssuesDark() throws {
        let model = makeMultipleIssuesModel()
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func heroRunningMultipleWarnings() async throws {
        let model = await makeRunningMultipleWarningsModel()
        #expect(model.issues.count == 2)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func heroRunningMultipleWarningsDark() async throws {
        let model = await makeRunningMultipleWarningsModel()
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func heroStoppedWithWarning() throws {
        let model = MenuBarModel(
            coreState: { .stopped },
            subscriptionsLoadError: { "Could not read subscriptions.json" },
            now: { Self.now }
        )
        #expect(model.issues.count == 1)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelFocusedRow() async throws {
        let model = await makeSessionModel()
        model.panelDidOpen()
        model.moveFocusDown()
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelFocusedRowDark() async throws {
        let model = await makeSessionModel()
        model.panelDidOpen()
        model.moveFocusDown()
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelSubscriptionWarningBadge() throws {
        let sub = makeSubscription(
            id: "sub-warn",
            name: "Tokyo High-Speed Line With Very Long Name",
            upload: 50_000_000_000,
            download: 120_000_000_000,
            total: 200_000_000_000,
            expire: Self.now.addingTimeInterval(3 * 86_400),
            lastUpdated: Self.now.addingTimeInterval(-300)
        )
        let model = makeRunningModel(subscriptions: [sub], activeID: sub.id)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelSubscriptionWarningBadgeDark() throws {
        let sub = makeSubscription(
            id: "sub-warn",
            name: "Tokyo High-Speed Line With Very Long Name",
            upload: 50_000_000_000,
            download: 120_000_000_000,
            total: 200_000_000_000,
            expire: Self.now.addingTimeInterval(3 * 86_400),
            lastUpdated: Self.now.addingTimeInterval(-300)
        )
        let model = makeRunningModel(subscriptions: [sub], activeID: sub.id)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelSubscriptionCriticalBadge() throws {
        let sub = makeSubscription(
            id: "sub-crit",
            name: "Tokyo High-Speed",
            upload: 10_000_000_000,
            download: 30_000_000_000,
            total: 200_000_000_000,
            expire: Self.now.addingTimeInterval(20 * 86_400),
            lastUpdated: Self.now.addingTimeInterval(-3600),
            lastFailure: SubscriptionFailure(date: Self.now.addingTimeInterval(-120), reason: .timedOut)
        )
        let model = makeRunningModel(subscriptions: [sub], activeID: sub.id)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelSubscriptionCriticalBadgeDark() throws {
        let sub = makeSubscription(
            id: "sub-crit",
            name: "Tokyo High-Speed",
            upload: 10_000_000_000,
            download: 30_000_000_000,
            total: 200_000_000_000,
            expire: Self.now.addingTimeInterval(20 * 86_400),
            lastUpdated: Self.now.addingTimeInterval(-3600),
            lastFailure: SubscriptionFailure(date: Self.now.addingTimeInterval(-120), reason: .timedOut)
        )
        let model = makeRunningModel(subscriptions: [sub], activeID: sub.id)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelSubscriptionEmpty() throws {
        let model = makeRunningModel(subscriptions: [], activeID: nil)
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelSubscriptionEmptyDark() throws {
        let model = makeRunningModel(subscriptions: [], activeID: nil)
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelSubscriptionEmptyClipboard() throws {
        let model = makeRunningModel(
            subscriptions: [],
            activeID: nil,
            clipboardText: "https://sub.example.com/clash?token=abc"
        )
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelSubscriptionEmptyClipboardDark() throws {
        let model = makeRunningModel(
            subscriptions: [],
            activeID: nil,
            clipboardText: "https://sub.example.com/clash?token=abc"
        )
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func flyoutGroups() async throws {
        try await renderGroupsFlyout(appearance: .aqua)
    }

    @Test func flyoutGroupsDark() async throws {
        try await renderGroupsFlyout(appearance: .darkAqua)
    }

    @Test func flyoutGroupNodeList() async throws {
        try await renderGroupNodeListFlyout(appearance: .aqua)
    }

    @Test func flyoutGroupNodeListDark() async throws {
        try await renderGroupNodeListFlyout(appearance: .darkAqua)
    }

    @Test func flyoutSubscriptions() throws {
        try renderSubscriptionsFlyout(focusSecondRow: false, appearance: .aqua)
    }

    @Test func flyoutSubscriptionsDark() throws {
        try renderSubscriptionsFlyout(focusSecondRow: false, appearance: .darkAqua)
    }

    @Test func flyoutSubscriptionsFocused() throws {
        try renderSubscriptionsFlyout(focusSecondRow: true, appearance: .aqua)
    }

    @Test func flyoutSubscriptionsFocusedDark() throws {
        try renderSubscriptionsFlyout(focusSecondRow: true, appearance: .darkAqua)
    }

    @Test func flyoutGlobalNodes() async throws {
        try await renderGlobalNodesFlyout(appearance: .aqua)
    }

    @Test func flyoutGlobalNodesDark() async throws {
        try await renderGlobalNodesFlyout(appearance: .darkAqua)
    }

    @Test func flyoutIssues() async throws {
        try await renderIssuesFlyout(appearance: .aqua)
    }

    @Test func flyoutIssuesDark() async throws {
        try await renderIssuesFlyout(appearance: .darkAqua)
    }

    private func makeRunningModel(
        mode: ProxyMode = .rule,
        subscriptions: [Subscription]? = nil,
        activeID: String? = "sub-1",
        updatingIDs: Set<String> = [],
        availableUpdateVersion: String? = nil,
        clipboardText: String? = nil
    ) -> MenuBarModel {
        let defaultSub = makeSubscription(
            id: "sub-1",
            name: "Tokyo High-Speed",
            upload: 10_000_000_000,
            download: 30_000_000_000,
            total: 200_000_000_000,
            expire: Self.now.addingTimeInterval(30 * 86_400),
            lastUpdated: Self.now.addingTimeInterval(-180)
        )
        let list = subscriptions ?? [defaultSub]
        let profile: CoreProfileSummary =
            if let active = list.first(where: { $0.id == activeID }) {
                .subscription(id: active.id, name: active.name)
            } else {
                .standby
            }
        let info = CoreRunningInfo(
            profile: profile,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: mode,
            overrides: []
        )
        return MenuBarModel(
            coreState: { .running(info) },
            subscriptions: { list },
            activeSubscriptionID: { activeID },
            updatingSubscriptionIDs: { updatingIDs },
            availableUpdateVersion: { availableUpdateVersion },
            now: { Self.now },
            clipboardText: { clipboardText }
        )
    }

    @Test func flyoutCoreFull() async throws {
        try await renderCoreFlyout(full: true, appearance: .aqua)
    }

    @Test func flyoutCoreFullDark() async throws {
        try await renderCoreFlyout(full: true, appearance: .darkAqua)
    }

    @Test func flyoutCoreMinimal() async throws {
        try await renderCoreFlyout(full: false, appearance: .aqua)
    }

    @Test func flyoutCoreMinimalDark() async throws {
        try await renderCoreFlyout(full: false, appearance: .darkAqua)
    }

    private func makeWarningIssueModel() async -> MenuBarModel {
        let deadSnapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Proxy", all: ["Proxy"], fixed: nil),
            "Proxy": ProxyNode(
                name: "Proxy", type: "Selector", history: [], now: "Dead-01",
                all: ["DIRECT", "Dead-01"], fixed: nil),
            "DIRECT": ProxyNode(name: "DIRECT", type: "Direct", history: [], now: nil, all: nil, fixed: nil),
            "Dead-01": ProxyNode(
                name: "Dead-01",
                type: "Shadowsocks",
                history: [DelayPoint(time: "2026-12-08T00:00:00Z", delay: 0)],
                now: nil,
                all: nil,
                fixed: nil
            ),
        ])
        let session = CoreSession(clock: MockClock())
        session.attach(client: MockMihomoClient(proxies: deadSnapshot), streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let sub = makeSubscription(
            id: "sub-warn",
            name: "Tokyo High-Speed",
            upload: 10_000_000_000,
            download: 30_000_000_000,
            total: 200_000_000_000,
            expire: Self.now.addingTimeInterval(30 * 86_400),
            lastUpdated: Self.now.addingTimeInterval(-3_600)
        )
        let info = CoreRunningInfo(
            profile: .subscription(id: sub.id, name: sub.name),
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        return MenuBarModel(
            session: session,
            coreState: { .running(info) },
            subscriptions: { [sub] },
            activeSubscriptionID: { sub.id },
            now: { Self.now }
        )
    }

    private func makeMultipleIssuesModel() -> MenuBarModel {
        MenuBarModel(
            coreState: { .failed(.process(.portInUse(port: 7890, use: .mixed))) },
            subscriptionsLoadError: { "Could not read subscriptions.json" },
            now: { Self.now }
        )
    }

    private func makeRunningMultipleWarningsModel() async -> MenuBarModel {
        let deadSnapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Proxy", all: ["Proxy"], fixed: nil),
            "Proxy": ProxyNode(
                name: "Proxy", type: "Selector", history: [], now: "Dead-01",
                all: ["DIRECT", "Dead-01", "Dead-02"], fixed: nil),
            "DIRECT": ProxyNode(name: "DIRECT", type: "Direct", history: [], now: nil, all: nil, fixed: nil),
            "Dead-01": ProxyNode(
                name: "Dead-01",
                type: "Shadowsocks",
                history: [DelayPoint(time: "2026-12-08T00:00:00Z", delay: 0)],
                now: nil,
                all: nil,
                fixed: nil
            ),
            "Dead-02": ProxyNode(
                name: "Dead-02",
                type: "Shadowsocks",
                history: [DelayPoint(time: "2026-12-08T00:00:00Z", delay: 0)],
                now: nil,
                all: nil,
                fixed: nil
            ),
        ])
        let client = MockMihomoClient(proxies: deadSnapshot)
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let info = CoreRunningInfo(
            profile: .subscription(id: "sub-warn-2", name: "Tokyo High-Speed"),
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        return MenuBarModel(
            session: session,
            coreState: { .running(info) },
            subscriptionsLoadError: { "Could not read subscriptions.json" },
            now: { Self.now }
        )
    }

    private func makeSessionModel(
        mode: ProxyMode = .rule,
        chartStyle: HeroChartStyle = .curve,
        sendTrafficSamples: Bool = true,
        subscriptions customSubscriptions: [Subscription]? = nil,
        activeID customActiveID: String? = nil,
        isSystemProxyOn: Bool = false,
        isSystemProxyBusy: Bool = false,
        isTUNOn: Bool = false,
        isTUNBusy: Bool = false,
        takeoverNotice: TakeoverNotice? = nil
    ) async -> MenuBarModel {
        let snapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL",
                type: "Selector",
                history: [],
                now: "Hong Kong",
                all: [
                    "Proxy", "Hong Kong", "Pinned Auto", "Fallback", "Slow Route", "Timeout Route", "Untested Route",
                    "LoadBalance",
                    "DIRECT", "REJECT",
                    "HK-01", "HK-02", "HK-03", "HK-04", "HK-05", "HK-06", "剩余流量：58.14 GB", "JP-01",
                ],
                fixed: nil
            ),
            "Proxy": ProxyNode(
                name: "Proxy",
                type: "Selector",
                history: [],
                now: "Hong Kong",
                all: ["Hong Kong", "DIRECT", "HK-01", "JP-01"],
                fixed: nil
            ),
            "Hong Kong": ProxyNode(
                name: "Hong Kong",
                type: "URLTest",
                history: [],
                now: "HK-01",
                all: [
                    "Pinned Auto",
                    "DIRECT",
                    "HK-01",
                    "HK-02",
                    "HK-03",
                    "HK-04",
                    "HK-05",
                    "HK-06",
                    "剩余流量：58.14 GB",
                    "HK-07",
                ],
                fixed: "HK-01"
            ),
            "Pinned Auto": ProxyNode(
                name: "Pinned Auto",
                type: "URLTest",
                history: [],
                now: "SG-01",
                all: ["SG-01", "SG-02"],
                fixed: "SG-01"
            ),
            "Fallback": ProxyNode(
                name: "Fallback",
                type: "Fallback",
                history: [],
                now: "US-01",
                all: ["US-01", "DIRECT"],
                fixed: nil
            ),
            "Slow Route": ProxyNode(
                name: "Slow Route",
                type: "Selector",
                history: [],
                now: "EU-01",
                all: ["EU-01"],
                fixed: nil
            ),
            "Timeout Route": ProxyNode(
                name: "Timeout Route",
                type: "Selector",
                history: [],
                now: "Dead-01",
                all: ["Dead-01"],
                fixed: nil
            ),
            "Untested Route": ProxyNode(
                name: "Untested Route",
                type: "Selector",
                history: [],
                now: "Fresh-01",
                all: ["Fresh-01"],
                fixed: nil
            ),
            "LoadBalance": ProxyNode(
                name: "LoadBalance",
                type: "LoadBalance",
                history: [],
                now: nil,
                all: ["HK-01", "JP-01"],
                fixed: nil
            ),
            "HK-01": makeNode("HK-01", type: "Shadowsocks", delay: 42),
            "HK-02": makeNode("HK-02", type: "Trojan", delay: 185),
            "HK-03": makeNode("HK-03", type: "Vmess", delay: 410),
            "HK-04": makeNode("HK-04", type: "Hysteria2", delay: 720),
            "HK-05": makeNode("HK-05", type: "Shadowsocks", delay: 0),
            "HK-06": makeNode("HK-06", type: "Shadowsocks", delay: nil),
            "HK-07": makeNode("HK-07", type: "Shadowsocks", delay: 98),
            "剩余流量：58.14 GB": makeNode("剩余流量：58.14 GB", type: "Shadowsocks", delay: nil),
            "JP-01": makeNode("JP-01", type: "Shadowsocks", delay: 68),
            "SG-01": makeNode("SG-01", type: "Trojan", delay: 210),
            "SG-02": makeNode("SG-02", type: "Trojan", delay: 95),
            "US-01": makeNode("US-01", type: "Hysteria2", delay: 450),
            "EU-01": makeNode("EU-01", type: "Vmess", delay: 720),
            "Dead-01": makeNode("Dead-01", type: "Shadowsocks", delay: 0),
            "Fresh-01": makeNode("Fresh-01", type: "Shadowsocks", delay: nil),
            "DIRECT": makeNode("DIRECT", type: "Direct", delay: nil),
            "REJECT": makeNode("REJECT", type: "Reject", delay: nil),
        ])
        let client = MockMihomoClient(proxies: snapshot)
        let streams = MockMihomoStreams()
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: streams)
        while session.proxies == nil {
            await Task.yield()
        }
        let defaultSub = makeSubscription(
            id: "sub-1",
            name: "Tokyo High-Speed",
            upload: 10_000_000_000,
            download: 30_000_000_000,
            total: 200_000_000_000,
            expire: Self.now.addingTimeInterval(30 * 86_400),
            lastUpdated: Self.now.addingTimeInterval(-180)
        )
        let ledgerDate = Date(timeIntervalSinceReferenceDate: 750_000_000)
        let ledger = TrafficLedger(store: MockTrafficLedgerStore(), now: { ledgerDate })
        ledger.start()
        ledger.ingest(TrafficSample(up: 0, down: 0, upTotal: 0, downTotal: 0))
        ledger.ingest(TrafficSample(up: 14_200, down: 1_340_000, upTotal: 124_000_000, downTotal: 2_380_000_000))
        let activeSub = customSubscriptions ?? [defaultSub]
        let resolvedActiveID = customActiveID ?? defaultSub.id
        let activeName = activeSub.first(where: { $0.id == resolvedActiveID })?.name ?? defaultSub.name
        let info = CoreRunningInfo(
            profile: .subscription(id: resolvedActiveID, name: activeName),
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: mode,
            overrides: []
        )
        let model = MenuBarModel(
            session: session,
            trafficLedger: ledger,
            coreState: { .running(info) },
            subscriptions: { activeSub },
            activeSubscriptionID: { resolvedActiveID },
            isSystemProxyOn: { isSystemProxyOn },
            isSystemProxyBusy: { isSystemProxyBusy },
            isTUNOn: { isTUNOn },
            isTUNBusy: { isTUNBusy },
            takeoverNotice: { takeoverNotice },
            now: { Self.now }
        )
        model.chartStyle = chartStyle
        model.panelDidOpen()
        while streams.activeTrafficCount == 0 || streams.activeConnectionsCount == 0 {
            await Task.yield()
        }

        if sendTrafficSamples {
            for index in 0..<72 {
                let wave = Double((index * 17 + 5) % 19) / 18.0
                let up = index == 71 ? 14_200 : Int(4_000 + wave * 280_000)
                let down = index == 71 ? 1_340_000 : Int(60_000 + wave * 3_400_000)
                streams.sendTraffic(TrafficSample(up: up, down: down, upTotal: up, downTotal: down))
                while session.trafficHistory.count < index + 1 {
                    await Task.yield()
                }
            }
        }
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 0,
                uploadTotal: 0,
                memory: 1_000,
                connections: [
                    makeConnection(id: "c-hk", chains: ["HK-01", "Proxy"], upload: 0, download: 0),
                    makeConnection(id: "c-us", chains: ["US-01", "Fallback"], upload: 0, download: 0),
                    makeConnection(id: "c-direct", chains: ["DIRECT"], upload: 0, download: 0),
                ]
            ))
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 1_000_000,
                uploadTotal: 100_000,
                memory: 1_000,
                connections: [
                    makeConnection(id: "c-hk", chains: ["HK-01", "Proxy"], upload: 68_000, download: 680_000),
                    makeConnection(id: "c-us", chains: ["US-01", "Fallback"], upload: 22_000, download: 220_000),
                    makeConnection(id: "c-direct", chains: ["DIRECT"], upload: 10_000, download: 100_000),
                ]
            ))
        let expectedTrafficCount = sendTrafficSamples ? 72 : 0
        while session.trafficHistory.count < expectedTrafficCount || session.exitShares.isEmpty {
            await Task.yield()
        }

        return model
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

    private func makeNode(_ name: String, type: String, delay: Int?) -> ProxyNode {
        let history = delay.map { [DelayPoint(time: "2026-12-08T00:00:00Z", delay: $0)] } ?? []
        return ProxyNode(name: name, type: type, history: history, now: nil, all: nil, fixed: nil, udp: true)
    }

    private func makeSubscription(
        id: String,
        name: String,
        upload: Int64? = nil,
        download: Int64? = nil,
        total: Int64? = nil,
        expire: Date? = nil,
        lastUpdated: Date? = nil,
        lastFailure: SubscriptionFailure? = nil
    ) -> Subscription {
        var sub = Subscription(id: id, name: name, url: URL(string: "https://example.com/\(id)")!)
        sub.lastUpdated = lastUpdated
        sub.lastFailure = lastFailure
        if upload != nil || download != nil || total != nil || expire != nil {
            sub.usage = SubscriptionUsage(upload: upload, download: download, total: total, expire: expire)
        }
        return sub
    }

    private func makeFlyoutSampleSubscriptions() -> [Subscription] {
        [
            makeSubscription(
                id: "sub-1",
                name: "Tokyo High-Speed",
                upload: 10_000_000_000,
                download: 30_000_000_000,
                total: 200_000_000_000,
                expire: Self.now.addingTimeInterval(45 * 86_400),
                lastUpdated: Self.now.addingTimeInterval(-180)
            ),
            makeSubscription(
                id: "sub-2",
                name: "Singapore Low Traffic & Expiring Soon",
                upload: 15_000_000_000,
                download: 73_000_000_000,
                total: 100_000_000_000,
                expire: Self.now.addingTimeInterval(3 * 86_400),
                lastUpdated: Self.now.addingTimeInterval(-2 * 3_600)
            ),
            makeSubscription(
                id: "sub-3",
                name: "Hong Kong Exhausted & Expired",
                upload: 20_000_000_000,
                download: 77_000_000_000,
                total: 100_000_000_000,
                expire: Self.now.addingTimeInterval(-2 * 86_400),
                lastUpdated: Self.now.addingTimeInterval(-2 * 86_400),
                lastFailure: SubscriptionFailure(date: Self.now.addingTimeInterval(-600), reason: .httpStatus(403))
            ),
            makeSubscription(
                id: "sub-4",
                name: "Self-hosted Backup",
                lastUpdated: Self.now.addingTimeInterval(-30)
            ),
            makeSubscription(
                id: "sub-5",
                name: "Osaka Perpetual Plan",
                upload: 5_000_000_000,
                download: 20_000_000_000,
                total: 100_000_000_000,
                expire: nil,
                lastUpdated: Self.now.addingTimeInterval(-7_200)
            ),
        ]
    }

    private func renderPanel(
        _ model: MenuBarModel,
        appearance: NSAppearance.Name,
        function: String = #function
    ) throws {
        let view = MenuBarView(model: model, maxHeight: 664)
            .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
        try render(view, appearance: appearance, function: function)
    }

    private func renderGroupsFlyout(
        appearance: NSAppearance.Name,
        function: String = #function
    ) async throws {
        let model = await makeSessionModel()
        model.panelDidOpen()
        let flyout = Flyout.groups(selectedGroup: nil)
        model.openFlyout(flyout, anchorOffset: 100)
        try renderFlyout(model, flyout: flyout, appearance: appearance, function: function)
    }

    private func renderGroupNodeListFlyout(
        appearance: NSAppearance.Name,
        function: String = #function
    ) async throws {
        let model = await makeSessionModel()
        model.panelDidOpen()
        let flyout = Flyout.groups(selectedGroup: "Hong Kong")
        model.openFlyout(flyout, anchorOffset: 100)
        try renderFlyout(model, flyout: flyout, appearance: appearance, function: function)
    }

    private func renderSubscriptionsFlyout(
        focusSecondRow: Bool,
        appearance: NSAppearance.Name,
        function: String = #function
    ) throws {
        let subs = makeFlyoutSampleSubscriptions()
        let model = makeRunningModel(subscriptions: subs, activeID: "sub-1", updatingIDs: ["sub-5"])
        model.panelDidOpen()
        model.openFlyout(.subscriptions, anchorOffset: 100, focusFirst: focusSecondRow)
        if focusSecondRow {
            model.moveFocusDown()
        }
        try renderFlyout(model, flyout: .subscriptions, appearance: appearance, function: function)
    }

    private func renderGlobalNodesFlyout(
        appearance: NSAppearance.Name,
        function: String = #function
    ) async throws {
        let model = await makeSessionModel(mode: .global)
        model.panelDidOpen()
        let flyout = Flyout.global
        model.openFlyout(flyout, anchorOffset: 100)
        try renderFlyout(model, flyout: flyout, appearance: appearance, function: function)
    }

    private func renderCoreFlyout(
        full: Bool,
        appearance: NSAppearance.Name,
        function: String = #function
    ) async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let client: MockMihomoClient
        let geoUpdatedAt: Date?
        if full {
            client = MockMihomoClient(
                proxyProviders: ProxyProviderList(providers: [
                    "airport": ProxyProvider(
                        name: "airport",
                        type: "Proxy",
                        vehicleType: "HTTP",
                        proxies: [],
                        updatedAt: ISO8601DateFormatter().string(from: now.addingTimeInterval(-3600 * 3))
                    )
                ]),
                ruleProviders: RuleProviderList(providers: [
                    "reject": RuleProvider(
                        name: "reject",
                        type: "Rule",
                        vehicleType: "HTTP",
                        behavior: "Domain",
                        ruleCount: 100,
                        updatedAt: ISO8601DateFormatter().string(from: now.addingTimeInterval(-3600 * 24 * 2))
                    )
                ])
            )
            geoUpdatedAt = now.addingTimeInterval(-3600 * 24 * 5)
        } else {
            client = MockMihomoClient()
            geoUpdatedAt = nil
        }

        let info = CoreRunningInfo(
            profile: .subscription(id: "sub-1", name: "Tokyo High-Speed"),
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: [],
            usesFakeIP: full
        )
        let model = MenuBarModel(
            coreState: { .running(info) },
            coreClient: { client },
            geoUpdatedAt: { geoUpdatedAt },
            clock: PassiveClock(),
            now: { now },
            languageIdentifier: "en"
        )
        model.panelDidOpen()
        model.openFlyout(.core, anchorOffset: 240)
        await model.refreshCoreMaintenance()
        try renderFlyout(model, flyout: .core, rowTop: 420, appearance: appearance, function: function)
    }

    private func renderIssuesFlyout(
        appearance: NSAppearance.Name,
        function: String = #function
    ) async throws {
        let deadSnapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Proxy", all: ["Proxy"], fixed: nil),
            "Proxy": ProxyNode(
                name: "Proxy", type: "Selector", history: [], now: "Dead-01",
                all: ["DIRECT", "Dead-01"], fixed: nil),
            "DIRECT": ProxyNode(name: "DIRECT", type: "Direct", history: [], now: nil, all: nil, fixed: nil),
            "Dead-01": ProxyNode(
                name: "Dead-01",
                type: "Shadowsocks",
                history: [DelayPoint(time: "2026-12-08T00:00:00Z", delay: 0)],
                now: nil,
                all: nil,
                fixed: nil
            ),
        ])
        let client = MockMihomoClient(proxies: deadSnapshot)
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let failedSub = makeSubscription(
            id: "sub-crit",
            name: "Tokyo High-Speed",
            upload: 10_000_000_000,
            download: 30_000_000_000,
            total: 200_000_000_000,
            expire: Self.now.addingTimeInterval(30 * 86_400),
            lastUpdated: Self.now.addingTimeInterval(-3_600),
            lastFailure: SubscriptionFailure(date: Self.now.addingTimeInterval(-120), reason: .timedOut)
        )
        let info = CoreRunningInfo(
            profile: .subscription(id: failedSub.id, name: failedSub.name),
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let model = MenuBarModel(
            session: session,
            coreState: { .running(info) },
            subscriptions: { [failedSub] },
            subscriptionsLoadError: { "Could not read subscriptions.json" },
            activeSubscriptionID: { failedSub.id },
            now: { Self.now }
        )
        model.panelDidOpen()
        let flyout = Flyout.issues
        model.openFlyout(flyout, anchorOffset: 9, focusFirst: true)
        try renderFlyout(model, flyout: flyout, appearance: appearance, function: function)
    }

    private func renderFlyout(
        _ model: MenuBarModel,
        flyout: Flyout,
        rowTop: CGFloat = 520,
        appearance: NSAppearance.Name,
        function: String
    ) throws {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let main = NSRect(x: 400, y: 300, width: Metrics.panelWidth, height: 420)
        let maxHeight: CGFloat = 664
        let placement = FlyoutPlacement(
            mainPanelFrame: main,
            rowTop: rowTop,
            contentHeight: model.flyoutContentHeight(for: flyout, cappedAt: maxHeight),
            roomHeight: model.flyoutRoomHeight(for: flyout, cappedAt: maxHeight),
            maxHeight: maxHeight,
            visibleFrame: screen
        )
        let view = FlyoutShellView(
            model: model,
            flyout: flyout,
            placement: placement,
            presentation: FlyoutPresentation(isShown: true)
        )
        .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
        try render(view, size: placement.windowFrame.size, appearance: appearance, function: function)
    }
}
