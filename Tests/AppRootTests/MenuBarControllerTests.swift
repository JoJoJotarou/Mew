import AppKit
import AppKitBridge
import Platform
import SwiftUI
import Testing

@testable import AppRoot
@testable import MenuBarFeature

@MainActor
struct MenuBarControllerTests {
    private let insets = PanelMetrics.shadowInsets
    /// About a 13" MacBook's usable area and a 24" iMac's.
    private static let thirteenInch = NSRect(x: 0, y: 0, width: 1470, height: 830)
    private static let twentyFourInch = NSRect(x: 0, y: 0, width: 2240, height: 1190)

    private func placement(on visible: NSRect, statusItemX: CGFloat = 1300, statusItemY: CGFloat? = nil)
        -> PanelPlacement
    {
        PanelPlacement(
            statusItemFrame: NSRect(x: statusItemX, y: statusItemY ?? visible.maxY, width: 24, height: 24),
            visibleFrame: visible,
            panelWidth: PanelMetrics.width,
            shadowInsets: insets
        )
    }

    @Test func panelCentersUnderTheStatusItem() {
        let placement = placement(on: Self.thirteenInch, statusItemX: 1000)
        #expect(placement.windowTopLeft.x == 1012 - 180 - insets.left)
        #expect(placement.windowTopLeft.y == 830 - PanelPlacement.gap + insets.top)
    }

    /// The cap is 80% of the screen's usable height: about 660pt on a 13" Mac and 950pt
    /// on a 24" one.
    @Test func panelHeightIsEightyPercentOfTheUsableHeight() {
        #expect(placement(on: Self.thirteenInch).maxPanelHeight == 664)
        #expect(placement(on: Self.twentyFourInch).maxPanelHeight == 952)
    }

    /// Never more than the room below the status item, down to the margin.
    @Test func panelHeightIsLimitedByTheRoomBelowTheStatusItem() {
        let low = placement(on: Self.twentyFourInch, statusItemY: 700)
        #expect(low.maxPanelHeight == 700 - PanelPlacement.gap - PanelMetrics.screenMargin)
        let short = placement(on: NSRect(x: 0, y: 0, width: 1440, height: 500))
        #expect(short.maxPanelHeight == 400)
    }

    @Test func panelStaysOnScreenNearTheRightEdge() {
        let placement = placement(on: Self.thirteenInch, statusItemX: 1450)
        #expect(placement.windowTopLeft.x + insets.left + 360 == 1470 - PanelMetrics.screenMargin)
    }

    @Test func statusSymbolExists() {
        #expect(StatusIcon.image()?.isTemplate == true)
    }

    /// What the app does between two events: one pass of the main run loop, where SwiftUI
    /// applies model changes as the pass ends (no waiting: the timeout is zero), then
    /// constraints and layout.
    private func settle(_ windows: NSWindow?...) {
        _ = CFRunLoopRunInMode(.defaultMode, 0, true)
        for window in windows.compactMap({ $0 }) {
            window.contentView?.layoutSubtreeIfNeeded()
            window.updateConstraintsIfNeeded()
            window.layoutIfNeeded()
        }
    }

    /// The panel opened on `visible`, its windows placed and sized but kept off screen.
    private func openController(
        _ model: MenuBarModel, on visible: NSRect = thirteenInch, statusItemX: CGFloat = 1300
    ) -> (MenuBarController, PanelPlacement) {
        let controller = MenuBarController(model: model)
        controller.showsWindows = false
        let placement = placement(on: visible, statusItemX: statusItemX)
        controller.open(at: placement)
        settle(controller.window)
        return (controller, placement)
    }

