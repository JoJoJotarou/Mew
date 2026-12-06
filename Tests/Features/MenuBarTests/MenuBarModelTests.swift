import Foundation
import Platform
import Testing

@testable import MenuBarFeature

@MainActor
struct MenuBarModelTests {
    private let hongKong = "🇭🇰【亚洲】香港01丨直连"
    private let japan = "🇯🇵【亚洲】日本01丨直连"
    private let usNative = "🇺🇸【北美洲】美国01原生丨直连【2x】"
    private let koreaMisnamed = "🇰🇷【亚洲】韩国02丨直连"
    private let hongKongIEPL = "🇭🇰【亚洲】香港03丨IEPL【1.5x】"

    @Test func heroReportsActualExitSharesInRuleMode() throws {
        let model = MenuBarModel(platform: .mock())
        let exits = model.activeExits
        try #require(exits.count == 3)
        #expect(exits[0].name == hongKong)
        #expect(abs(exits[0].share - 0.68) < 0.01)
        #expect(exits[1].name == usNative)
        #expect(abs(exits[1].share - 0.22) < 0.01)
        #expect(exits[2].isDirect)
        #expect(abs(exits[2].share - 0.10) < 0.01)
        // US 01's IP is American though it reaches Cloudflare in Singapore: websites see the US.
        // Every raw name stays in the tooltip.
        #expect(
            HeroHeadline.resolve(for: model)
                == .exits(
                    title: "Hong Kong", share: "68%",
                    subtitle: [.exit(name: "United States", share: "22%"), .whole("Direct 10%")],
                    nodes: "68%  \(hongKong)\n22%  \(usNative)\n10%  Direct")
        )
    }

    @Test func heroMergesExitsInTheSamePlace() {
        let model = MenuBarModel(platform: .mock())
        model.select(hongKongIEPL, in: "🤖 AI 服务")
        #expect(
            HeroHeadline.resolve(for: model)
                == .exits(
                    title: "Hong Kong", share: "90%", subtitle: [.whole("Direct 10%")],
                    nodes: "68%  \(hongKong)\n22%  \(hongKongIEPL)\n10%  Direct")
        )
    }

    @Test func heroNamesAnUnmeasuredExitByItsGuessedPlace() throws {
        let model = MenuBarModel(platform: .mock())
        model.select(japan, in: "节点选择")
        guard case .exits(let title, let share, let subtitle, _) = HeroHeadline.resolve(for: model) else {
            Issue.record("busy hero has no exit title")
            return
        }
        #expect(title == "Japan")
        #expect(share == "68%")
        #expect(subtitle.first == .text("Location not measured"))
    }

    @Test func heroKeepsTheRawNameOfAnExitWithNoGuessablePlace() {
        func share(_ name: String, _ share: Double) -> ExitShare {
            ExitShare(name: name, rate: .zero, share: share)
        }
        let unmeasured = ExitLocation.approximate(.init(guess: nil, reason: .notProbed))
        let places = HeroPlace.group([share("Node A", 0.5), share("Node B", 0.3), share("Node C", 0.2)]) { _ in
            unmeasured
        }
        #expect(places.map(\.label) == ["Node A", "Node B", "Node C"])
    }

    @Test func heroFlagsAMeasuredExitItsNameMisplaces() throws {
        let model = MenuBarModel(platform: .mock())
        model.select(koreaMisnamed, in: "节点选择")
        guard case .exits(let title, _, let subtitle, _) = HeroHeadline.resolve(for: model) else {
            Issue.record("busy hero has no exit title")
            return
        }
        #expect(title == "Tokyo")
        #expect(subtitle.first == .text("Name says South Korea"))
    }

    @Test func selectingANodeUpdatesTheExitsAndMapRoutes() throws {
        let model = MenuBarModel(platform: .mock())
        model.select(japan, in: "节点选择")
        let top = try #require(model.activeExits.first)
        #expect(top.name == japan)
        #expect(abs(top.share - 0.68) < 0.01)
        #expect(model.mapRoutes.first?.style == .approximate)
    }

    @Test func aGroupPickingAnotherGroupShowsTheWholePath() {
        let model = MenuBarModel(platform: .mock())
        #expect(model.pick(of: "📺 流媒体").path == ["节点选择", hongKong])
        #expect(model.pick(of: "📺 流媒体").latency == .milliseconds(86))
        #expect(model.pick(of: "🛑 广告拦截") == .init(path: ["REJECT"], latency: nil))
        model.select(japan, in: "节点选择")
        #expect(model.pick(of: "📺 流媒体").path == ["节点选择", japan])
    }

    @Test func infoEntriesAreNeverSelectable() throws {
        let model = MenuBarModel(platform: .mock())
        let group = try #require(model.groups.first { $0.name == "🤖 AI 服务" })
        let members = model.selectableMembers(of: group)
        #expect(group.members.count == 33)
        #expect(members.count == 27)
        #expect(!members.contains { $0.contains("剩余流量") || $0.contains("官网") })

        model.select("套餐到期：2027-01-12", in: group.name)
        #expect(model.pick(of: group.name).path == [usNative])
    }

    @Test func searchFiltersMembersAsTyped() throws {
        let model = MenuBarModel(platform: .mock())
        let group = try #require(model.groups.first { $0.name == "🤖 AI 服务" })
        #expect(model.selectableMembers(of: group, matching: "日本").count == 5)
        #expect(model.selectableMembers(of: group, matching: "vless").count == 5)
        #expect(model.selectableMembers(of: group, matching: "  ").count == 27)
        #expect(model.selectableMembers(of: group, matching: "火星").isEmpty)
    }

    @Test func openingAnotherListSwapsItAndClearsTheSearch() {
        let model = MenuBarModel(platform: .mock())
        var changes = 0
        model.onDetailChange = { changes += 1 }
        model.toggleDetail(.group("📺 流媒体"), anchor: 120)
        model.memberQuery = "香港"
        model.toggleDetail(.subscriptions, anchor: 40)
        #expect(model.detail == .subscriptions)
        #expect(model.detailAnchor == 40)
        #expect(model.memberQuery.isEmpty)
        model.toggleDetail(.subscriptions, anchor: 40)
        #expect(model.detail == nil)
        #expect(changes == 3)
        model.toggleDetail(.group("no such group"), anchor: 0)
        #expect(model.detail == nil)
    }

    /// A click in the main panel closes the flyout before the clicked control acts; when
    /// that control is the flyout's own row, it stays closed instead of opening again.
    @Test func aClickInThePanelClosesTheFlyoutAndItsOwnRowKeepsItClosed() {
        let model = MenuBarModel(platform: .mock())
        model.toggleDetail(.groups, anchor: 100)
        model.showGroup("🤖 AI 服务")
        model.panelClickBegan()
        #expect(model.detail == nil)
        // 代理组's row: the flyout it just closed, at either level.
        model.toggleDetail(.groups, anchor: 100)
        #expect(model.detail == nil)

        model.toggleDetail(.groups, anchor: 100)
        model.panelClickBegan()
        model.toggleDetail(.subscriptions, anchor: 60)
        #expect(model.detail == .subscriptions)

        model.panelClickBegan()
        model.setTun(!model.isTunOn)
        #expect(model.detail == nil)
        model.panelClickBegan()
        model.toggleDetail(.group("节点选择"), anchor: 60)
        #expect(model.detail == .group("节点选择"))
    }

    /// A group's nodes push inside the groups' flyout, never without it; back (Esc) pops to
    /// the groups, then closes the flyout. The flyout belongs to 规则: switching modes
    /// closes it at either level.
    @Test func aGroupsNodesPushInsideTheGroupsFlyout() {
        let model = MenuBarModel(platform: .mock())
        model.showGroup("节点选择")
        #expect(model.detail == nil)
        model.toggleDetail(.groups, anchor: 60)
        model.showGroup("no such group")
        #expect(model.detail == .groups)
        model.showGroup("节点选择")
        #expect(model.detail == .group("节点选择"))
        #expect(model.goBack())
        #expect(model.detail == .groups)
        #expect(model.goBack())
        #expect(model.detail == nil)
        #expect(!model.goBack())

        model.toggleDetail(.groups, anchor: 60)
        model.showGroup("节点选择")
        model.mode = .global
        #expect(model.detail == nil)
        model.mode = .rule
        model.toggleDetail(.groups, anchor: 60)
        model.mode = .direct
        #expect(model.detail == nil)
    }

    // MARK: Groups

    @Test func mainGroupIsTheOneMostOtherGroupsList() {
        #expect(MenuBarModel(platform: .mock()).mainGroupName == "节点选择")
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        #expect(model.mainGroupName == "🚀 节点选择")

        func group(_ name: String, _ members: [String]) -> ProxyGroup {
            ProxyGroup(name: name, members: members, selected: members.first ?? "DIRECT")
        }
        let tied = [
            group("A", ["DIRECT"]), group("B", ["DIRECT"]), group("C", ["B", "A"]), group("D", ["A", "B"]),
        ]
        #expect(MenuBarModel.mainGroupName(in: tied) == "A")
        #expect(MenuBarModel.mainGroupName(in: [group("Only", ["DIRECT"])]) == "Only")
        #expect(MenuBarModel.mainGroupName(in: []) == nil)
    }

    /// Every group shows, in the subscription's order: nothing is folded away.
    @Test func everyGroupShowsInSubscriptionOrder() {
        let model = MenuBarModel(platform: .mock())
        #expect(
            model.groups.map(\.name) == [
                "节点选择", "🤖 AI 服务", "📺 流媒体", "📲 Telegram", "📱 社交媒体", "🌐 Google 服务", "🎮 游戏平台",
                "🍎 Apple 服务", "🪟 Microsoft 服务", "🛑 广告拦截", "♻️ 自动选择", "🇯🇵 日本自动", "🔯 故障转移",
                "⚖️ 负载均衡", "🔗 中转链路",
            ])
        model.scenario = .manyGroups
        #expect(model.groups.count == 22)
        #expect(model.subscriptions.count == 7)
    }

    /// The benchmark's stress scenario (⌃6) has the sizes it advertises.
    @Test func stressScenarioHasItsAdvertisedSizes() throws {
        let model = MenuBarModel(platform: .mock())
        #expect(model.handleDebugShortcut(digit: 6, modifier: .control))
        #expect(model.scenario == .stress)
        #expect(model.groups.count == 40)
        #expect(model.mainGroupName == MenuBarModel.benchmarkGroupName)
        let main = try #require(model.group(named: MenuBarModel.benchmarkGroupName))
        #expect(model.selectableMembers(of: main).count == 1000)
        #expect(main.members.count(where: ProxyName.isInfoEntry) == PrototypeData.infoEntries.count)
        #expect(model.globalMembers().count == 2000)
        #expect(model.subscriptions.count == 30)
        let types = Set(StressData.nodes.map(\.type))
        #expect(types == ["Shadowsocks", "Vless", "Trojan", "Hysteria2", "Tuic", "AnyTLS", "Vmess"])
        #expect(Set(StressData.nodes.map(\.supportsUDP)) == [true, false])
        let counts = model.memberCounts(of: .group(MenuBarModel.benchmarkGroupName))
        #expect(counts.members == 1000)
        #expect(counts.policies == 0)
    }

    @Test func pickingKeepsTheListOpen() {
        let model = MenuBarModel(platform: .mock())
        model.toggleDetail(.group("🤖 AI 服务"), anchor: 0)
        model.memberQuery = "日本"
        model.select(japan, in: "🤖 AI 服务")
        model.toggleDetail(.subscriptions, anchor: 0)
        model.selectSubscription("机场 B")
        #expect(model.detail == .subscriptions)
    }

    /// Esc closes an open list (the groups, 全局's nodes, the subscriptions or a submenu)
    /// before the panel; from a group's nodes it first goes back to the groups.
    @Test(arguments: [MenuBarModel.Detail.groups, .group("🤖 AI 服务"), .global, .subscriptions, .menu(.core)])
    func escapeClosesTheOpenListFirst(_ detail: MenuBarModel.Detail) {
        let model = MenuBarModel(platform: .mock())
        model.toggleDetail(detail, anchor: 0)
        #expect(model.detail == detail)
        if detail != detail.flyout {
            #expect(model.goBack())
            #expect(model.detail == .groups)
        }
        #expect(model.goBack())
        #expect(model.detail == nil)
        #expect(!model.goBack())
    }

    /// Each action shows in exactly one place: the bottom menu's copy row, the subscription
    /// flyout, or a submenu.
    @Test func everyActionLivesInOnePlace() {
        let model = MenuBarModel(platform: .mock())
        let listed =
            [PanelAction.copyProxyCommand] + PanelAction.subscriptionActions
            + PanelSubmenu.allCases.flatMap { $0.actions(in: model) }
        #expect(listed.count == PanelAction.allCases.count)
        #expect(Set(listed) == Set(PanelAction.allCases))
    }

    /// 内核 shows a provider or fake-ip row only when the running config has something for
    /// it to act on; the rows every config can use always show.
    @Test func theCoreSubmenuOffersOnlyWhatTheConfigUses() {
        let model = MenuBarModel(platform: .mock())
        #expect(
            PanelSubmenu.core.sections(in: model) == [
                [.closeAllConnections, .restartCore],
                [.updateGeoData, .updateRuleProviders, .updateProxyProviders],
                [.clearDNSCache, .clearFakeIPCache],
                [.openLogsFolder],
            ])
        model.scenario = .manyGroups
        #expect(
            PanelSubmenu.core.sections(in: model) == [
                [.closeAllConnections, .restartCore], [.updateGeoData], [.clearDNSCache], [.openLogsFolder],
            ])
    }

    // MARK: Modes

    @Test func globalListsEveryProxyAndHeroShowsMeasuredFactsWithoutRepeatingRow() {
        let model = MenuBarModel(platform: .mock())
        #expect(model.globalSelection == hongKong)
        let members = model.globalMembers()
        #expect(members.count == 26)
        #expect(!members.contains { ProxyName.isInfoEntry($0) })
        #expect(model.globalMembers(matching: "日本").count == 5)

        model.mode = .global
        #expect(
            HeroHeadline.resolve(for: model)
                == .exits(title: "Hong Kong", subtitle: [.text("Exit IP 203.0.113.18")]))

        model.selectGlobal(koreaMisnamed)
        #expect(
            HeroHeadline.resolve(for: model)
                == .exits(title: "Exits in Japan", subtitle: [.text("Exit IP 192.0.2.44")])
        )

        model.selectGlobal(usNative)
        #expect(
            HeroHeadline.resolve(for: model)
                == .exits(
                    title: "Websites see United States",
                    subtitle: [.text("Routed via Singapore · 198.51.100.7")]
                )
        )

        model.selectGlobal(japan)
        #expect(model.mapRoutes.first?.style == .approximate)
        #expect(
            HeroHeadline.resolve(for: model)
                == .exits(title: "Near Japan", subtitle: [.text("Couldn't measure · Guessed from the name")])
        )

        model.selectGlobal("剩余流量：58.14 GB")
        #expect(model.globalSelection == japan)

        model.mode = .direct
        #expect(
            HeroHeadline.resolve(for: model)
                == .exits(title: "Shanghai · China mainland", subtitle: [.text("Exit IP 192.0.2.25")]))
        #expect(model.mapRoutes.isEmpty)

        model.scenario = .manyGroups
        #expect(model.globalMembers().count == 40)
        #expect(model.globalSelection == "🇭🇰【亚洲】香港03丨IEPL【1.5x】")
    }

    /// 直连 reads like 全局: where websites see this Mac's own exit, or the route's name
    /// until that is measured. The mode picker already says 直连, so the subtitle does not.
    @Test func directModeHeadlinesThisMacsExit() {
        let model = MenuBarModel(platform: .mock())
        model.mode = .direct
        #expect(model.directExit?.ip == "192.0.2.25")
        #expect(
            HeroHeadline.resolve(for: model)
                == .exits(title: "Shanghai · China mainland", subtitle: [.text("Exit IP 192.0.2.25")]))

        model.directProbes = [.failed, .failed]
        #expect(model.directExit == nil)
        #expect(HeroHeadline.resolve(for: model) == .exits(title: "Direct"))

        model.directProbes = []
        #expect(HeroHeadline.resolve(for: model) == .exits(title: "Direct"))
    }

    @Test func idleScenarioShowsStandbyRouteWithoutTraffic() throws {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .idle
        #expect(model.isIdle)
        #expect(model.currentTraffic == .zero)
        #expect(model.activeExits.isEmpty)
        #expect(model.mapRoutes.count == 1)
        #expect(model.mapRoutes.first?.style == .standby)
        // The hero names the exit standing ready, with no share: the 0 B/s says it is idle.
        let standby = try #require(model.standbyExit)
        guard case .exits(let title, let share, _, let nodes) = HeroHeadline.resolve(for: model) else {
            Issue.record("idle hero has no exit title")
            return
        }
        #expect(standby == hongKong)
        #expect(title == "Hong Kong")
        #expect(share == nil)
        #expect(nodes == hongKong)
    }

    /// A node flyout belongs to its mode: switching closes it and its search. The
    /// subscription flyout is in every mode and stays.
    @Test func switchingModeClosesANodeFlyout() {
        let model = MenuBarModel(platform: .mock())
        model.toggleDetail(.group("🤖 AI 服务"), anchor: 0)
        model.memberQuery = "日本"
        model.mode = .global
        #expect(model.detail == nil)
        #expect(model.memberQuery.isEmpty)
        model.toggleDetail(.global, anchor: 0)
        model.memberQuery = "日本"
        #expect(model.detail == .global)
        model.mode = .direct
        #expect(model.detail == nil)
        #expect(model.memberQuery.isEmpty)
        model.toggleDetail(.subscriptions, anchor: 0)
        model.mode = .rule
        #expect(model.detail == .subscriptions)
    }

    /// The copy row reads "Copied" for the hold on the injected clock, then closes the panel
    /// once; a second click during the hold neither restarts it nor closes twice.
    @Test func copyConfirmsThenDismissesOnceAfterTheHold() async {
        let clock = MockClock()
        let model = MenuBarModel(platform: .mock(clock: clock))
        var dismissals = 0
        let dismiss = {
            dismissals += 1
            model.panelDidClose()
        }
        #expect(!model.isProxyCommandCopied)
        model.confirmProxyCommandCopied(thenDismiss: dismiss)
        #expect(model.isProxyCommandCopied)
        await clock.waitForSleepers(1)

        clock.advance(by: MenuBarModel.copyConfirmation / 2)
        model.confirmProxyCommandCopied(thenDismiss: dismiss)
        #expect(clock.sleeperCount == 1)
        #expect(model.isProxyCommandCopied)
        #expect(dismissals == 0)

        clock.advance(by: MenuBarModel.copyConfirmation / 2)
        while model.isProxyCommandCopied {
            await Task.yield()
        }
        #expect(dismissals == 1)
        #expect(clock.sleeperCount == 0)
    }

    /// Closing the panel during the hold ends it; nothing fires later.
    @Test func closingThePanelDuringTheCopyHoldCancelsIt() async {
        let clock = MockClock()
        let model = MenuBarModel(platform: .mock(clock: clock))
        var dismissals = 0
        model.confirmProxyCommandCopied { dismissals += 1 }
        await clock.waitForSleepers(1)
        model.panelDidClose()
        #expect(!model.isProxyCommandCopied)
        clock.advance(by: MenuBarModel.copyConfirmation)
        for _ in 0..<10 { await Task.yield() }
        #expect(dismissals == 0)
        #expect(!model.isProxyCommandCopied)
    }

    @Test func streamTicksOnTheInjectedClockAndStopsWhenThePanelCloses() async {
        let clock = MockClock()
        let model = MenuBarModel(platform: .mock(clock: clock))
        let first = model.samples

        // Two sleepers: the stream, and the update the prototype starts with.
        model.panelDidOpen()
        await clock.waitForSleepers(2)
        #expect(model.samples == first)
        clock.advance(by: .seconds(1))
        await clock.waitForSleepers(2)  // Asleep again: the tick has run.
        #expect(model.samples.count == first.count)
        #expect(model.samples.dropLast() == first.dropFirst())
        #expect(model.now == .seconds(1))
        let afterOneTick = model.samples

        // Closing stops the stream; the update goes on.
        model.panelDidClose()
        #expect(clock.sleeperCount == 1)
        #expect(!model.isStreaming)
        clock.advance(by: .seconds(5))
        #expect(model.samples == afterOneTick)
    }

    @Test func stoppedCoreFlattensTraffic() {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .portConflict
        model.tick()
        #expect(model.currentTraffic == .zero)
        #expect(model.samples.last == .zero)
        #expect(model.conflictingPort == 7890)
    }

    @Test func scenariosSwitchWhatThePanelReports() {
        let model = MenuBarModel(platform: .mock())
        #expect(model.availableUpdate == nil)
        model.scenario = .updateAvailable
        #expect(model.availableUpdate == "1.2.0")
        #expect(model.isCoreRunning)
    }

    /// Turning TUN on without an approved helper leaves it off and opens the System
    /// Settings page that approves the helper; nothing waits. Once approved, turning it on
    /// works, and turning it off never needs the page.
    @Test func tunWithoutAnApprovedHelperStaysOffAndOpensItsSettings() {
        let model = MenuBarModel(platform: .mock())
        var opened = 0
        model.openTunApproval = { opened += 1 }
        model.isTunHelperApproved = false
        model.setTun(true)
        #expect(!model.isTunOn)
        #expect(opened == 1)
        model.setTun(true)
        #expect(!model.isTunOn)
        #expect(opened == 2)

        model.isTunHelperApproved = true
        model.setTun(true)
        #expect(model.isTunOn)
        model.isTunHelperApproved = false
        model.setTun(false)
        #expect(!model.isTunOn)
        #expect(opened == 2)
    }

    @Test func debugShortcutsSwitchStyleMaterialAndState() {
        let preferences = MockPreferencesStore()
        let model = MenuBarModel(platform: .mock(preferences: preferences))
        #expect(model.handleDebugShortcut(digit: 1, modifier: .command))
        #expect(preferences[.chartStyle] == .dotMatrix)
        #expect(model.handleDebugShortcut(digit: 5, modifier: .command))
        #expect(model.chartStyle == .flightArc)
        #expect(model.handleDebugShortcut(digit: 2, modifier: .option))
        #expect(preferences[.panelMaterial] == .frosted)
        #expect(model.handleDebugShortcut(digit: 5, modifier: .option))
        #expect(model.material == .system)
        #expect(model.systemMaterial == .windowBackground)
        // Each further ⌥5 steps to the next system material, wrapping past the last.
        #expect(model.handleDebugShortcut(digit: 5, modifier: .option))
        #expect(preferences[.systemPanelMaterial] == .sheet)
        model.systemMaterial = .toolTip
        #expect(model.handleDebugShortcut(digit: 5, modifier: .option))
        #expect(model.systemMaterial == .selection)
        #expect(!model.handleDebugShortcut(digit: 6, modifier: .option))
        #expect(model.handleDebugShortcut(digit: 3, modifier: .control))
        #expect(model.scenario == .portConflict)
        #expect(model.handleDebugShortcut(digit: 5, modifier: .control))
        #expect(model.scenario == .idle)
        #expect(!model.handleDebugShortcut(digit: 7, modifier: .control))
        #expect(!model.handleDebugShortcut(digit: 9, modifier: .control))
    }

    @Test func settingsWritesReachAnOpenPanel() {
        let preferences = MockPreferencesStore()
        let model = MenuBarModel(platform: .mock(preferences: preferences))
        preferences[.chartStyle] = .step
        #expect(model.chartStyle == .step)
        preferences[.heroTextTreatment] = .dimUnderText
        #expect(model.heroTextTreatment == .dimUnderText)
    }

    /// Names are never parsed: only mihomo's built-ins are localized.
    @Test func onlyBuiltInsAreLocalized() {
        for name in [hongKong, usNative, "🇰🇷【亚洲】韩国01三网优化 2x", "🛑 广告拦截", "节点选择"] {
            #expect(ProxyName.string(name) == name)
        }
        #expect(ProxyName.string("DIRECT") == "Direct")
        #expect(ProxyName.string("REJECT") == "Reject")
    }

    @Test func speedsSplitIntoNumberAndUnit() {
        func parts(_ bytesPerSecond: Double) -> [String] {
            let parts = TrafficScale.parts(bytesPerSecond)
            return [parts.number, parts.unit]
        }
        #expect(parts(0) == ["0", "B/s"])
        #expect(parts(999) == ["999", "B/s"])
        #expect(parts(999.6) == ["1.0", "KB/s"])
        #expect(parts(1_000) == ["1.0", "KB/s"])
        #expect(parts(9_949) == ["9.9", "KB/s"])
        #expect(parts(9_999) == ["10", "KB/s"])
        #expect(parts(999_600) == ["1.0", "MB/s"])
        #expect(parts(12_000) == ["12", "KB/s"])
        #expect(parts(1_234_567) == ["1.2", "MB/s"])
        #expect(parts(1_300_000) == ["1.3", "MB/s"])
        #expect(TrafficScale.level(12_000) < TrafficScale.level(1_300_000))
    }
}
