import AppKit
import Platform
import SwiftUI
import Testing

@testable import MenuBarFeature

/// The node flyout's sorting, delay tests and colours, navigation bar, protocols and
/// pinning, in the model and in the flyout itself.
@MainActor
struct NodeFlyoutTests {
    private let ai = "🤖 AI 服务"
    private let streaming = "📺 流媒体"
    private let auto = "♻️ 自动选择"
    private let fallback = "🔯 故障转移"
    private let balanced = "⚖️ 负载均衡"
    private let hongKong = "🇭🇰【亚洲】香港01丨直连"
    private let japan = "🇯🇵【亚洲】日本01丨直连"
    private let usNative = "🇺🇸【北美洲】美国01原生丨直连【2x】"

    private func members(_ model: MenuBarModel, _ name: String) throws -> [String] {
        model.selectableMembers(of: try #require(model.group(named: name)))
    }

    /// Lets the tasks the clock just woke run on the main actor.
    private func wait(until condition: () -> Bool) async {
        for _ in 0..<10_000 where !condition() {
            await Task.yield()
        }
    }

    // MARK: Order

    /// Each click moves on: 默认, 按延迟, 按名称, 默认. The button's words and glyph follow
    /// and name only the order it shows; 按名称 draws its glyph (`systemImage` is nil).
    @Test func theSortButtonCyclesAndNamesTheCurrentOrder() {
        let model = MenuBarModel(platform: .mock())
        #expect(model.nodeOrder == .subscription)
        #expect(model.nodeOrder.systemImage == "arrow.up.arrow.down")
        #expect(model.nodeOrder.stateLabel == "Default order")
        model.cycleNodeOrder()
        #expect(model.nodeOrder == .latency)
        #expect(model.nodeOrder.systemImage == "timer")
        #expect(model.nodeOrder.stateLabel == "Sorted by delay")
        model.cycleNodeOrder()
        #expect(model.nodeOrder == .name)
        #expect(model.nodeOrder.systemImage == nil)
        #expect(model.nodeOrder.stateLabel == "Sorted by name")
        model.cycleNodeOrder()
        #expect(model.nodeOrder == .subscription)
    }

    /// The choice outlives the model, and holds for every group and for 全局.
    @Test func theOrderIsRememberedAndSharedByEveryList() throws {
        let preferences = MockPreferencesStore()
        let first = MenuBarModel(platform: .mock(preferences: preferences))
        first.cycleNodeOrder()
        let second = MenuBarModel(platform: .mock(preferences: preferences))
        #expect(second.nodeOrder == .latency)
        #expect(preferences[.nodeOrder] == .latency)
        // Both a group's list and 全局's put the fastest node first after their policies.
        let group = try #require(second.group(named: auto))
        let groupTop = try #require(second.selectableMembers(of: group).first { !second.isPolicy($0) })
        #expect(second.latency(of: groupTop) == .milliseconds(48))
        let globalTop = try #require(second.globalMembers().first { !second.isPolicy($0) })
        #expect(second.globalLatency(of: globalTop) == .milliseconds(48))
    }

    /// Green under 150 ms, yellow to 300, orange to 600, red beyond and on a
    /// timeout.
    @Test func fourStepDelaysGradeGreenYellowOrangeRed() {
        #expect(Latency.milliseconds(0).tone == .fast)
        #expect(Latency.milliseconds(149).tone == .fast)
        #expect(Latency.milliseconds(150).tone == .fair)
        #expect(Latency.milliseconds(299).tone == .fair)
        #expect(Latency.milliseconds(300).tone == .slow)
        #expect(Latency.milliseconds(599).tone == .slow)
        #expect(Latency.milliseconds(600).tone == .failed)
        #expect(Latency.timeout.tone == .failed)
    }

    /// Fastest first; timeouts after the numbers, untested last; equal rows keep the
    /// subscription's order. The policies stay on top in the subscription's order.
    @Test func latencyOrderPutsTimeoutsThenUntestedLast() throws {
        let model = MenuBarModel(platform: .mock())
        model.cycleNodeOrder()
        // 流媒体 lists 节点选择 (a group, delayed by its pick), DIRECT (no delay), then every node.
        let listed = try members(model, streaming)
        let all = try #require(model.group(named: streaming)).members.filter { !ProxyName.isInfoEntry($0) }
        #expect(Set(listed) == Set(all))
        #expect(Array(listed.prefix(2)) == [PrototypeData.mainGroupName, "DIRECT"])
        let ordered = Array(listed.dropFirst(2))
        #expect(ordered.allSatisfy(model.isNode))
        let latencies = ordered.map { model.latency(of: $0) }
        let numbers = latencies.compactMap { latency -> Int? in
            if case .milliseconds(let value)? = latency { value } else { nil }
        }
        let timeouts = latencies.filter { $0 == .timeout }.count
        let untested = latencies.filter { $0 == nil }.count
        #expect(!numbers.isEmpty && timeouts > 0 && untested > 0)
        #expect(numbers == numbers.sorted())
        #expect(latencies.prefix(numbers.count).allSatisfy { $0 != nil && $0 != .timeout })
        #expect(latencies.dropFirst(numbers.count).prefix(timeouts).allSatisfy { $0 == .timeout })
        #expect(latencies.suffix(untested).allSatisfy { $0 == nil })
        // Back to the subscription's order.
        model.cycleNodeOrder()
        model.cycleNodeOrder()
        #expect(try members(model, streaming) == all)
    }

    /// A policy whose delay falls between two nodes' delays still stays above every node:
    /// 节点选择 follows a node of 86 ms, between 48 ms and 4 s nodes, yet leads 按延迟 too.
    @Test func aPolicyWithADelayStaysOnTopUnderDelayOrder() throws {
        let model = MenuBarModel(platform: .mock())
        model.cycleNodeOrder()
        let policyDelay = try #require(model.latency(of: PrototypeData.mainGroupName))
        guard case .milliseconds(let policyValue) = policyDelay else {
            Issue.record("节点选择 should have a measured delay")
            return
        }
        let listed = try members(model, streaming)
        let nodeDelays = listed.filter(model.isNode).compactMap { name -> Int? in
            if case .milliseconds(let value)? = model.latency(of: name) { value } else { nil }
        }
        #expect(nodeDelays.contains { $0 < policyValue } && nodeDelays.contains { $0 > policyValue })
        #expect(listed.first == PrototypeData.mainGroupName)
        #expect(model.policyCount(in: listed) == 2)
        // In the open list the divider sits under the two policies.
        model.toggleDetail(.group(streaming), anchor: 0)
        #expect(DetailList.dividerAt(of: .group(streaming), in: model) == 2)
    }

    /// The divider shows only when both parts have rows: not when a search leaves only
    /// policies or only nodes, nor in a group of nodes alone.
    @Test func theDividerShowsOnlyBetweenTwoNonEmptyParts() throws {
        let model = MenuBarModel(platform: .mock())
        let detail = MenuBarModel.Detail.group(streaming)
        model.toggleDetail(detail, anchor: 0)
        #expect(DetailList.dividerAt(of: detail, in: model) == 2)
        model.memberQuery = "DIRECT"
        #expect(model.listedMembers(of: detail) == ["DIRECT"])
        #expect(DetailList.dividerAt(of: detail, in: model) == nil)
        model.memberQuery = "日本"
        #expect(model.listedMembers(of: detail).allSatisfy(model.isNode))
        #expect(DetailList.dividerAt(of: detail, in: model) == nil)
        model.toggleDetail(.group(auto), anchor: 0)
        #expect(model.memberCounts(of: .group(auto)).policies == 0)
        #expect(DetailList.dividerAt(of: .group(auto), in: model) == nil)
    }

    /// The divider takes no room: the list is as tall with it as without, every row one
    /// height, so a capped list always ends on a whole row.
    @Test func theDividerTakesNoRoom() {
        let model = MenuBarModel(platform: .mock())
        let detail = MenuBarModel.Detail.group(streaming)
        model.toggleDetail(detail, anchor: 0)
        #expect(DetailList.dividerAt(of: detail, in: model) == 2)
        let chrome =
            DetailList.topPadding + NodeListHeader.height + DetailList.headerSpacing + MemberSearchField.height
            + DetailList.dividerSpacing + 1 + DetailList.dividerSpacing + DetailList.bottomPadding
        let count = CGFloat(model.listedMembers(of: detail).count)
        #expect(
            DetailList.shownHeight(of: detail, in: model, cappedAt: .infinity) == chrome + count * NodeRows.rowHeight)
        #expect(DetailList.height(of: detail, in: model) == chrome + count * NodeRows.rowHeight)
        model.memberQuery = "日本"
        let matches = CGFloat(model.listedMembers(of: detail).count)
        #expect(
            DetailList.shownHeight(of: detail, in: model, cappedAt: .infinity) == chrome + matches * NodeRows.rowHeight)
    }

    /// Names compare the way Finder does: 2 before 10.
    @Test func nameOrderUsesTheLocalizedStandardCompare() {
        #expect(NodeOrder.name.sorted(["B10", "B2", "A1", "b3"], latency: { _ in nil }) == ["A1", "B2", "b3", "B10"])
    }

    // MARK: Delay tests

    /// A run marks every node in the list as testing at once and the button as busy; results
    /// come in one by one; under 按延迟 the rows hold their places until the last result,
    /// then settle.
    @Test func testAllFillsInResultsAndSortsOnlyAtTheEnd() async throws {
        let clock = MockClock()
        let model = MenuBarModel(platform: .mock(clock: clock))
        model.cycleNodeOrder()
        let group = try #require(model.group(named: ai))
        let list = try members(model, ai)
        let nodes = list.filter(model.isNode)
        #expect(nodes.count == 26 && list.count == 27)
        let before = Dictionary(uniqueKeysWithValues: nodes.map { ($0, model.latency(of: $0)) })

        model.testAll(in: .group(ai))
        await clock.waitForSleepers(1)
        #expect(model.isTestingAll)
        #expect(nodes.allSatisfy(model.isTesting))
        #expect(!model.isTesting(group.members[0]), "a group is not a node")
        #expect(try members(model, ai) == list)

        // The first node's result lands alone, 300 ms in.
        clock.advance(by: .milliseconds(300))
        await wait { model.testingNodes.count == nodes.count - 1 }
        #expect(model.testingNodes.count == nodes.count - 1)
        #expect(model.isTestingAll)

        // Every node that answers is in by one second; the ones that time out are not.
        clock.advance(by: .milliseconds(700))
        let silent = nodes.filter { PrototypeData.nodes[$0]?.latency == .timeout }
        await wait { model.testingNodes.count == silent.count }
        #expect(!silent.isEmpty && model.testingNodes == Set(silent))
        #expect(model.isTestingAll)
        let changed = nodes.filter { model.latency(of: $0) != before[$0] }
        #expect(changed.count > 10)
        // Results are in, and the rows still stand where they stood.
        #expect(try members(model, ai) == list)
        let subscriptionOrder = group.members.filter { !ProxyName.isInfoEntry($0) }
        let live =
            subscriptionOrder.filter(model.isPolicy)
            + NodeOrder.latency.sorted(subscriptionOrder.filter { !model.isPolicy($0) }) { model.latency(of: $0) }
        #expect(live != list, "the new delays would move rows: the test has to hold them")

        clock.advance(by: PrototypeData.testTimeout)
        await wait { !model.isTestingAll }
        #expect(!model.isTestingAll && model.testingNodes.isEmpty)
        #expect(try members(model, ai) == live)
        // A node that never answered still has not.
        #expect(silent.allSatisfy { model.latency(of: $0) == .timeout })
    }

    /// The test button tests what the list shows: during a search only the matching nodes,
    /// and it is disabled, so a click does nothing, while the list shows no node to test.
    @Test func testAllTestsOnlyTheNodesTheSearchShows() async throws {
        let clock = MockClock()
        let model = MenuBarModel(platform: .mock(clock: clock))
        let detail = MenuBarModel.Detail.group(ai)
        model.toggleDetail(detail, anchor: 0)
        model.memberQuery = "日本"
        let matches = model.listedMembers(of: detail).filter(model.isNode)
        #expect(matches.count > 1 && matches.count < 26)
        #expect(model.listedNodeCount(of: detail) == matches.count)
        model.testAll(in: detail)
        #expect(model.testingNodes == Set(matches))
        await clock.waitForSleepers(1)
        clock.advance(by: PrototypeData.testTimeout)
        await wait { !model.isTestingAll }
        #expect(!model.isTestingAll && model.testingNodes.isEmpty)

        // Nothing matches; then in 流媒体 only DIRECT does: nothing to test either way.
        for (detail, query) in [(detail, "火星"), (.group(streaming), "DIRECT")] {
            if model.detail != detail { model.toggleDetail(detail, anchor: 0) }
            model.memberQuery = query
            #expect(model.listedMembers(of: detail).count == (query == "DIRECT" ? 1 : 0))
            #expect(model.listedNodeCount(of: detail) == 0, "\(query)")
            let flyout = FlyoutHarness(model: model, detail: detail, maxHeight: TestScreen.thirteenInch.cap)
            flyout.click(at: CGPoint(x: Self.testAllButtonCenter, y: Self.navigationBarCenter))
            #expect(!model.isTestingAll && model.testingNodes.isEmpty, "\(query)")
        }
    }

    /// The row's bolt tests that node alone, and does not pick it.
    @Test func testingARowTestsOnlyThatNodeAndDoesNotSelectIt() async throws {
        let clock = MockClock()
        let model = MenuBarModel(platform: .mock(clock: clock))
        let before = model.nodeLatencies
        let group = try #require(model.group(named: ai))
        #expect(group.selected == usNative)
        model.testNode(japan)
        await clock.waitForSleepers(1)
        #expect(model.testingNodes == [japan])
        #expect(!model.isTestingAll)
        clock.advance(by: .seconds(1))
        await wait { model.testingNodes.isEmpty }
        let outcome = PrototypeData.testOutcome(of: japan, round: 0)
        #expect(model.latency(of: japan) == outcome)
        #expect(model.nodeLatencies.filter { $0.key != japan } == before.filter { $0.key != japan })
        #expect(model.group(named: ai)?.selected == usNative)
    }

    /// In the flyout: a hovered row shows the bolt in its delay column; a click on it
    /// tests that node and leaves the pick where it was, while a click elsewhere on the row
    /// still picks.
    @Test func theHoveredRowsGaugeTestsWithoutPicking() throws {
        let model = MenuBarModel(platform: .mock())
        let detail = MenuBarModel.Detail.group(ai)
        model.toggleDetail(detail, anchor: 0)
        model.memberQuery = "日本01"
        let flyout = FlyoutHarness(
            model: model, detail: detail, maxHeight: TestScreen.thirteenInch.cap, hovering: japan)
        let row = Self.rowTop(0)
        flyout.click(at: CGPoint(x: Self.delayColumnCenter, y: row + Self.rowCenter))
        #expect(model.isTesting(japan))
        #expect(model.group(named: ai)?.selected == usNative)
        // The same row, off the bolt, picks it.
        flyout.click(at: CGPoint(x: 120, y: row + Self.rowCenter))
        #expect(model.group(named: ai)?.selected == japan)
    }

    /// The flyout's rows are worked out once per change of their inputs (`listedMembers`),
    /// yet always match a fresh computation: after a search, a new order, a new pick, and
    /// test results, which reorder 按延迟 only once the last one is in.
    @Test func theListedRowsFollowEveryInput() async throws {
        let clock = MockClock()
        let model = MenuBarModel(platform: .mock(clock: clock))
        let detail = MenuBarModel.Detail.group(streaming)
        func fresh() throws -> [String] {
            model.selectableMembers(of: try #require(model.group(named: streaming)), matching: model.memberQuery)
        }
        let byDefault = model.listedMembers(of: detail)
        #expect(byDefault == (try fresh()))
        model.memberQuery = "日本"
        #expect(model.listedMembers(of: detail) == (try fresh()))
        #expect(model.listedMembers(of: detail).count < byDefault.count)
        model.memberQuery = ""
        model.cycleNodeOrder()
        let byDelay = model.listedMembers(of: detail)
        #expect(byDelay == (try fresh()))
        #expect(byDelay != byDefault)
        // 节点选择 is a member whose delay is its pick's.
        model.select(usNative, in: PrototypeData.mainGroupName)
        #expect(model.listedMembers(of: detail) == (try fresh()))
        let beforeTests = model.listedMembers(of: detail)

        model.testAll(in: detail)
        let tests = model.testingNodes.count
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(300))
        await wait { model.testingNodes.count < tests }
        try #require(model.isTestingAll)
        // Results are landing, but rows keep their places until the last one is in.
        #expect(model.listedMembers(of: detail) == beforeTests)
        clock.advance(by: PrototypeData.testTimeout)
        await wait { !model.isTestingAll }
        #expect(model.listedMembers(of: detail) == (try fresh()))
        #expect(model.listedMembers(of: .global) == model.globalMembers())
    }

    // MARK: Header

    /// The navigation bar sits level with the clicked row: ‹, the group's name and kind,
    /// then the sort and test buttons at the trailing gutter. The search field spans the
    /// row below it, gutter to gutter.
    @Test func theNavigationBarHoldsBothButtonsAndTheSearchFieldSpansTheRowBelow() throws {
        let model = MenuBarModel(platform: .mock())
        let detail = MenuBarModel.Detail.group(ai)
        model.toggleDetail(detail, anchor: 0)
        let flyout = FlyoutHarness(model: model, detail: detail, maxHeight: TestScreen.thirteenInch.cap)
        let field = try #require(flyout.searchFieldFrame)
        #expect(abs(field.minY - Self.searchTop) <= 0.5)
        #expect(field.height == MemberSearchField.height)
        // The text field sits inside the capsule, past its glass and before its trailing room.
        #expect(field.minX > PanelMetrics.gutter && field.minX < PanelMetrics.gutter + 30)
        #expect(field.maxX > PanelMetrics.flyoutWidth - PanelMetrics.gutter - 20)
        flyout.click(at: CGPoint(x: Self.sortButtonCenter, y: Self.navigationBarCenter))
        #expect(model.nodeOrder == .latency)
        #expect(!model.isTestingAll)
        flyout.click(at: CGPoint(x: Self.testAllButtonCenter, y: Self.navigationBarCenter))
        #expect(model.isTestingAll)
    }

    /// The search field says how many rows it searches: the list's members, policies too.
    @Test func theSearchFieldCountsTheListsMembers() {
        let model = MenuBarModel(platform: .mock())
        #expect(model.memberCounts(of: .group(ai)).members == 27)
        #expect(model.memberCounts(of: .group(ai)).policies == 1)
        // 全局 lists every node.
        #expect(model.memberCounts(of: .global).members == model.globalMembers().count)
        #expect(model.memberCounts(of: .global).policies == 0)
        #expect(model.memberCounts(of: .subscriptions).members == 0)
    }

    /// The header is above the list, not in it: a scrolled list never moves it, and the
    /// list runs to the flyout's bottom, with no footer.
    @Test func theHeaderStaysWhileTheListScrolls() throws {
        let model = MenuBarModel(platform: .mock())
        let detail = MenuBarModel.Detail.group(ai)
        model.toggleDetail(detail, anchor: 0)
        // A short screen's cap.
        let cap: CGFloat = 400
        let flyout = FlyoutHarness(model: model, detail: detail, maxHeight: cap)
        // The cap cuts into the list, which then shows whole rows only.
        let height = DetailList.height(of: detail, in: model, cappedAt: cap)
        #expect(height < cap)
        #expect(cap - height < NodeRows.rowHeight)
        let scroll = try #require(flyout.scrollViews.first)
        let document = try #require(scroll.documentView)
        #expect(document.frame.height > scroll.contentView.bounds.height + 200, "the list scrolls")
        let listBefore = flyout.frame(of: scroll)
        let divider = Self.searchTop + MemberSearchField.height + DetailList.dividerSpacing + 1
        #expect(abs(listBefore.minY - divider) <= 0.5)
        #expect(abs(listBefore.maxY - height) <= 0.5)
        for offset in [0, document.frame.height] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, offset - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
            flyout.settle()
            #expect(flyout.frame(of: scroll) == listBefore)
        }
        #expect(flyout.reports.allSatisfy { $0 == height })
    }

    // MARK: Rows

    /// A node's protocol (its row's tooltip shows it) is its type as mihomo reports it,
    /// then UDP when it relays it; a member that is a group shows how it picks; DIRECT says
    /// nothing more.
    @Test func theProtocolComesFromTheData() throws {
        let model = MenuBarModel(platform: .mock())
        #expect(model.caption(of: "🇸🇬 【亚洲】新加坡01丨Vless") == .node(type: "Vless", supportsUDP: true))
        #expect(model.caption(of: "🇸🇬 【亚洲】新加坡02丨Vless") == .node(type: "Vless", supportsUDP: false))
        #expect(model.caption(of: "🇸🇬【亚洲】新加坡04丨直连") == .node(type: "Hysteria2", supportsUDP: true))
        // The name never decides: 香港03 is Trojan, 圣何塞04 Trojan without UDP.
        #expect(model.caption(of: "🇭🇰【亚洲】香港03丨IEPL【1.5x】") == .node(type: "Trojan", supportsUDP: true))
        #expect(model.caption(of: PrototypeData.mainGroupName) == .group(.select))
        #expect(model.caption(of: auto) == .group(.urlTest))
        #expect(model.caption(of: "DIRECT") == .none)
        #expect(
            Set(PrototypeData.nodeList.map(\.type)).isSuperset(of: ["Vless", "Shadowsocks", "Trojan", "Hysteria2"]))
        #expect(
            PrototypeData.nodeList.contains { !$0.supportsUDP } && PrototypeData.nodeList.contains(where: \.supportsUDP)
        )
    }

    // MARK: Automatic groups

    /// url-test and fallback mark what they use now; load-balance has no single node.
    @Test func automaticGroupsMarkTheirCurrentNodeAndLoadBalanceNone() throws {
        let model = MenuBarModel(platform: .mock())
        let fastest = "🇭🇰【亚洲】香港03丨IEPL【1.5x】"
        #expect(model.group(named: auto)?.selected == fastest)
        #expect(model.group(named: fallback)?.selected == japan)
        #expect(model.group(named: balanced)?.selected == nil)
        #expect(model.pick(of: balanced).path.isEmpty)
        #expect(GroupSummary(model: model, group: try #require(model.group(named: balanced))).latency == nil)
    }

    /// Mihomo takes a pick on url-test and fallback groups (`PUT /proxies/{name}` fixes the
    /// node, `DELETE` clears it): a click pins, and a click on the pinned node unpins.
    @Test func clickingPinsAndClickingAgainUnpins() throws {
        let model = MenuBarModel(platform: .mock())
        let fastest = "🇭🇰【亚洲】香港03丨IEPL【1.5x】"
        model.select(japan, in: auto)
        var group = try #require(model.group(named: auto))
        #expect(group.pinned == japan && group.selected == japan)
        model.select(usNative, in: auto)
        group = try #require(model.group(named: auto))
        #expect(group.pinned == usNative && group.selected == usNative)
        model.select(usNative, in: auto)
        group = try #require(model.group(named: auto))
        #expect(group.pinned == nil && group.selected == fastest)

        // Fallback goes back to the first node that answers.
        model.select(hongKong, in: fallback)  // not a member: refused
        #expect(model.group(named: fallback)?.pinned == nil)
        let second = "🇯🇵【亚洲】日本02丨直连"
        model.select(second, in: fallback)
        #expect(model.group(named: fallback)?.selected == second)
        model.select(second, in: fallback)
        #expect(model.group(named: fallback)?.pinned == nil && model.group(named: fallback)?.selected == japan)
    }

    /// A fixed url-test or fallback group's navigation bar leads its actions with the pin
    /// (恢复自动); a click on it unfixes the group and the pin goes. No other group, and no
    /// unfixed one, shows it.
    @Test func thePinResumesAutomaticSelection() throws {
        let model = MenuBarModel(platform: .mock())
        model.select(japan, in: auto)
        #expect(NodeListHeader.fixedGroup(of: .group(auto), in: model) == auto)
        #expect(NodeListHeader.fixedGroup(of: .group(fallback), in: model) == nil)
        model.select(japan, in: fallback)
        #expect(NodeListHeader.fixedGroup(of: .group(fallback), in: model) == fallback)
        model.select(hongKong, in: ai)
        #expect(NodeListHeader.fixedGroup(of: .group(ai), in: model) == nil)
        #expect(NodeListHeader.fixedGroup(of: .group(balanced), in: model) == nil)
        #expect(NodeListHeader.fixedGroup(of: .global, in: model) == nil)

        let detail = MenuBarModel.Detail.group(auto)
        model.toggleDetail(detail, anchor: 0)
        let flyout = FlyoutHarness(model: model, detail: detail, maxHeight: TestScreen.thirteenInch.cap)
        let pin = CGPoint(x: Self.sortButtonCenter - RowActionButton.size - 4, y: Self.navigationBarCenter)
        flyout.click(at: pin)
        let group = try #require(model.group(named: auto))
        #expect(group.pinned == nil && group.selected == "🇭🇰【亚洲】香港03丨IEPL【1.5x】")
        #expect(NodeListHeader.fixedGroup(of: detail, in: model) == nil)
        // Unpinning an unfixed group changes nothing.
        model.unpin(auto)
        #expect(model.group(named: auto)?.pinned == nil && model.detail == detail)
    }

    /// The fixed group's navigation bar keeps its pin, sort and test buttons whole however
    /// little room the title has: the name gives way. At 200pt the name has room for
    /// barely an ellipsis, yet the trailing actions draw the same pixels.
    @Test func aLongGroupNameTruncatesBeforeTheActions() throws {
        let model = MenuBarModel(platform: .mock())
        model.select(japan, in: auto)
        func header(width: CGFloat) -> some View {
            NodeListHeader(model: model, detail: .group(auto), canTestAll: true, memberCount: 12)
                .frame(width: width, height: NodeListHeader.height)
                .background(Color.white)
                .environment(\.colorScheme, .light)
        }
        let wide = PanelMetrics.flyoutWidth
        let narrow: CGFloat = 200
        let actions = 3 * RowActionButton.size + 2 * 4 + PanelMetrics.gutter - RowActionButton.outset
        let full = try bitmap(header(width: wide), size: CGSize(width: wide, height: NodeListHeader.height))
        let squeezed = try bitmap(header(width: narrow), size: CGSize(width: narrow, height: NodeListHeader.height))
        let fullRegion = CGRect(x: wide - actions, y: 0, width: actions, height: NodeListHeader.height)
        let squeezedRegion = CGRect(x: narrow - actions, y: 0, width: actions, height: NodeListHeader.height)
        #expect(pixels(full, in: fullRegion) == pixels(squeezed, in: squeezedRegion))
        // The title is still drawn in what is left, after the back button.
        let title = CGRect(
            x: PanelMetrics.gutter + RowActionButton.size, y: 0, width: 20, height: NodeListHeader.height)
        #expect(Set(pixels(squeezed, in: title)).count > 1)
    }

    /// Load-balance takes no pick: a click does nothing, and the row's hover shows only
    /// the bolt.
    @Test func loadBalanceRowsAreNotClickableButCanBeTested() throws {
        let model = MenuBarModel(platform: .mock())
        model.select(hongKong, in: balanced)
        #expect(model.group(named: balanced)?.pinned == nil && model.group(named: balanced)?.selected == nil)

        let detail = MenuBarModel.Detail.group(balanced)
        model.toggleDetail(detail, anchor: 0)
        let flyout = FlyoutHarness(
            model: model, detail: detail, maxHeight: TestScreen.thirteenInch.cap, hovering: hongKong)
        flyout.click(at: CGPoint(x: 120, y: Self.rowTop(0) + Self.rowCenter))
        #expect(model.group(named: balanced)?.selected == nil)
        #expect(!model.isTesting(hongKong))
        flyout.click(at: CGPoint(x: Self.delayColumnCenter, y: Self.rowTop(0) + Self.rowCenter))
        #expect(model.isTesting(hongKong))
        #expect(model.group(named: balanced)?.selected == nil)
    }

    /// Testing a url-test group leaves a pin where it is: the prototype tests node by node
    /// (mihomo's `GET /group/{name}/delay` would clear it).
    @Test func aTestKeepsThePin() async throws {
        let clock = MockClock()
        let model = MenuBarModel(platform: .mock(clock: clock))
        model.select(japan, in: auto)
        model.testAll(in: .group(auto))
        await clock.waitForSleepers(1)
        clock.advance(by: PrototypeData.testTimeout)
        await wait { !model.isTestingAll }
        #expect(model.group(named: auto)?.pinned == japan)
    }

    // MARK: Geometry

    /// The bolt on a hovered row: at the end of the delay, at the trailing gutter.
    private static var delayColumnCenter: CGFloat {
        PanelMetrics.flyoutWidth - PanelMetrics.gutter + RowActionButton.outset - RowActionButton.size / 2
    }

    /// The navigation bar's buttons end where the rows' status areas end, at the trailing
    /// gutter.
    private static var testAllButtonCenter: CGFloat {
        PanelMetrics.flyoutWidth - PanelMetrics.gutter + RowActionButton.outset - RowActionButton.size / 2
    }

    private static var sortButtonCenter: CGFloat { testAllButtonCenter - RowActionButton.size - 4 }

    private static var navigationBarCenter: CGFloat { DetailList.firstRowTop + NodeListHeader.height / 2 }

    /// Where the search field starts: under the navigation bar.
    // MARK: Group rows

    /// Each group row says its state: the pick verbatim with its delay, 跟随 a group or a
    /// built-in without one, a fixed pick with Fixed, a relay's path with its total;
    /// load-balance has none.
    @Test func groupRowsSummariseEveryKind() throws {
        let model = MenuBarModel(platform: .mock())
        func summary(_ name: String) throws -> GroupSummary {
            GroupSummary(model: model, group: try #require(model.group(named: name)))
        }
        let main = try summary(PrototypeData.mainGroupName)
        #expect(main.kind == .select)
        #expect(main.state == .pick(hongKong) && main.latency == .milliseconds(86) && !main.isFixed)
        let following = try summary(streaming)
        #expect(following.state == .follows(PrototypeData.mainGroupName) && following.latency == nil)
        let direct = try summary("🎮 游戏平台")
        #expect(direct.state == .pick("DIRECT") && direct.latency == nil)
        let fixed = try summary(PrototypeData.pinnedGroupName)
        #expect(fixed.kind == .urlTest && fixed.isFixed)
        #expect(fixed.state == .pick(PrototypeData.pinnedNodeName) && fixed.latency == .milliseconds(71))
        let automatic = try summary(auto)
        #expect(!automatic.isFixed && automatic.state == .pick("🇭🇰【亚洲】香港03丨IEPL【1.5x】"))
        let fallbackRow = try summary(fallback)
        #expect(fallbackRow.kind == .fallback && fallbackRow.state == .pick(japan))
        let balancedRow = try summary(balanced)
        #expect(balancedRow.kind == .loadBalance && balancedRow.state == nil && balancedRow.latency == nil)
        let relay = try summary(PrototypeData.relayGroupName)
        #expect(relay.state == .path("🇭🇰【亚洲】香港03丨IEPL【1.5x】 → \(usNative)"))
        #expect(relay.latency == .milliseconds(48 + 212))
        // Fixed shows on the fixed group's row only.
        let fixedRows = try model.groups.filter { try summary($0.name).isFixed }.map(\.name)
        #expect(fixedRows == [PrototypeData.pinnedGroupName])
        // Every kind is in the prototype, and one group lists fewer than the search's default.
        #expect(Set(model.groups.map(\.kind)) == [.select, .urlTest, .fallback, .loadBalance, .relay])
        #expect(model.groups.contains { model.memberCounts(of: .group($0.name)).members < 10 })
    }

    /// A relay with an untested hop has no total delay.
    @Test func aRelayWithAnUntestedHopHasNoDelay() {
        let model = MenuBarModel(platform: .mock())
        let relay = ProxyGroup(
            name: "Relay", kind: .relay, members: [hongKong, "🇯🇵【亚洲】日本03丨测试"], selected: nil)
        #expect(GroupSummary(model: model, group: relay).latency == nil)
    }

    /// Every group row is one line: the groups' flyout is as tall as its rows, and a cap
    /// keeps whole rows.
    @Test func groupRowsAreOneLineAndCapsKeepWholeRows() {
        let model = MenuBarModel(platform: .mock())
        let row = PanelMetrics.rowHeight
        let full = DetailList.height(of: .groups, in: model)
        #expect(full == DetailList.topPadding + CGFloat(model.groups.count) * row + DetailList.bottomPadding)
        for cap in stride(from: CGFloat(120), to: full, by: 7) {
            let capped = DetailList.height(of: .groups, in: model, cappedAt: cap)
            #expect(capped <= cap)
            let rows = (capped - DetailList.topPadding) / row
            #expect(rows == rows.rounded(), "cap \(cap) cuts a row: \(capped)")
            #expect(capped + row > cap, "cap \(cap): another row fits")
        }
    }

    // MARK: Search threshold

    /// A list with fewer members than the setting shows no search field; at the setting it
    /// shows one; 0 always shows it. 全局 follows the same rule.
    @Test func searchHidesBelowTheThreshold() {
        let model = MenuBarModel(platform: .mock())
        #expect(model.searchHiddenBelow == 10)
        #expect(model.memberCounts(of: .group(fallback)).members == 6)
        #expect(!model.showsSearch(in: .group(fallback)))
        #expect(model.showsSearch(in: .group(ai)))
        #expect(model.showsSearch(in: .global))
        model.searchHiddenBelow = 6
        #expect(model.showsSearch(in: .group(fallback)))
        model.searchHiddenBelow = 7
        #expect(!model.showsSearch(in: .group(fallback)))
        model.searchHiddenBelow = 0
        #expect(model.showsSearch(in: .group(fallback)))
        model.searchHiddenBelow = model.memberCounts(of: .global).members + 1
        #expect(!model.showsSearch(in: .global))
        model.searchHiddenBelow = 500
        #expect(model.searchHiddenBelow == MenuBarModel.searchHiddenBelowRange.upperBound)
        #expect(!model.showsSearch(in: .groups))
    }

    /// Without a search field the header is shorter by the field and its spacing and the
    /// count moves into the navigation bar's dim part; with one, only the field says it.
    @Test func theCountShowsOnceWithOrWithoutSearch() throws {
        let model = MenuBarModel(platform: .mock())
        let small = MenuBarModel.Detail.group(fallback)
        let withoutSearch = DetailList.height(of: small, in: model)
        model.searchHiddenBelow = 0
        let withSearch = DetailList.height(of: small, in: model)
        #expect(withSearch - withoutSearch == DetailList.headerSpacing + MemberSearchField.height)
        #expect(NodeListHeader.kindLabel(.fallback, memberCount: nil) == "Fallback")
        #expect(NodeListHeader.kindLabel(.fallback, memberCount: 6) == "Fallback · 6")
        #expect(NodeListHeader.kindLabel(.urlTest, memberCount: 6) == "URLTest · 6")

        model.searchHiddenBelow = 10
        model.toggleDetail(small, anchor: 0)
        let hidden = FlyoutHarness(model: model, detail: small, maxHeight: TestScreen.thirteenInch.cap)
        #expect(hidden.searchFieldFrame == nil)
        #expect(hidden.reports.last == withoutSearch)
        #expect(DetailList.navigationBarCount(of: small, in: model) == 6)
        model.searchHiddenBelow = 0
        let shown = FlyoutHarness(model: model, detail: small, maxHeight: TestScreen.thirteenInch.cap)
        #expect(shown.searchFieldFrame != nil)
        #expect(DetailList.navigationBarCount(of: small, in: model) == nil)
        #expect(DetailList.navigationBarCount(of: .group(ai), in: model) == nil)
    }

    /// 全局's header is one row, with or without the search field, and says no title:
    /// the field shares the row with the sort and test buttons. A group's stays two rows.
    @Test func globalHeaderIsOneRow() {
        let model = MenuBarModel(platform: .mock())
        let rows = CGFloat(model.listedMembers(of: .global).count) * NodeRows.rowHeight
        let chrome =
            DetailList.topPadding + NodeListHeader.height + DetailList.dividerSpacing + 1
            + DetailList.dividerSpacing + DetailList.bottomPadding
        #expect(model.showsSearch(in: .global))
        #expect(DetailList.height(of: .global, in: model) == chrome + rows)
        #expect(DetailList.navigationBarCount(of: .global, in: model) == nil)
        model.searchHiddenBelow = model.memberCounts(of: .global).members + 1
        #expect(!model.showsSearch(in: .global))
        #expect(DetailList.height(of: .global, in: model) == chrome + rows)
        #expect(DetailList.navigationBarCount(of: .global, in: model) == nil)
        // A group's header with search is still two rows.
        model.searchHiddenBelow = 0
        let group = MenuBarModel.Detail.group(fallback)
        #expect(
            DetailList.height(of: group, in: model)
                == chrome + DetailList.headerSpacing + MemberSearchField.height
                + CGFloat(model.listedMembers(of: group).count) * NodeRows.rowHeight)
    }

    private static var searchTop: CGFloat {
        DetailList.firstRowTop + NodeListHeader.height + DetailList.headerSpacing
    }

    /// A row's top in a list with no divider (only nodes, or only policies).
    private static func rowTop(_ index: Int) -> CGFloat {
        searchTop + MemberSearchField.height + DetailList.dividerSpacing + 1 + DetailList.dividerSpacing
            + CGFloat(index) * NodeRows.rowHeight
    }

    /// Where a node row's name and status area sit: halfway down its one line.
    private static var rowCenter: CGFloat { NodeRows.rowHeight / 2 }

    private func bitmap(_ view: some View, size: CGSize) throws -> NSBitmapImageRep {
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return bitmap
    }

    /// The RGBA bytes in `rect` (points, top-left origin), row by row.
    private func pixels(_ bitmap: NSBitmapImageRep, in rect: CGRect) -> [UInt8] {
        guard let data = bitmap.bitmapData else { return [] }
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        var bytes: [UInt8] = []
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                let offset = y * bitmap.bytesPerRow + x * bitmap.samplesPerPixel
                bytes.append(contentsOf: (0..<bitmap.samplesPerPixel).map { data[offset + $0] })
            }
        }
        return bytes
    }
}
