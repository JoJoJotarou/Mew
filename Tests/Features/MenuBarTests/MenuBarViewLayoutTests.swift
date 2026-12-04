import AppKit
import Platform
import SwiftUI
import Testing

@testable import MenuBarFeature

/// The two screens the height rules are checked on, each with the status item at the top
/// of its visible frame.
enum TestScreen: String, CaseIterable {
    /// About a 13" MacBook's usable area.
    case thirteenInch
    /// About a 24" iMac's.
    case twentyFourInch

    var visibleFrame: NSRect {
        switch self {
        case .thirteenInch: NSRect(x: 0, y: 0, width: 1470, height: 830)
        case .twentyFourInch: NSRect(x: 0, y: 0, width: 2240, height: 1190)
        }
    }

    /// The panel's top, 5pt under a status item at the top of the screen.
    var panelTop: CGFloat { visibleFrame.maxY - 5 }

    var cap: CGFloat { PanelMetrics.heightCap(visibleFrame: visibleFrame, panelTop: panelTop) }
}

/// The panel's layout must be deterministic: a change settles in one pass and scrolling
/// never re-measures anything. A height that changes later, or while scrolling, is what
/// the person sees as the panel jumping.
@MainActor
struct MenuBarViewLayoutTests {
    private let busyGroup = "🎬 Netflix"

    /// 80% of the usable height, about 660pt on a 13" Mac and 950pt on a 24" one, unless
    /// the status item leaves less room below it.
    @Test func theCapIsEightyPercentOfTheUsableHeight() {
        #expect(TestScreen.thirteenInch.cap == 664)
        #expect(TestScreen.twentyFourInch.cap == 952)
        let frame = TestScreen.twentyFourInch.visibleFrame
        #expect(PanelMetrics.heightCap(visibleFrame: frame, panelTop: 600) == 600 - PanelMetrics.screenMargin)
        let offset = frame.offsetBy(dx: 0, dy: 300)
        #expect(PanelMetrics.heightCap(visibleFrame: offset, panelTop: offset.maxY - 5) == 952)
    }

    /// Every combination of the 5 chart styles × 3 modes × 2 text treatments (plus idle and
    /// stopped) keeps the hero at one identical height, <= 164pt, so switching never moves
    /// the controls or middle below it.
    @Test func heroHeightIsIdenticalAcrossEveryStyleModeAndTreatment() throws {
        #expect(PanelMetrics.heroHeight <= 164)
        var heights: Set<CGFloat> = []
        for style in ChartStyle.allCases {
            for mode in OutboundMode.allCases {
                for treatment in HeroTextTreatment.allCases {
                    let preferences = MockPreferencesStore()
                    preferences[.chartStyle] = style
                    preferences[.heroTextTreatment] = treatment
                    let model = MenuBarModel(platform: .mock(preferences: preferences))
                    model.mode = mode
                    let panel = PanelHarness(model: model)
                    let hero = try #require(panel.parts[.hero])
                    #expect(hero.height == PanelMetrics.heroHeight, "\(style) \(mode) \(treatment): \(hero.height)")
                    heights.insert(hero.height)
                }
            }
        }
        for scenario in [PrototypeScenario.idle, .portConflict] {
            let model = MenuBarModel(platform: .mock())
            model.scenario = scenario
            let panel = PanelHarness(model: model)
            let hero = try #require(panel.parts[.hero])
            #expect(hero.height == PanelMetrics.heroHeight, "\(scenario): \(hero.height)")
            heights.insert(hero.height)
        }
        #expect(heights == [PanelMetrics.heroHeight])
    }

    /// Folded, the panel is its fixed parts plus the middle's menu rows: two in 规则 and
    /// 全局, one in 直连. About 500pt, well under the 13" cap.
    @Test(arguments: OutboundMode.allCases)
    func theCollapsedPanelHeight(_ mode: OutboundMode) throws {
        let model = MenuBarModel(platform: .mock())
        model.mode = mode
        let panel = PanelHarness(model: model)
        let height = try #require(panel.reports.last)
        let rows: CGFloat = mode == .direct ? 1 : 2
        let middle = 2 * PanelMiddle.verticalPadding + rows * PanelMetrics.rowHeight
        #expect(try #require(panel.parts[.middle]).height == middle)
        let expected: [OutboundMode: CGFloat] = [.rule: 504, .global: 504, .direct: 476]
        #expect(height == expected[mode], "\(mode): \(height)")
    }

