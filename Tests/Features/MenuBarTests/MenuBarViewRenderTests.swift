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
    @Test func panelRunning() async throws {
        let model = await makeSessionModel()
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelRunningDark() async throws {
        let model = await makeSessionModel()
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

    @Test func panelStopped() throws {
        let model = MenuBarModel(coreState: { .stopped })
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelStoppedDark() throws {
        let model = MenuBarModel(coreState: { .stopped })
        try renderPanel(model, appearance: .darkAqua)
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

    private func makeRunningModel(mode: ProxyMode = .rule) -> MenuBarModel {
        let info = CoreRunningInfo(
            profile: .subscription(id: "sub-1", name: "Tokyo High-Speed"),
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: mode,
            overrides: []
        )
        return MenuBarModel(coreState: { .running(info) })
    }

    private func makeSessionModel() async -> MenuBarModel {
        let snapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL",
                type: "Selector",
                history: [],
                now: "Proxy",
                all: [
                    "Proxy", "Hong Kong", "Pinned Auto", "Fallback", "Slow Route", "Timeout Route", "Untested Route",
                    "LoadBalance",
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
        ])
        let client = MockMihomoClient(proxies: snapshot)
        let session = CoreSession(clock: MockClock())
        session.attach(client: client, streams: MockMihomoStreams())
        while session.proxies == nil {
            await Task.yield()
        }
        let info = CoreRunningInfo(
            profile: .subscription(id: "sub-1", name: "Tokyo High-Speed"),
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        return MenuBarModel(session: session, coreState: { .running(info) })
    }

    private func makeNode(_ name: String, type: String, delay: Int?) -> ProxyNode {
        let history = delay.map { [DelayPoint(time: "2026-12-08T00:00:00Z", delay: $0)] } ?? []
        return ProxyNode(name: name, type: type, history: history, now: nil, all: nil, fixed: nil, udp: true)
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

    private func renderFlyout(
        _ model: MenuBarModel,
        flyout: Flyout,
        appearance: NSAppearance.Name,
        function: String
    ) throws {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let main = NSRect(x: 400, y: 300, width: Metrics.panelWidth, height: 320)
        let maxHeight: CGFloat = 664
        let placement = FlyoutPlacement(
            mainPanelFrame: main,
            rowTop: 520,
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
