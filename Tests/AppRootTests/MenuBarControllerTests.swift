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
        // Off screen nothing animates: every fade settles at once.
        controller.flyoutAnimator = { change, settled in
            change()
            settled()
        }
        controller.fadeLayer = { layer, opacity, settled in
            layer.opacity = opacity
            settled()
        }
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

    /// Fades a test runs by hand: each change lands at once, its end waits for `settleAll()`.
    private final class ManualFades {
        private var pending: [() -> Void] = []

        func install(on controller: MenuBarController) {
            controller.flyoutAnimator = { [self] change, settled in
                change()
                pending.append(settled)
            }
            controller.fadeLayer = { [self] layer, opacity, settled in
                layer.opacity = opacity
                pending.append(settled)
            }
        }

        /// Ends the fades running now; those they start keep running.
        func settleRunning() {
            let running = pending
            pending = []
            for finish in running { finish() }
        }

        func settleAll() {
            while !pending.isEmpty { pending.removeFirst()() }
        }
    }

    /// A click on another group's row swaps the flyout: the new window comes in above the
    /// old one, whose view keeps still while its window's mask fades it out, all but where
    /// the new one lies, which fades after; once the fades end it leaves with no content. A flyout closed
    /// earlier (Esc, then a row) fades on its own and holds nothing.
    @Test func aSwapFadesTheOldFlyoutUnderTheNewOne() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        let fades = ManualFades()
        fades.install(on: controller)
        let old = try openFlyout(model, controller, group: "🔯 故障转移", anchor: 250)
        let oldPresentation = try #require(controller.flyoutPresentation)

        // A click closes the open list, then its row opens its own, in one turn.
        model.panelClickBegan()
        model.toggleDetail(.group("🤖 AI 服务"), anchor: 362)
        let new = try #require(controller.flyoutWindow)
        let newFrame = try #require(controller.flyoutPlacement).panelFrame
        settle(controller.window, old, new)
        #expect(controller.flyoutWindows == [old, new])
        #expect(old.contentView != nil)
        #expect(old.ignoresMouseEvents)
        #expect(oldPresentation.isHeld)
        let mask = try #require(controller.heldMask(of: old))
        #expect(mask.area == newFrame)
        #expect(mask.held == 1)
        #expect(mask.rest == 0)

        // Once the rest has faded (the new flyout is in), the held area fades under it.
        fades.settleRunning()
        #expect(controller.flyoutWindows == [old, new])
        #expect(controller.heldMask(of: old)?.held == 0)
        fades.settleAll()
        #expect(controller.flyoutWindows == [new])
        #expect(old.contentView == nil)
        #expect(new.contentView != nil)

        model.closeDetail()
        settle(controller.window)
        model.toggleDetail(.group("🔯 故障转移"), anchor: 250)
        #expect(controller.flyoutWindows == [new, try #require(controller.flyoutWindow)])
        #expect(controller.heldMask(of: new) == nil)
        fades.settleAll()
        #expect(new.contentView == nil)
        #expect(controller.flyoutWindows.count == 1)
    }

    /// Quick clicks down the rows: each new flyout comes in on top, the one it replaced
    /// holds under it, and older ones let go of their held area. Once the fades end, one
    /// window is left; closing the panel mid-swap takes every window away at once.
    @Test func rapidSwapsLeaveOneWindow() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        let fades = ManualFades()
        fades.install(on: controller)
        let groups = ["🔯 故障转移", "🤖 AI 服务", "📺 流媒体", "📲 Telegram"]
        var windows: [NSWindow] = []
        for (index, group) in groups.enumerated() {
            model.panelClickBegan()
            model.toggleDetail(.group(group), anchor: 250 + CGFloat(index) * 28)
            let window = try #require(controller.flyoutWindow)
            windows.append(window)
            settle(controller.window, window)
            #expect(controller.flyoutWindows == windows)
            if index > 0 {
                #expect(controller.heldMask(of: windows[index - 1])?.held == 1)
            }
            for older in windows.dropLast(2) {
                #expect(controller.heldMask(of: older)?.held == 0)
            }
        }
        fades.settleAll()
        #expect(controller.flyoutWindows == [windows[3]])
        #expect(windows.dropLast().allSatisfy { $0.contentView == nil })

        for (index, group) in groups.prefix(3).enumerated() {
            model.panelClickBegan()
            model.toggleDetail(.group(group), anchor: 250 + CGFloat(index) * 28)
            settle(controller.window, controller.flyoutWindow)
        }
        #expect(controller.flyoutWindows.count == 4)
        let open = controller.flyoutWindows
        controller.closePanel()
        #expect(controller.flyoutWindows.isEmpty)
        #expect(open.allSatisfy { $0.contentView == nil })
        // Fades that end after the panel closed find nothing left to take away.
        fades.settleAll()
        #expect(controller.flyoutWindows.isEmpty)
    }

    /// Reduce Motion drops the slide but keeps the fades: a swap still holds the old
    /// flyout under the new one and fades it out, no cut; neither flyout moves.
    @Test func reduceMotionSwapsWithAFadeButNoSlide() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        let fades = ManualFades()
        fades.install(on: controller)
        let old = try openFlyout(model, controller, group: "🔯 故障转移", anchor: 250)
        model.panelClickBegan()
        model.toggleDetail(.group("🤖 AI 服务"), anchor: 362)
        let new = try #require(controller.flyoutWindow)
        #expect(controller.flyoutWindows == [old, new])
        #expect(controller.heldMask(of: old)?.held == 1)
        #expect(old.contentView != nil)
        fades.settleAll()
        #expect(controller.flyoutWindows == [new])
        #expect(old.contentView == nil)

        for side in [FlyoutPlacement.Side.left, .right] {
            for isHeld in [false, true] {
                #expect(FlyoutView.slide(side: side, isShown: false, isHeld: isHeld, reduceMotion: true) == 0)
            }
            #expect(FlyoutView.slide(side: side, isShown: false, isHeld: false, reduceMotion: false) != 0)
            #expect(FlyoutView.slide(side: side, isShown: true, isHeld: false, reduceMotion: false) == 0)
        }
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
                == DetailList.topPadding + CGFloat(submenu.actions(in: model).count) * PanelMetrics.rowHeight
                + CGFloat(submenu.sections(in: model).count - 1) * DetailList.sectionDividerHeight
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