    enum Action: String, CaseIterable {
        case toggleSystemProxy
        case toggleTun
        case modeGlobal
        case modeDirect
        case modeRule
        case openFlyout
        case openGlobalFlyout
        case openMenuFlyout
        case foldGroups
    }

    /// Each change reports the panel's height at most once, already final, and settles
    /// every list's content in the same pass: two more run-loop passes change nothing.
    /// Changes start from where they hurt most: 22 groups unfolded, the middle at the cap
    /// and scrolled.
    @Test(arguments: Action.allCases)
    func aChangeSettlesInOnePass(_ action: Action) throws {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        model.isGroupsExpanded = true
        if action == .modeRule { model.mode = .direct }
        if action == .openGlobalFlyout { model.mode = .global }
        let panel = PanelHarness(model: model)
        panel.scrollMiddle(to: 300)
        let documentsBefore = panel.documentHeights
        panel.reports.removeAll()

        switch action {
        case .toggleSystemProxy: model.isSystemProxyOn.toggle()
        case .toggleTun: model.setTun(!model.isTunOn)
        case .modeGlobal: model.mode = .global
        case .modeDirect: model.mode = .direct
        case .modeRule: model.mode = .rule
        case .openFlyout: model.toggleDetail(.group(busyGroup), anchor: 0)
        case .openGlobalFlyout: model.toggleDetail(.global, anchor: 0)
        case .openMenuFlyout: model.toggleDetail(.menu(.core), anchor: 0)
        case .foldGroups: model.isGroupsExpanded = false
        }
        panel.settle()
        let reports = panel.reports
        let documents = panel.documentHeights
        panel.settle()
        panel.settle()
        #expect(reports.count <= 1, "reports: \(reports)")
        #expect(panel.reports == reports, "late reports: \(panel.reports.dropFirst(reports.count))")
        #expect(panel.documentHeights == documents, "list content: \(documents) then \(panel.documentHeights)")
        if [.toggleSystemProxy, .toggleTun, .openFlyout, .openGlobalFlyout, .openMenuFlyout].contains(action) {
            #expect(reports.isEmpty)
            #expect(documents == documentsBefore, "list content: \(documentsBefore) then \(documents)")
        }
    }

    /// With the middle at its cap, scrolling it top to bottom changes neither the panel's
    /// height nor the scrolled content's height.
    @Test func scrollingNeverResizes() throws {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        model.isGroupsExpanded = true
        let panel = PanelHarness(model: model)
        let height = try #require(panel.reports.last)
        #expect(height == TestScreen.thirteenInch.cap)
        let scrollView = try #require(panel.scrollViews.first)
        let clip = scrollView.contentView
        let document = try #require(scrollView.documentView)
        let documentHeight = document.frame.height
        let bottom = documentHeight - clip.bounds.height
        try #require(bottom > 200, "the groups must overflow: \(bottom)")
        panel.reports.removeAll()
        var documentHeights: Set<CGFloat> = []
        for y in stride(from: 0, through: bottom, by: 10) {
            panel.scrollMiddle(to: y)
            documentHeights.insert(document.frame.height)
        }
        #expect(panel.reports.allSatisfy { $0 == height }, "panel heights: \(Set(panel.reports))")
        #expect(documentHeights == [documentHeight], "document heights: \(documentHeights)")
    }

    /// A row's anchor, where its flyout lines up its first item, is the row's top in the
    /// panel: the subscription row first in the middle, the groups row under it, the first
    /// group under that; the groups move up as their list scrolls, the subscription row
    /// stays.
    @Test func aRowsAnchorIsItsTopInThePanel() throws {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        model.isGroupsExpanded = true
        let scroll = MiddleScrollState()
        let panel = PanelHarness(model: model, scroll: scroll)
        let middle = try #require(panel.parts[.middle])
        let subscriptions = scroll.anchor(for: .subscriptions)
        #expect(subscriptions == middle.minY + PanelMiddle.verticalPadding)
        #expect(scroll.anchor(for: .group("🚀 节点选择")) == subscriptions + 2 * PanelMetrics.rowHeight)
        let last = MenuBarModel.Detail.group(try #require(model.groups.last?.name))
        let lastTop = scroll.anchor(for: last)
        panel.scrollMiddle(to: 100)
        #expect(scroll.anchor(for: last) == lastTop - 100)
        #expect(scroll.anchor(for: .subscriptions) == subscriptions)
    }
}

extension MenuBarViewLayoutTests {
    enum Opened: String, CaseIterable {
        case nothing
        case groupsExpanded
        case groupFlyout
        case subscriptionsFlyout
        case coreFlyout
        case global
        case globalFlyout
        case direct
    }

