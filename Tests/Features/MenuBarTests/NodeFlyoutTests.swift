import AppKit
import Platform
import SwiftUI
import Testing

@testable import MenuBarFeature

/// The node flyout's sorting, delay tests, footer, second lines and pinning, in the model
/// and in the flyout itself.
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
        // Both a group's list and 全局's put the fastest first.
        let group = try #require(second.group(named: auto))
        let groupTop = try #require(second.selectableMembers(of: group).first)
        #expect(second.latency(of: groupTop) == .milliseconds(48))
        let globalTop = try #require(second.globalMembers().first)
        #expect(second.globalLatency(of: globalTop) == .milliseconds(48))
    }

    /// Fastest first; timeouts after the numbers, untested last; equal rows keep the
    /// subscription's order.
    @Test func delaysReadFastUnder300SlowAboveAndRedWhenTheyFail() {
        #expect(Latency.milliseconds(0).tone == .fast)
        #expect(Latency.milliseconds(299).tone == .fast)
        #expect(Latency.milliseconds(300).tone == .slow)
        #expect(Latency.milliseconds(4_000).tone == .slow)
        #expect(Latency.timeout.tone == .failed)
    }

    @Test func latencyOrderPutsTimeoutsThenUntestedLast() throws {
        let model = MenuBarModel(platform: .mock())
        model.cycleNodeOrder()
        // 流媒体 lists 节点选择 (a group, delayed by its pick), DIRECT (no delay) and every node.
        let ordered = try members(model, streaming)
        let all = try #require(model.group(named: streaming)).members.filter { !ProxyName.isInfoEntry($0) }
        #expect(Set(ordered) == Set(all))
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
        #expect(ordered.last == "DIRECT" || ordered.suffix(untested).contains("DIRECT"))
        // Back to the subscription's order.
        model.cycleNodeOrder()
        model.cycleNodeOrder()
        #expect(try members(model, streaming) == all)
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
        let live = NodeOrder.latency.sorted(subscriptionOrder) { model.latency(of: $0) }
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
            flyout.click(
                at: CGPoint(x: Self.testAllButtonCenter, y: DetailList.firstRowTop + MemberSearchField.height / 2))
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
        flyout.click(at: CGPoint(x: 120, y: row + Self.firstLineCenter))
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

    // MARK: Top row

    /// The search field fills the row, level with the clicked row, and the two buttons sit
    /// at its end in the same row: the sort button cycles, the test button runs a test.
    @Test func theTopRowHoldsTheSearchFieldAndBothButtons() throws {
        let model = MenuBarModel(platform: .mock())
        let detail = MenuBarModel.Detail.group(ai)
        model.toggleDetail(detail, anchor: 0)
        let flyout = FlyoutHarness(model: model, detail: detail, maxHeight: TestScreen.thirteenInch.cap)
        let field = try #require(flyout.searchFieldFrame)
        #expect(abs(field.minY - DetailList.firstRowTop) <= 0.5)
        #expect(field.height == MemberSearchField.height)
        let buttonsLeading = Self.sortButtonCenter - RowActionButton.size / 2
        #expect(field.maxX <= buttonsLeading)
        #expect(buttonsLeading - field.maxX < 16, "the field fills the row up to its buttons")
        let y = DetailList.firstRowTop + MemberSearchField.height / 2
        flyout.click(at: CGPoint(x: Self.sortButtonCenter, y: y))
        #expect(model.nodeOrder == .latency)
        #expect(!model.isTestingAll)
        flyout.click(at: CGPoint(x: Self.testAllButtonCenter, y: y))
        #expect(model.isTestingAll)
    }

    // MARK: Footer

    @Test func theFooterNamesTheTypeCountAndOrder() {
        let model = MenuBarModel(platform: .mock())
        #expect(model.footer(for: .group(ai))?.text == "Selector · 26 nodes · Default order")
        #expect(model.footer(for: .group(auto))?.text == "URLTest · 26 nodes · Default order")
        #expect(model.footer(for: .group(fallback))?.text == "Fallback · 6 nodes · Default order")
        #expect(model.footer(for: .group(balanced))?.text == "LoadBalance · 14 nodes · Default order")
        // 全局 is mihomo's GLOBAL selector over every node; the relay chain is not a node.
        #expect(model.footer(for: .global)?.text == "Selector · 26 nodes · Default order")
        model.cycleNodeOrder()
        #expect(model.footer(for: .group(ai))?.text == "Selector · 26 nodes · Sorted by delay")
        model.cycleNodeOrder()
        #expect(model.footer(for: .group(ai))?.text == "Selector · 26 nodes · Sorted by name")
        #expect(model.footer(for: .subscriptions) == nil)
        #expect(model.footer(for: .menu(.core)) == nil)
    }

    /// During a search the left side counts the nodes that match, out of all of them; a
    /// group or DIRECT that matches is not a node. The order stays on the right.
    @Test func theFooterCountsTheMatchesDuringASearch() throws {
        let model = MenuBarModel(platform: .mock())
        model.memberQuery = "日本"
        let matches = model.listedMembers(of: .group(ai)).filter(model.isNode).count
        #expect(matches > 1 && matches < 26)
        let footer = try #require(model.footer(for: .group(ai)))
        #expect(footer.leading == ["Selector", "\(matches) of 26 nodes"])
        #expect(footer.trailing == "Default order")
        model.memberQuery = "火星"
        #expect(model.footer(for: .group(ai))?.text == "Selector · 0 of 26 nodes · Default order")
        model.memberQuery = "  "
        #expect(model.footer(for: .group(ai))?.text == "Selector · 26 nodes · Default order")
    }

    /// A pinned url-test group under 按延迟, its longest line, fits whole between the
    /// gutters with room between its sides: for a group of 126 nodes searched or not, and
    /// for 1,126 without a search. Searched at 1,126, only the type gives way: the count,
    /// pin and order still fit whole.
    @Test func theLongestFooterFitsItsLine() throws {
        let room = PanelMetrics.flyoutWidth - 2 * PanelMetrics.gutter - PanelMetrics.columnSpacing
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        for kind in [GroupKind.select, .urlTest, .fallback, .loadBalance] {
            for order in NodeOrder.allCases {
                for (nodeCount, matchCount) in [(126, nil), (126, 126), (1126, nil), (1126, 1126)] {
                    let footer = MenuBarModel.NodeFooter(
                        kind: kind, nodeCount: nodeCount, matchCount: matchCount, isPinned: kind.pins, order: order)
                    let whole = width(footer.leading.joined(separator: " · ") + footer.trailing)
                    let withoutType = width(
                        " · " + footer.leading.dropFirst().joined(separator: " · ") + footer.trailing)
                    if nodeCount < 1000 || matchCount == nil {
                        #expect(whole <= room, "\(footer.text): \(whole) in \(room)")
                    }
                    #expect(withoutType <= room - 20, "\(footer.text): \(withoutType) in \(room)")
                }
            }
        }
    }

    /// The footer is under the list, not in it: a scrolled list never moves it, and the
    /// scrolled rows stop at its divider.
    @Test func theFooterStaysWhileTheListScrolls() throws {
        let model = MenuBarModel(platform: .mock())
        let detail = MenuBarModel.Detail.group(ai)
        model.toggleDetail(detail, anchor: 0)
        let cap = TestScreen.thirteenInch.cap
        let flyout = FlyoutHarness(model: model, detail: detail, maxHeight: cap)
        // The cap cuts into the list, which then shows whole rows only.
        let height = DetailList.height(of: detail, in: model, cappedAt: cap)
        #expect(height < cap)
        #expect(cap - height < PanelMetrics.twoLineRowHeight)
        let scroll = try #require(flyout.scrollViews.first)
        let document = try #require(scroll.documentView)
        #expect(document.frame.height > scroll.contentView.bounds.height + 200, "the list scrolls")
        let footerTop = height - DetailList.bottomPadding - NodeFooterView.height
        let divider = footerTop - DetailList.dividerSpacing - 1
        let listBefore = flyout.frame(of: scroll)
        #expect(abs(listBefore.maxY - divider) <= 0.5)
        for offset in [0, document.frame.height] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, offset - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
            flyout.settle()
            #expect(flyout.frame(of: scroll) == listBefore)
        }
        #expect(flyout.reports.allSatisfy { $0 == height })
    }

    // MARK: Rows

    /// The second line is the node's type as mihomo reports it, then UDP when it relays
    /// it; a member that is a group shows how it picks; DIRECT says nothing more.
    @Test func theSecondLineComesFromTheData() throws {
        let model = MenuBarModel(platform: .mock())
        #expect(model.caption(of: "🇸🇬 【亚洲】新加坡01丨Vless") == .node(type: "Vless", supportsUDP: true))
        #expect(model.caption(of: "🇸🇬 【亚洲】新加坡02丨Vless") == .node(type: "Vless", supportsUDP: false))
        #expect(model.caption(of: "🇸🇬【亚洲】新加坡04丨直连") == .node(type: "Hysteria2", supportsUDP: true))
        // The name never decides: 香港03 is Trojan, 圣何塞04 Trojan without UDP.
        #expect(model.caption(of: "🇭🇰【亚洲】香港03丨IEPL【1.5x】") == .node(type: "Trojan", supportsUDP: true))
        #expect(model.caption(of: PrototypeData.mainGroupName) == .group(.select))
        #expect(model.caption(of: auto) == .group(.urlTest))
        #expect(model.caption(of: model.chain.name) == .group(.relay))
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
        #expect(model.footer(for: .group(auto))?.text.contains(" · Pinned · ") == true)
        model.select(usNative, in: auto)
        group = try #require(model.group(named: auto))
        #expect(group.pinned == usNative && group.selected == usNative)
        model.select(usNative, in: auto)
        group = try #require(model.group(named: auto))
        #expect(group.pinned == nil && group.selected == fastest)
        #expect(model.footer(for: .group(auto))?.text.contains("Pinned") == false)

        // Fallback goes back to the first node that answers.
        model.select(hongKong, in: fallback)  // not a member: refused
        #expect(model.group(named: fallback)?.pinned == nil)
        let second = "🇯🇵【亚洲】日本02丨直连"
        model.select(second, in: fallback)
        #expect(model.group(named: fallback)?.selected == second)
        model.select(second, in: fallback)
        #expect(model.group(named: fallback)?.pinned == nil && model.group(named: fallback)?.selected == japan)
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
        flyout.click(at: CGPoint(x: 120, y: Self.rowTop(0) + Self.firstLineCenter))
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

    /// The toolbar ends where the rows' status areas end, at the trailing gutter.
    private static var testAllButtonCenter: CGFloat {
        PanelMetrics.flyoutWidth - PanelMetrics.gutter + RowActionButton.outset - RowActionButton.size / 2
    }

    private static var sortButtonCenter: CGFloat { testAllButtonCenter - RowActionButton.size - 4 }

    private static func rowTop(_ index: Int) -> CGFloat {
        DetailList.firstRowTop + MemberSearchField.height + MemberSearchField.bottomSpacing
            + CGFloat(index) * PanelMetrics.twoLineRowHeight
    }

    private static var firstLineCenter: CGFloat {
        PanelMetrics.twoLineVerticalPadding + PanelMetrics.firstLineHeight / 2
    }

    /// Where a node row's status area sits: halfway down the row.
    private static var rowCenter: CGFloat { PanelMetrics.twoLineRowHeight / 2 }
}