    /// While open, the window keeps one size, the cap plus the shadow, with its top-left
    /// corner pinned; unfolding the groups and switching modes only move the panel's
    /// bottom edge inside it.
    @Test func windowKeepsItsSizeWhileThePanelGrowsAndShrinks() {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        model.mode = .direct
        let (controller, opened) = openController(model)
        model.isGroupsExpanded = true
        let window = controller.window.frame
        #expect(opened.maxPanelHeight == 664)
        #expect(window.width == 360 + insets.left + insets.right)
        #expect(window.height == 664 + insets.top + insets.bottom)
        #expect(window.maxY == opened.windowTopLeft.y)
        let collapsed = controller.panelFrameInWindow
        #expect(collapsed.height > 300)
        #expect(collapsed.maxY == window.height - insets.top)

        model.mode = .rule
        settle(controller.window)
        let expanded = controller.panelFrameInWindow
        #expect(controller.window.frame == window)
        #expect(expanded.height == 664)
        #expect(expanded.maxY == collapsed.maxY)

        model.mode = .direct
        settle(controller.window)
        #expect(controller.window.frame == window)
        #expect(controller.panelFrameInWindow == collapsed)

        let short = placement(on: NSRect(x: 0, y: 0, width: 1440, height: 500))
        controller.layOut(at: short)
        settle(controller.window)
        #expect(controller.window.frame.height == short.maxPanelHeight + insets.top + insets.bottom)
        #expect(controller.window.frame.maxY == short.windowTopLeft.y)
        #expect(controller.panelFrameInWindow.height == short.maxPanelHeight)
    }

    /// Unfolded, a subscription with many groups takes the panel to the cap and its middle
    /// scrolls; on a 24" screen the prototype's 10 groups fit below it. Folded, the panel
    /// fits either screen.
    @Test(arguments: [PrototypeScenario.normal, .manyGroups])
    func thePanelGrowsToTheCapAtMost(_ scenario: PrototypeScenario) {
        for visible in [Self.thirteenInch, Self.twentyFourInch] {
            let model = MenuBarModel(platform: .mock())
            model.scenario = scenario
            let (controller, opened) = openController(model, on: visible)
            #expect(controller.panelFrameInWindow.height < opened.maxPanelHeight)
            model.isGroupsExpanded = true
            settle(controller.window)
            let height = controller.panelFrameInWindow.height
            let fits = scenario == .normal && visible == Self.twentyFourInch
            #expect(fits ? height < opened.maxPanelHeight : height == opened.maxPanelHeight, "\(height)")
        }
    }

    // MARK: Flyout

    /// Opens the AI group's flyout as a click on its row would, the row's top `anchor`
    /// below the panel's top.
    private func openFlyout(
        _ model: MenuBarModel, _ controller: MenuBarController, group: String = "🤖 AI 服务", anchor: CGFloat = 300
    ) throws -> NSWindow {
        model.toggleDetail(.group(group), anchor: anchor)
        let window = try #require(controller.flyoutWindow)
        settle(controller.window, window)
        return window
    }