    private func open(_ opened: Opened, in model: MenuBarModel) throws {
        let main = try #require(model.mainGroupName)
        switch opened {
        case .nothing: break
        case .groupsExpanded: model.isGroupsExpanded = true
        case .groupFlyout:
            model.isGroupsExpanded = true
            model.toggleDetail(.group(main), anchor: 0)
        case .subscriptionsFlyout: model.toggleDetail(.subscriptions, anchor: 0)
        case .coreFlyout: model.toggleDetail(.menu(.core), anchor: 0)
        case .global: model.mode = .global
        case .globalFlyout:
            model.mode = .global
            model.toggleDetail(.global, anchor: 0)
        case .direct: model.mode = .direct
        }
    }

    /// At the cap, the middle keeps at least 150pt in every scenario, whatever banner shows
    /// and whatever is open: hero, switches and bottom menu never squeeze it.
    @Test(arguments: PrototypeScenario.allCases, Opened.allCases)
    func theMiddleKeepsRoomAtTheCap(_ scenario: PrototypeScenario, _ opened: Opened) throws {
        for screen in TestScreen.allCases {
            let model = MenuBarModel(platform: .mock())
            model.scenario = scenario
            try open(opened, in: model)
            let panel = PanelHarness(model: model, maxHeight: screen.cap)
            let height = try #require(panel.reports.last)
            let middle = try #require(panel.parts[.middle])
            let room = screen.cap - (height - middle.height)
            #expect(height <= screen.cap)
            #expect(room >= 150, "room \(room) with \(opened) in \(scenario) on \(screen)")
        }
    }

    /// The bottom menu keeps one frame size in every scenario and whatever is open, and
    /// always ends the panel: only the middle grows, shrinks or scrolls.
    @Test(arguments: PrototypeScenario.allCases, Opened.allCases)
    func theBottomMenuNeverChangesSize(_ scenario: PrototypeScenario, _ opened: Opened) throws {
        for screen in TestScreen.allCases {
            let model = MenuBarModel(platform: .mock())
            model.scenario = scenario
            try open(opened, in: model)
            let panel = PanelHarness(model: model, maxHeight: screen.cap)
            let height = try #require(panel.reports.last)
            let bottom = try #require(panel.parts[.bottomMenu])
            #expect(bottom.size == CGSize(width: PanelMetrics.width, height: BottomMenu.height))
            #expect(bottom.maxY == height, "\(opened) in \(scenario) on \(screen)")
        }
    }

    /// Opening and closing a submenu leaves hero, switches, middle and bottom menu where
    /// they were: its flyout is another window.
    @Test(arguments: PanelSubmenu.allCases)
    func aSubmenuFlyoutMovesNothingInThePanel(_ submenu: PanelSubmenu) throws {
        let model = MenuBarModel(platform: .mock())
        let panel = PanelHarness(model: model)
        let before = panel.parts
        model.toggleDetail(.menu(submenu), anchor: 0)
        panel.settle()
        #expect(panel.parts == before)
        model.closeDetail()
        panel.settle()
        #expect(panel.parts == before)
    }

    /// Pressing a submenu row opens its flyout, its anchor the row's own top; pressing it
    /// again closes it.
    @Test func aSubmenuRowOpensItsSubmenu() throws {
        let model = MenuBarModel(platform: .mock())
        let panel = PanelHarness(model: model)
        let bottom = try #require(panel.parts[.bottomMenu])
        // 内核 is the second row, under 复制终端代理命令.
        let rowTop = bottom.minY + BottomMenu.verticalPadding + PanelMetrics.rowHeight
        #expect(rowTop == bottom.minY + BottomMenu.rowOffset(of: .core))
        let row = CGPoint(x: bottom.midX, y: rowTop + PanelMetrics.rowHeight / 2)
        panel.click(at: row)
        #expect(model.detail == .menu(.core))
        #expect(model.detailAnchor == rowTop)
        // The controller closes the flyout on mouse-down in the panel, before the row acts.
        model.panelClickBegan()
        panel.click(at: row)
        #expect(model.detail == nil)
    }
}

/// The middle's menu rows: 订阅, then 代理组 (规则) or 节点 (全局).
@MainActor
struct PanelMiddleTests {
    /// The middle's rows, from its top: each row's center in the panel.
    private func rowCenter(_ index: Int, in panel: PanelHarness) throws -> CGPoint {
        let middle = try #require(panel.parts[.middle])
        let top = middle.minY + PanelMiddle.verticalPadding + CGFloat(index) * PanelMetrics.rowHeight
        return CGPoint(x: middle.midX, y: top + PanelMetrics.rowHeight / 2)
    }

    /// A click on 代理组 unfolds the groups under it and another folds them; only the
    /// middle changes height, hero, switches and bottom menu keep theirs.
    @Test func clickingTheGroupsRowUnfoldsAndFoldsInPlace() throws {
        let model = MenuBarModel(platform: .mock())
        let panel = PanelHarness(model: model, maxHeight: TestScreen.twentyFourInch.cap)
        let before = panel.parts
        let row = try rowCenter(1, in: panel)
        panel.click(at: row)
        #expect(model.isGroupsExpanded)
        let expanded = panel.parts
        for part in [PanelPart.hero, .controls, .bottomMenu] {
            #expect(expanded[part]?.height == before[part]?.height, "\(part)")
        }
        #expect(expanded[.hero] == before[.hero])
        #expect(expanded[.controls] == before[.controls])
        let rows = CGFloat(model.groups.count + 1)
        let middleBefore = try #require(before[.middle])
        #expect(try #require(expanded[.middle]).height == middleBefore.height + rows * PanelMetrics.rowHeight)
        panel.click(at: row)
        #expect(!model.isGroupsExpanded)
        #expect(panel.parts == before)
    }

    /// The large provider's groups unfolded on a 13" screen take the panel to its cap, and
    /// only the group list scrolls them: from under 代理组 to the middle's end, while 订阅
    /// and 代理组 stay put.
    @Test func manyGroupsUnfoldedScrollInsideTheMiddle() throws {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        model.isGroupsExpanded = true
        let screen = TestScreen.thirteenInch
        #expect(screen.visibleFrame.height == 830)
        let scroll = MiddleScrollState()
        let panel = PanelHarness(model: model, maxHeight: screen.cap, scroll: scroll)
        #expect(panel.reports.last == screen.cap)
        #expect(panel.scrollViews.count == 1)
        let scrollView = try #require(panel.scrollViews.first)
        let document = try #require(scrollView.documentView)
        #expect(document.frame.height > scrollView.contentView.bounds.height + 200)
        let middle = try #require(panel.parts[.middle])
        let fixedRows = PanelMiddle.verticalPadding + 2 * PanelMetrics.rowHeight
        #expect(abs(scrollView.contentView.bounds.height - (middle.height - fixedRows)) <= 1)
        let subscriptions = scroll.anchor(for: .subscriptions)
        panel.scrollMiddle(to: 200)
        #expect(scroll.anchor(for: .subscriptions) == subscriptions)
        let groupsRow = try rowCenter(1, in: panel)
        panel.click(at: groupsRow)
        #expect(!model.isGroupsExpanded)
    }

    /// In 全局 and 直连 nothing in the middle scrolls.
    @Test(arguments: [OutboundMode.global, .direct])
    func nothingScrollsOutsideRule(_ mode: OutboundMode) {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        model.isGroupsExpanded = true
        model.mode = mode
        let panel = PanelHarness(model: model)
        #expect(panel.scrollViews.isEmpty)
    }