    /// Right of the panel where it fits, else left; its first item level with the clicked row,
    /// its window no taller than its list up to the cap.
    @Test(arguments: [(600, FlyoutPlacement.Side.right), (1300, .left)] as [(CGFloat, FlyoutPlacement.Side)])
    func theFlyoutOpensBesideTheClickedRow(statusItemX: CGFloat, side: FlyoutPlacement.Side) throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, placement) = openController(model, statusItemX: statusItemX)
        model.toggleDetail(.subscriptions, anchor: 300)
        let window = try #require(controller.flyoutWindow)
        let flyout = try #require(controller.flyoutPlacement)
        let main = controller.window.frame
        let mainTop = main.maxY - insets.top
        #expect(flyout.side == side)
        #expect(window.frame == flyout.windowFrame)
        #expect(flyout.panelFrame.width == 320)
        if side == .right {
            #expect(flyout.panelFrame.minX == main.maxX - insets.right + PanelMetrics.flyoutGap)
        } else {
            #expect(flyout.panelFrame.maxX == main.minX + insets.left - PanelMetrics.flyoutGap)
        }
        #expect(flyout.panelFrame.maxY - DetailList.firstRowTop == mainTop - 300)
        #expect(
            flyout.panelFrame.height
                == FlyoutPlacement.contentHeight(of: .subscriptions, in: model, cappedAt: placement.maxPanelHeight))
        #expect(flyout.panelFrame.height < placement.maxPanelHeight)
    }

    /// Picking a member keeps the flyout where it is, moves its checkmark and changes the
    /// group's pick in the panel. A search shortens the flyout inside its window. Neither
    /// window ever changes size or moves.
    @Test func pickingAndSearchingNeverResizeAWindow() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        let main = controller.window.frame
        let window = try openFlyout(model, controller)
        let frame = window.frame
        let full = try #require(controller.flyoutFrameInWindow)
        // The 13" cap cuts into the list: it takes the whole rows that fit under it.
        let capped = FlyoutPlacement.contentHeight(of: .group("🤖 AI 服务"), in: model, cappedAt: 664)
        #expect(capped < 664)
        #expect(full.height == capped)

        let japan = "🇯🇵【亚洲】日本01丨直连"
        model.select(japan, in: "🤖 AI 服务")
        settle(controller.window, window)
        #expect(controller.flyoutWindow === window)
        #expect(model.pick(of: "🤖 AI 服务").path == [japan])
        #expect(window.frame == frame)

        model.memberQuery = "日本"
        settle(controller.window, window)
        let searched = try #require(controller.flyoutFrameInWindow)
        #expect(controller.flyoutWindow === window)
        #expect(window.frame == frame)
        #expect(searched.height < full.height)
        #expect(searched.maxY == full.maxY)

        model.memberQuery = ""
        settle(controller.window, window)
        #expect(controller.flyoutFrameInWindow == full)
        #expect(window.frame == frame)
        #expect(controller.window.frame == main)
    }

    /// Another group's row swaps the flyout: the old window leaves where it was, a new one
    /// opens level with the new row. The same row again closes it.
    @Test func anotherGroupSwapsTheFlyout() throws {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        let (controller, _) = openController(model)
        let main = controller.window.frame
        let first = try openFlyout(model, controller, group: "🇭🇰 香港节点", anchor: 340)
        let firstFrame = first.frame
        let second = try openFlyout(model, controller, group: "🇯🇵 日本节点", anchor: 368)
        #expect(second !== first)
        #expect(first.frame == firstFrame)
        let placement = try #require(controller.flyoutPlacement)
        #expect(placement.panelFrame.maxY - DetailList.firstRowTop == main.maxY - insets.top - 368)
        #expect(placement.panelFrame.maxY == firstFrame.maxY - insets.top - 28)
        model.toggleDetail(.group("🇯🇵 日本节点"), anchor: 368)
        #expect(controller.flyoutWindow == nil)
        #expect(second.frame == placement.windowFrame)
        #expect(controller.window.frame == main)
        #expect(first.contentView == nil)
    }

    /// Every flyout gets a window of its own, and however it closes - on its own, by a swap
    /// or with the panel - that window leaves the screen with no content view: a closed
    /// flyout's rows never follow the model.
    @Test(arguments: [MenuBarModel.Detail.group("🤖 AI 服务"), .global, .subscriptions, .menu(.core)])
    func everyFlyoutClosesToAWindowWithoutContent(_ detail: MenuBarModel.Detail) throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        var windows: [NSWindow] = []
        for _ in 0..<2 {
            model.toggleDetail(detail, anchor: 300)
            let window = try #require(controller.flyoutWindow)
            settle(controller.window, window)
            #expect(!windows.contains { $0 === window })
            #expect(window.contentView != nil)
            model.closeDetail()
            #expect(controller.flyoutWindow == nil)
            #expect(window.contentView == nil)
            windows.append(window)
        }

        model.toggleDetail(detail, anchor: 300)
        let swapped = try #require(controller.flyoutWindow)
        let other: MenuBarModel.Detail = detail == .global ? .subscriptions : .global
        model.toggleDetail(other, anchor: 300)
        let fresh = try #require(controller.flyoutWindow)
        #expect(fresh !== swapped)
        #expect(swapped.contentView == nil)
        #expect(fresh.contentView != nil)

        controller.closePanel()
        #expect(controller.flyoutWindow == nil)
        #expect(fresh.contentView == nil)
    }

    /// Every open, not just the first, gets a presentation of its own that starts hidden and
    /// runs its fade and slide: no open inherits the last one's.
    @Test func everyOpenStartsItsFlyoutHidden() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        let details: [MenuBarModel.Detail] = [.group("🤖 AI 服务"), .global, .subscriptions, .menu(.core)]
        var shown: [FlyoutPresentation] = []
        for detail in details {
            for _ in 0..<2 {
                model.toggleDetail(detail, anchor: 300)
                let presentation = try #require(controller.flyoutPresentation)
                #expect(!shown.contains { $0 === presentation })
                shown.append(presentation)
                settle(controller.window, controller.flyoutWindow)
                // The flyout's view appeared, so its fade-in from hidden ran this time.
                #expect(presentation.isShown)
                model.closeDetail()
            }
        }
        // A flyout that has not appeared yet is invisible.
        #expect(FlyoutPresentation().isShown == false)
    }

    /// Esc closes the open flyout first, then the panel: for every kind of flyout.
    @Test(arguments: [MenuBarModel.Detail.group("🤖 AI 服务"), .global, .subscriptions, .menu(.core)])
    func escapeClosesTheFlyoutThenThePanel(_ detail: MenuBarModel.Detail) {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        model.toggleDetail(detail, anchor: 300)
        #expect(controller.flyoutWindow != nil)
        #expect(model.detail == detail)
        controller.escape()
        #expect(controller.flyoutWindow == nil)
        #expect(model.detail == nil)
        #expect(controller.isPanelOpen)
        controller.escape()
        #expect(!controller.isPanelOpen)
    }

    private func keyDown(_ characters: String, _ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: 0))
    }

    /// ⌘, asks the panel to open Settings and ⌘Q quits, from the panel or its flyout, as
    /// the bottom menu's rows show; the same keys without ⌘ alone are left to the window.
    /// Nothing settles after a request: the panel would close and open Settings.
    @Test func menuShortcutsWorkInThePanelAndItsFlyout() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        var quits = 0
        controller.quit = { quits += 1 }
        #expect(PanelShortcut.allCases.map(\.label) == ["⌘,", "⌘Q"])

        let flyout = try openFlyout(model, controller)
        #expect(controller.handleKey(try keyDown(",", .command), in: flyout))
        #expect(model.settingsRequests == 1)
        #expect(controller.handleKey(try keyDown("q", .command), in: flyout))
        #expect(quits == 1)

        #expect(controller.handleKey(try keyDown(",", .command), in: controller.window))
        #expect(model.settingsRequests == 2)
        #expect(controller.handleKey(try keyDown("q", .command), in: controller.window))
        #expect(quits == 2)
        #expect(!controller.handleKey(try keyDown("q", []), in: controller.window))
        #expect(!controller.handleKey(try keyDown("q", [.command, .shift]), in: controller.window))
        #expect(!controller.handleKey(try keyDown(",", .option), in: controller.window))
        #expect(model.settingsRequests == 2)
        #expect(quits == 2)
    }

    /// A submenu row opens its flyout in the same system as a group's: beside the panel,
    /// 320pt wide, its first action level with the row, as tall as its actions.
    @Test(arguments: PanelSubmenu.allCases)
    func aSubmenuOpensAsAFlyout(_ submenu: PanelSubmenu) throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model, statusItemX: 600)
        let rowTop = controller.panelFrameInWindow.height - 100
        model.toggleDetail(.menu(submenu), anchor: rowTop)
        let window = try #require(controller.flyoutWindow)
        settle(controller.window, window)
        let flyout = try #require(controller.flyoutPlacement)
        #expect(flyout.side == .right)
        #expect(flyout.panelFrame.width == PanelMetrics.flyoutWidth)
        #expect(
            flyout.panelFrame.height
                == DetailList.topPadding + CGFloat(submenu.actions.count) * PanelMetrics.rowHeight
                + DetailList.bottomPadding)
        #expect(flyout.panelFrame.maxY - DetailList.firstRowTop == controller.window.frame.maxY - insets.top - rowTop)
        #expect(controller.flyoutFrameInWindow?.height == flyout.panelFrame.height)
    }

    @Test func closingThePanelClosesTheFlyout() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        _ = try openFlyout(model, controller)
        controller.closePanel()
        #expect(controller.flyoutWindow == nil)
        #expect(model.detail == nil)
        // Closed, the panel opens no flyout.
        model.toggleDetail(.subscriptions, anchor: 0)
        #expect(controller.flyoutWindow == nil)
    }

    /// A click in the flyout acts there; in the main panel it closes the flyout first; in
    /// either window's transparent room it closes both and goes no further.
    @Test func clicksOutsideTheFlyoutCloseIt() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        var window = try openFlyout(model, controller)
        let flyout = try #require(controller.flyoutFrameInWindow)
        #expect(!controller.handleClick(in: window, at: NSPoint(x: flyout.midX, y: flyout.midY)))
        #expect(controller.flyoutWindow === window)

        let panel = controller.panelFrameInWindow
        #expect(!controller.handleClick(in: controller.window, at: NSPoint(x: panel.midX, y: panel.maxY - 40)))
        #expect(controller.flyoutWindow == nil)
        #expect(controller.isPanelOpen)

        // The next click on a group row opens it again.
        #expect(!controller.handleClick(in: controller.window, at: NSPoint(x: panel.midX, y: panel.maxY - 300)))
        window = try openFlyout(model, controller)
        #expect(controller.handleClick(in: window, at: NSPoint(x: flyout.midX, y: 2)))
        #expect(!controller.isPanelOpen)
        #expect(controller.flyoutWindow == nil)
    }

    enum ScrollArea: String, CaseIterable {
        case groups
        case groupFlyout
        case globalFlyout
        case subscriptionsFlyout
        case submenuFlyout
    }

    /// Every scroll area (the unfolded group list, each flyout's list) shows macOS's
    /// overlay knob while scrolling but never a track behind it. 全局's middle has none
    /// (`PanelMiddleTests.nothingScrollsOutsideRule`).
    @Test(arguments: ScrollArea.allCases)
    func scrollAreasShowAKnobButNoTrack(_ area: ScrollArea) throws {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        let (controller, _) = openController(model)
        // Without animation, so an outgoing middle is already gone.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            switch area {
            case .groups: model.isGroupsExpanded = true
            case .groupFlyout: model.toggleDetail(.group("🎬 Netflix"), anchor: 300)
            case .globalFlyout:
                model.mode = .global
                model.toggleDetail(.global, anchor: 300)
            case .subscriptionsFlyout: model.toggleDetail(.subscriptions, anchor: 300)
            case .submenuFlyout: model.toggleDetail(.menu(.core), anchor: 300)
            }
        }
        settle(controller.window, controller.flyoutWindow)
        let windowView = try #require((controller.flyoutWindow ?? controller.window).contentView)
        let scrollViews = scrollViews(in: windowView)
        #expect(scrollViews.count == 1)
        for scrollView in scrollViews {
            #expect(scrollView.verticalScroller is TracklessScroller)
            #expect(scrollView.scrollerStyle == .overlay)
        }
    }

    /// Every scroll view under `view`, nested ones included.
    private func scrollViews(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { subview in
            [subview].compactMap { $0 as? NSScrollView } + scrollViews(in: subview)
        }
    }
}