    /// A click on a group opens its flyout anchored at the row's top, where the flyout puts
    /// its search field's top.
    @Test func clickingAGroupOpensItsFlyoutAtTheRow() throws {
        let model = MenuBarModel(platform: .mock())
        model.isGroupsExpanded = true
        let scroll = MiddleScrollState()
        let panel = PanelHarness(model: model, scroll: scroll)
        // 🤖 AI 服务 is the second group, under 订阅 and 代理组.
        let row = try rowCenter(3, in: panel)
        panel.click(at: row)
        #expect(model.detail == .group("🤖 AI 服务"))
        #expect(model.detailAnchor == row.y - PanelMetrics.rowHeight / 2)
        #expect(model.detailAnchor == scroll.anchor(for: .group("🤖 AI 服务")))
        let flyout = FlyoutHarness(model: model, detail: .group("🤖 AI 服务"), maxHeight: TestScreen.thirteenInch.cap)
        let searchTop = try #require(flyout.searchFieldFrame).minY
        #expect(abs(searchTop - DetailList.firstRowTop) <= 0.5, "\(searchTop)")
    }

    /// A click on 订阅 opens the subscription flyout anchored at the row's top, where the
    /// flyout puts its first entry.
    @Test func clickingTheSubscriptionRowOpensItsFlyoutAtTheRow() throws {
        let model = MenuBarModel(platform: .mock())
        let panel = PanelHarness(model: model)
        let row = try rowCenter(0, in: panel)
        panel.click(at: row)
        #expect(model.detail == .subscriptions)
        #expect(model.detailAnchor == row.y - PanelMetrics.rowHeight / 2)
        // Where the first entry starts, found by clicking: just above it is the flyout's
        // padding, just inside it switches to it.
        model.selectSubscription("机场 B")
        let flyout = FlyoutHarness(model: model, detail: .subscriptions, maxHeight: TestScreen.thirteenInch.cap)
        let x = PanelMetrics.flyoutWidth / 2
        flyout.click(at: CGPoint(x: x, y: DetailList.firstRowTop - 1.5))
        #expect(model.currentSubscriptionID == "机场 B")
        flyout.click(at: CGPoint(x: x, y: DetailList.firstRowTop + 1.5))
        #expect(model.currentSubscriptionID == PrototypeData.subscriptionName)
        flyout.click(at: CGPoint(x: x, y: DetailList.firstRowTop + PanelMetrics.twoLineRowHeight + 1.5))
        #expect(model.currentSubscriptionID == "机场 B")
    }

    /// 全局 has no groups: its second row opens a node flyout of every proxy.
    @Test func theGlobalRowOpensANodeFlyout() throws {
        let model = MenuBarModel(platform: .mock())
        model.mode = .global
        let scroll = MiddleScrollState()
        let panel = PanelHarness(model: model, scroll: scroll)
        let middle = try #require(panel.parts[.middle])
        #expect(middle.height == 2 * PanelMiddle.verticalPadding + 2 * PanelMetrics.rowHeight)
        panel.click(at: try rowCenter(1, in: panel))
        #expect(model.detail == .global)
        #expect(model.detailAnchor == scroll.anchor(for: .global))
        let flyout = FlyoutHarness(model: model, detail: .global, maxHeight: 2000)
        #expect(flyout.reports.last == DetailList.height(of: .global, in: model))
        #expect(
            DetailList.height(of: .global, in: model) > CGFloat(model.globalMembers().count) * PanelMetrics.rowHeight)
    }

    /// 直连 shows only 订阅: no groups row, no 全局 row, nothing a click below it opens.
    @Test func directHasOnlyTheSubscriptionRow() throws {
        let model = MenuBarModel(platform: .mock())
        model.mode = .direct
        let scroll = MiddleScrollState()
        let panel = PanelHarness(model: model, scroll: scroll)
        let middle = try #require(panel.parts[.middle])
        #expect(middle.height == 2 * PanelMiddle.verticalPadding + PanelMetrics.rowHeight)
        #expect(Set(scroll.rowTops.keys) == [.subscriptions])
        panel.click(at: try rowCenter(0, in: panel))
        #expect(model.detail == .subscriptions)
        model.panelClickBegan()
        panel.click(at: CGPoint(x: middle.midX, y: middle.maxY - 2))
        #expect(model.detail == nil)
        #expect(!model.isGroupsExpanded)
    }
}

/// The flyout's height is known before it shows (`DetailList.height`), so its window can
/// be sized first; the view must take exactly that height.
@MainActor
struct FlyoutLayoutTests {
    @Test(arguments: [
        MenuBarModel.Detail.group("🤖 AI 服务"), .group("🛑 广告拦截"), .global, .subscriptions, .menu(.core),
    ])
    func theFlyoutTakesItsListsHeight(_ detail: MenuBarModel.Detail) throws {
        let model = MenuBarModel(platform: .mock())
        let content = DetailList.height(of: detail, in: model)
        let flyout = FlyoutHarness(model: model, detail: detail, maxHeight: 2000)
        #expect(flyout.reports.last == content)
    }

    /// A search shortens the flyout inside its window, top edge fixed; clearing it brings
    /// back the capped height.
    @Test func searchingShortensTheFlyoutInsideItsWindow() throws {
        let model = MenuBarModel(platform: .mock())
        let detail = MenuBarModel.Detail.group("🤖 AI 服务")
        model.toggleDetail(detail, anchor: 0)
        let cap = TestScreen.thirteenInch.cap
        // The cap cuts into the list: it takes the whole rows that fit under it.
        let capped = DetailList.height(of: detail, in: model, cappedAt: cap)
        #expect(capped < cap)
        let flyout = FlyoutHarness(model: model, detail: detail, maxHeight: cap)
        #expect(flyout.reports.last == capped)
        let windowFrame = flyout.window.frame
        let chrome =
            DetailList.topPadding + MemberSearchField.height + MemberSearchField.bottomSpacing
            + 1 + 2 * DetailList.dividerSpacing + NodeFooterView.height + DetailList.bottomPadding
        model.memberQuery = "日本"
        flyout.settle()
        #expect(flyout.reports.last == chrome + 5 * PanelMetrics.twoLineRowHeight)
        // No match still shows one row, saying so.
        model.memberQuery = "火星"
        flyout.settle()
        #expect(flyout.reports.last == chrome + PanelMetrics.twoLineRowHeight)
        model.memberQuery = ""
        flyout.settle()
        #expect(flyout.reports.last == capped)
        #expect(flyout.window.frame == windowFrame)
    }

    /// A list longer than the cap scrolls in whole rows: at rest the last row it shows is
    /// whole, so the footer's divider never slices one through.
    @Test(arguments: [MenuBarModel.Detail.group("🤖 AI 服务"), .global])
    func aCappedListShowsWholeRows(_ detail: MenuBarModel.Detail) throws {
        let model = MenuBarModel(platform: .mock())
        let cap = TestScreen.thirteenInch.cap
        let height = DetailList.height(of: detail, in: model, cappedAt: cap)
        #expect(height < DetailList.height(of: detail, in: model), "the list has to overflow the cap")
        #expect(height < cap)
        #expect(cap - height < PanelMetrics.twoLineRowHeight)
        let flyout = FlyoutHarness(model: model, detail: detail, maxHeight: cap)
        #expect(flyout.reports.last == height)
        // The clip holds the room under the divider, then whole rows only.
        let viewport = try #require(flyout.scrollViews.first).contentView.bounds.height
        let rows = (viewport - DetailList.dividerSpacing) / PanelMetrics.twoLineRowHeight
        #expect(rows >= 1)
        #expect(abs(rows - rows.rounded()) <= 0.01, "\(viewport) for \(rows) rows")
    }

    /// Opening a group's flyout scrolls so the selected member sits near the top third of
    /// the visible list (and clamps cleanly near the end).
    @Test func openingASecondLevelListScrollsSelectedMemberNearTopThird() throws {
        let targetMember = "🇯🇵【亚洲】日本04丨IEPL【1.5x】"
        let longGroupName = "🎬 Netflix"
        let cap = TestScreen.thirteenInch.cap

        // 1. Side flyout: middle item lands at 30% of viewport.
        let flyoutModel = MenuBarModel(platform: .mock())
        flyoutModel.scenario = .manyGroups
        flyoutModel.select(targetMember, in: longGroupName)
        let group = try #require(flyoutModel.group(named: longGroupName))
        let index = try #require(flyoutModel.selectableMembers(of: group).firstIndex(of: targetMember))
        let rowTop = CGFloat(index) * PanelMetrics.twoLineRowHeight

        let flyout = FlyoutHarness(model: flyoutModel, detail: .group(longGroupName), maxHeight: cap)
        flyout.settle()
        let flyoutScroll = try #require(flyout.scrollViews.first)
        let flyoutVisibleY = rowTop - flyoutScroll.contentView.bounds.origin.y
        let flyoutViewport = flyoutScroll.contentView.bounds.height
        #expect(flyoutScroll.contentView.bounds.origin.y > 0)
        // The offset snaps to the nearest row boundary, so the capped list's last visible
        // row is never cut: the selected row lands within half a row of the 30% line.
        let rowHeight = PanelMetrics.twoLineRowHeight
        #expect(flyoutScroll.contentView.bounds.origin.y.truncatingRemainder(dividingBy: rowHeight) == 0)
        #expect(abs(flyoutVisibleY - flyoutViewport * DetailList.selectionTopFraction) <= rowHeight / 2)

        // 2. Item near the bottom of the list clamps to max scroll without overscrolling.
        let endModel = MenuBarModel(platform: .mock())
        let aiGroup = try #require(endModel.group(named: "🤖 AI 服务"))
        let endSelected = try #require(aiGroup.selected)
        let endIndex = try #require(endModel.selectableMembers(of: aiGroup).firstIndex(of: endSelected))
        let endFlyout = FlyoutHarness(model: endModel, detail: .group("🤖 AI 服务"), maxHeight: cap)
        endFlyout.settle()
        let endScroll = try #require(endFlyout.scrollViews.first)
        let endVisibleY = CGFloat(endIndex) * PanelMetrics.twoLineRowHeight - endScroll.contentView.bounds.origin.y
        #expect(endScroll.contentView.bounds.origin.y > 0)
        #expect(
            endVisibleY >= 0 && endVisibleY + PanelMetrics.twoLineRowHeight <= endScroll.contentView.bounds.height)
    }

    /// A long node list virtualizes off-screen rows and omits focus-ring proxies, so its
    /// AppKit view tree stays bounded and scrolling top to bottom never resizes anything.
    @Test func aLongFlyoutVirtualizesRowsAndScrollsWithoutResizing() throws {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        let detail = MenuBarModel.Detail.group("🎬 Netflix")
        let cap = TestScreen.thirteenInch.cap
        let flyout = FlyoutHarness(model: model, detail: detail, maxHeight: cap)
        let initialViews = flyout.viewCount
        #expect(initialViews < 130, "views: \(initialViews)")
        let scroll = try #require(flyout.scrollViews.first)
        let document = try #require(scroll.documentView)
        let documentHeight = document.frame.height
        let bottom = documentHeight - scroll.contentView.bounds.height
        try #require(bottom > 500)
        flyout.reports.removeAll()
        for y in stride(from: 0, through: bottom, by: 40) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            flyout.settle()
            #expect(document.frame.height == documentHeight)
            #expect(flyout.viewCount < 130, "views at \(y): \(flyout.viewCount)")
        }
        #expect(flyout.reports.isEmpty)
    }
}

/// A flyout in an off-screen window sized like its placement's, recording its heights.
@MainActor
final class FlyoutHarness {
    var reports: [CGFloat] = []
    let window: NSWindow
    let placement: FlyoutPlacement
    private let hosting: NSHostingView<FlyoutView>

    init(model: MenuBarModel, detail: MenuBarModel.Detail, maxHeight: CGFloat, hovering: String? = nil) {
        let visible = NSRect(x: 0, y: 0, width: 2000, height: 4000)
        placement = FlyoutPlacement(
            mainPanelFrame: NSRect(x: 1000, y: 4000 - 500, width: PanelMetrics.width, height: 500),
            rowTop: 3800,
            contentHeight: DetailList.height(of: detail, in: model, cappedAt: maxHeight),
            maxHeight: maxHeight,
            visibleFrame: visible
        )
        var record: (CGFloat) -> Void = { _ in }
        hosting = NSHostingView(
            rootView: FlyoutView(
                model: model, detail: detail, placement: placement, presentation: FlyoutPresentation(isShown: true),
                hoveredEntryID: hovering, heightChanged: { record($0) }, dismiss: {}))
        hosting.sizingOptions = []
        window = NSWindow(
            contentRect: placement.windowFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        record = { [weak self] height in self?.reports.append(height) }
        settle()
        settle()
    }

    func settle() {
        _ = CFRunLoopRunInMode(.defaultMode, 0, true)
        hosting.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
    }

    var scrollViews: [NSScrollView] { Self.views(of: NSScrollView.self, in: hosting) }

    var viewCount: Int { 1 + Self.views(of: NSView.self, in: hosting).count }

    /// The flyout's top-left corner in its window, top-left origin.
    private var origin: CGPoint {
        CGPoint(x: placement.windowInsets.leading, y: placement.windowInsets.top)
    }

    /// The node flyout's search field, in the flyout's coordinates (top-left origin): the
    /// text field centered in it.
    var searchFieldFrame: CGRect? {
        guard let field = Self.views(of: NSTextField.self, in: hosting).first else { return nil }
        let frame = flipped(field.convert(field.bounds, to: hosting))
        return CGRect(
            x: frame.minX, y: frame.midY - MemberSearchField.height / 2, width: frame.width,
            height: MemberSearchField.height)
    }

    /// A view's frame in the flyout's coordinates (top-left origin).
    func frame(of view: NSView) -> CGRect {
        flipped(view.convert(view.bounds, to: hosting))
    }

    /// A left click at `point` in the flyout's coordinates (top-left origin).
    func click(at point: CGPoint) {
        let location = NSPoint(x: origin.x + point.x, y: window.frame.height - origin.y - point.y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            guard let event, let target = window.contentView?.hitTest(location) else { continue }
            if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
        }
        settle()
    }

    private func flipped(_ rect: CGRect) -> CGRect {
        let y = hosting.isFlipped ? rect.minY : hosting.bounds.height - rect.maxY
        return CGRect(x: rect.minX - origin.x, y: y - origin.y, width: rect.width, height: rect.height)
    }

    private static func views<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { [$0].compactMap { $0 as? T } + views(of: type, in: $0) }
    }
}

/// The panel in an off-screen window, as the menu bar shows it, recording every height
/// it reports.
@MainActor
final class PanelHarness {
    var reports: [CGFloat] = []
    /// Where each part of the panel sits, in the panel's coordinates.
    var parts: [PanelPart: CGRect] = [:]
    let window: NSWindow
    private let hosting: NSHostingView<MenuBarView>

    init(
        model: MenuBarModel,
        maxHeight: CGFloat = TestScreen.thirteenInch.cap,
        scroll: MiddleScrollState = MiddleScrollState()
    ) {
        let insets = PanelMetrics.shadowInsets
        var record: (CGFloat) -> Void = { _ in }
        var recordPart: (PanelPart, CGRect) -> Void = { _, _ in }
        hosting = NSHostingView(
            rootView: MenuBarView(
                model: model, maxHeight: maxHeight, scroll: scroll, scrollAnchor: nil,
                partFramesChanged: { recordPart($0, $1) }, panelHeightChanged: { record($0) }, dismiss: {}))
        hosting.sizingOptions = []
        window = NSWindow(
            contentRect: NSRect(
                x: 0, y: 0, width: PanelMetrics.width + insets.left + insets.right,
                height: maxHeight + insets.top + insets.bottom),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        record = { [weak self] height in self?.reports.append(height) }
        recordPart = { [weak self] part, frame in self?.parts[part] = frame }
        settle()
        settle()
    }

    /// What the app does between two events: one main run-loop pass, then layout.
    func settle() {
        _ = CFRunLoopRunInMode(.defaultMode, 0, true)
        hosting.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
    }

    var scrollViews: [NSScrollView] { views(of: NSScrollView.self) }

    func views<T: NSView>(of type: T.Type) -> [T] { Self.views(of: type, in: hosting) }

    /// A left click at `point` in the panel's coordinates (top-left origin), delivered to
    /// the view under it (an off-screen window never becomes key), then a settle.
    func click(at point: CGPoint) {
        let insets = PanelMetrics.shadowInsets
        let location = NSPoint(
            x: insets.left + point.x, y: window.frame.height - insets.top - point.y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            guard let event, let target = window.contentView?.hitTest(location) else { continue }
            if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
        }
        settle()
    }

    /// Each list's scrolled content: the middle's.
    var documentHeights: [CGFloat] { scrollViews.map { $0.documentView?.frame.height ?? 0 } }

    /// Scrolls the middle (the first scroll view) as a person would, then lets it settle.
    func scrollMiddle(to y: CGFloat) {
        guard let scrollView = scrollViews.first else { return }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        settle()
    }

    private static func views<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { [$0].compactMap { $0 as? T } + views(of: type, in: $0) }
    }
}
