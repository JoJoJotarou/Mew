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
        // Off screen nothing animates: every fade settles at once, and a laid-out list
        // shows without waiting for the next turn.
        controller.flyoutAnimator = { _, change, settled in
            change()
            settled()
        }
        controller.flyoutHop = { $0() }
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

    /// The card on screen.
    private func cardOnScreen(_ controller: MenuBarController) throws -> NSRect {
        let window = try #require(controller.flyoutWindow)
        return try #require(controller.flyoutFrameInWindow).offsetBy(dx: window.frame.minX, dy: window.frame.minY)
    }

    /// Right of the panel where it fits, else left; its first item level with the clicked row,
    /// its card no taller than its list up to the cap. The window is the whole column on
    /// that side, with the card inside it.
    @Test(arguments: [(600, FlyoutPlacement.Side.right), (1300, .left)] as [(CGFloat, FlyoutPlacement.Side)])
    func theFlyoutOpensBesideTheClickedRow(statusItemX: CGFloat, side: FlyoutPlacement.Side) throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, placement) = openController(model, statusItemX: statusItemX)
        model.toggleDetail(.subscriptions, anchor: 300)
        let window = try #require(controller.flyoutWindow)
        settle(controller.window, window)
        let flyout = try #require(controller.flyoutPlacement)
        let main = controller.window.frame
        let mainTop = main.maxY - insets.top
        #expect(flyout.side == side)
        #expect(window.frame.contains(flyout.windowFrame))
        #expect(window.frame.minX == flyout.windowFrame.minX)
        #expect(window.frame.width == flyout.windowFrame.width)
        #expect(window.frame.minY == Self.thirteenInch.minY + PanelMetrics.screenMargin - insets.bottom)
        #expect(try cardOnScreen(controller) == flyout.panelFrame)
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
    /// group's pick in the panel. A search shortens the card inside its window. Neither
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

    /// Changes a test runs by hand: each lands at once, its end waits for `settleAll()`;
    /// every animation asked for is kept, nil for a change made at once. The turn after a
    /// new list's first frame waits for `hop()`.
    private final class ManualMotion {
        private var pending: [() -> Void] = []
        private var hops: [@MainActor @Sendable () -> Void] = []
        private(set) var animations: [Animation?] = []

        var hasHopPending: Bool { !hops.isEmpty }

        func install(on controller: MenuBarController) {
            controller.flyoutAnimator = { [self] animation, change, settled in
                animations.append(animation)
                change()
                pending.append(settled)
            }
            controller.flyoutHop = { [self] work in hops.append(work) }
        }

        func settleAll() {
            while !pending.isEmpty { pending.removeFirst()() }
        }

        func hop() {
            let due = hops
            hops = []
            for work in due { work() }
        }

        func forget() { animations = [] }
    }

    /// A click on a row: it closes the open list, then the row opens its own, in one turn.
    private func click(
        _ model: MenuBarModel, _ controller: MenuBarController, group: String, anchor: CGFloat
    ) {
        model.panelClickBegan()
        model.toggleDetail(.group(group), anchor: anchor)
        settle(controller.window, controller.flyoutWindow)
    }

    /// The lists in the card, in drawing order, and which of them show.
    private func lists(_ presentation: FlyoutPresentation) -> [(MenuBarModel.Detail, isVisible: Bool)] {
        presentation.lists.map { ($0.detail, $0.isVisible) }
    }

    /// One window serves every list of a panel session: A, B and C swap in it, it never
    /// moves or resizes, and after each swap the card sits level with the new row, as tall
    /// as its list. The same row again closes the list; the window stays for the next one.
    @Test func oneWindowServesEverySwapOfASession() throws {
        let model = MenuBarModel(platform: .mock())
        model.scenario = .manyGroups
        let (controller, _) = openController(model)
        let main = controller.window.frame
        let motion = ManualMotion()
        motion.install(on: controller)
        let swaps: [(String, CGFloat)] = [("🇭🇰 香港节点", 340), ("🇯🇵 日本节点", 368), ("🇸🇬 狮城节点", 200)]
        var window: NSWindow?
        var frame: NSRect?
        for (group, anchor) in swaps {
            click(model, controller, group: group, anchor: anchor)
            motion.hop()
            motion.settleAll()
            settle(controller.window, controller.flyoutWindow)
            let current = try #require(controller.flyoutWindow)
            if let window { #expect(current === window) }
            if let frame { #expect(current.frame == frame) }
            window = current
            frame = current.frame
            #expect(controller.flyoutDetail == .group(group))
            #expect(controller.flyoutPresentation?.detail == .group(group))
            #expect(controller.flyoutPresentation?.lists.map(\.detail) == [.group(group)])
            let placement = try #require(controller.flyoutPlacement)
            #expect(placement.panelFrame.maxY - DetailList.firstRowTop == main.maxY - insets.top - anchor)
            #expect(
                placement.panelFrame.height
                    == FlyoutPlacement.contentHeight(of: .group(group), in: model, cappedAt: 664))
            #expect(try cardOnScreen(controller) == placement.panelFrame)
        }
        model.toggleDetail(.group("🇸🇬 狮城节点"), anchor: 200)
        motion.settleAll()
        #expect(controller.flyoutDetail == nil)
        #expect(controller.flyoutWindow === window)
        #expect(controller.flyoutWindow?.frame == frame)
        #expect(controller.window.frame == main)
    }

    /// A swap first builds the new list, hidden, in the card: the card stays put, still
    /// showing the old list, until the new one has been laid out and the next turn has come.
    /// Only then does anything move.
    @Test func aSwapWaitsForItsListsLayoutAndTheNextTurn() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        let motion = ManualMotion()
        motion.install(on: controller)
        let a = MenuBarModel.Detail.group("🔯 故障转移")
        let b = MenuBarModel.Detail.group("🤖 AI 服务")
        click(model, controller, group: "🔯 故障转移", anchor: 250)
        motion.hop()
        motion.settleAll()
        let presentation = try #require(controller.flyoutPresentation)
        let card = try cardOnScreen(controller)
        let placement = presentation.placement
        motion.forget()

        model.panelClickBegan()
        model.toggleDetail(b, anchor: 362)
        // The close's fade-out, the card kept, then the new list added hidden.
        #expect(motion.animations == [FlyoutPresentation.motion, FlyoutPresentation.motion, nil])
        #expect(!motion.hasHopPending)
        for laidOut in [false, true] {
            if laidOut {
                settle(controller.window, controller.flyoutWindow)
                #expect(motion.hasHopPending)
            }
            #expect(presentation.isShown)
            #expect(presentation.detail == a)
            #expect(presentation.placement == placement)
            #expect(try cardOnScreen(controller) == card)
            #expect(lists(presentation).map(\.0) == [a, b])
            #expect(lists(presentation).map(\.isVisible) == [true, false])
        }
        #expect(motion.animations.count == 3)

        motion.hop()
        #expect(presentation.detail == b)
        #expect(presentation.placement != placement)
        #expect(try cardOnScreen(controller) == controller.flyoutPlacement?.panelFrame)
    }

    /// Once its list is laid out, a swap glides the card with a spring and fades its lists
    /// through, the card staying shown. The rows drift with the glide: B's row is below A's,
    /// so A's list drifts up as it leaves and B's rises into place. A leaves the card once
    /// its fade has settled.
    @Test func aSwapGlidesTheCardAndFadesItsListsThrough() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        let motion = ManualMotion()
        motion.install(on: controller)
        let a = MenuBarModel.Detail.group("🔯 故障转移")
        let b = MenuBarModel.Detail.group("🤖 AI 服务")
        click(model, controller, group: "🔯 故障转移", anchor: 250)
        motion.hop()
        motion.settleAll()
        let presentation = try #require(controller.flyoutPresentation)
        #expect(presentation.isShown)

        click(model, controller, group: "🤖 AI 服务", anchor: 362)
        #expect(presentation.lists.map(\.offset) == [0, FlyoutPresentation.drift])
        motion.forget()
        motion.hop()
        // The glide, the old list's fade-out, the new one's fade-in.
        #expect(
            motion.animations == [FlyoutPresentation.swapMotion, FlyoutPresentation.listOut, FlyoutPresentation.listIn])
        #expect(presentation.isShown)
        #expect(presentation.detail == b)
        #expect(lists(presentation).map(\.0) == [a, b])
        #expect(lists(presentation).map(\.isVisible) == [false, true])
        #expect(presentation.lists.map(\.offset) == [-FlyoutPresentation.drift, 0])
        #expect(try cardOnScreen(controller) == controller.flyoutPlacement?.panelFrame)
        motion.settleAll()
        #expect(presentation.isShown)
        #expect(presentation.lists.map(\.detail) == [b])
        #expect(try cardOnScreen(controller) == controller.flyoutPlacement?.panelFrame)

        #expect(FlyoutPresentation.listOut == .easeOut(duration: 0.1))
        #expect(PanelMotion.swap == .snappy(duration: 0.3))
    }

    /// A→B→A while A is still fading out: A is still in the card, built, so it comes back
    /// at once, with no wait for a layout or the next turn; B leaves the other way, down,
    /// as A's row is above B's.
    @Test func swappingBackToAListStillLeavingAnimatesAtOnce() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        let motion = ManualMotion()
        motion.install(on: controller)
        let a = MenuBarModel.Detail.group("🔯 故障转移")
        let b = MenuBarModel.Detail.group("🤖 AI 服务")
        click(model, controller, group: "🔯 故障转移", anchor: 250)
        motion.hop()
        motion.settleAll()
        let presentation = try #require(controller.flyoutPresentation)
        let first = presentation.placement
        click(model, controller, group: "🤖 AI 服务", anchor: 362)
        motion.hop()
        #expect(lists(presentation).map(\.isVisible) == [false, true])
        motion.forget()

        click(model, controller, group: "🔯 故障转移", anchor: 250)
        #expect(!motion.hasHopPending)
        #expect(
            motion.animations == [
                FlyoutPresentation.motion, FlyoutPresentation.motion, nil,
                FlyoutPresentation.swapMotion, FlyoutPresentation.listOut, FlyoutPresentation.listIn,
            ])
        #expect(presentation.detail == a)
        #expect(presentation.placement == first)
        #expect(lists(presentation).map(\.0) == [a, b])
        #expect(lists(presentation).map(\.isVisible) == [true, false])
        #expect(presentation.lists.map(\.offset) == [0, FlyoutPresentation.drift])
        // A's first fade-out ends late: A stays; B's ends and B goes.
        motion.settleAll()
        #expect(presentation.lists.map(\.detail) == [a])
        #expect(try cardOnScreen(controller) == first?.panelFrame)
    }

    /// Quick clicks down the rows retarget the one card: it ends on the last list, at its
    /// row, whatever order the earlier changes settle in; a list replaced while still being
    /// built never shows. Closing the panel mid-swap takes the window away at once, and late
    /// fades and turns find nothing to change.
    @Test func rapidSwapsEndOnTheLast() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        let motion = ManualMotion()
        motion.install(on: controller)
        let groups = ["🔯 故障转移", "🤖 AI 服务", "📺 流媒体", "📲 Telegram"]
        click(model, controller, group: groups[0], anchor: 250)
        motion.hop()
        motion.settleAll()
        let presentation = try #require(controller.flyoutPresentation)
        let window = controller.flyoutWindow
        for (index, group) in groups.enumerated().dropFirst() {
            click(model, controller, group: group, anchor: 250 + CGFloat(index) * 28)
            #expect(controller.flyoutWindow === window)
            #expect(presentation.detail == .group(groups[0]))
            #expect(lists(presentation).map(\.0) == [.group(groups[0]), .group(group)])
            #expect(lists(presentation).map(\.isVisible) == [true, false])
        }
        #expect(motion.hasHopPending)
        motion.hop()
        #expect(presentation.detail == .group("📲 Telegram"))
        #expect(presentation.lists.map(\.detail) == [.group(groups[0]), .group("📲 Telegram")])
        motion.settleAll()
        settle(controller.window, window)
        #expect(presentation.detail == .group("📲 Telegram"))
        #expect(presentation.lists.map(\.detail) == [.group("📲 Telegram")])
        #expect(presentation.isShown)
        let main = controller.panelFrameOnScreen
        let last = FlyoutPlacement(
            mainPanelFrame: main, rowTop: main.maxY - 334,
            contentHeight: FlyoutPlacement.contentHeight(of: .group("📲 Telegram"), in: model, cappedAt: 664),
            maxHeight: 664, visibleFrame: Self.thirteenInch)
        #expect(controller.flyoutPlacement == last)
        #expect(try cardOnScreen(controller) == last.panelFrame)

        for (index, group) in groups.prefix(3).enumerated() {
            click(model, controller, group: group, anchor: 250 + CGFloat(index) * 28)
        }
        let open = try #require(controller.flyoutWindow)
        controller.closePanel()
        #expect(controller.flyoutWindow == nil)
        #expect(open.contentView == nil)
        #expect(presentation.detail == nil)
        motion.hop()
        motion.settleAll()
        #expect(presentation.detail == nil)
        #expect(presentation.lists.isEmpty)
        #expect(controller.flyoutWindow == nil)
    }

    /// Reduce Motion drops the slide, the glide and the lists' drift: the card jumps to the
    /// new row while the lists still fade through.
    @Test func reduceMotionSwapsWithoutTheGlide() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        controller.reduceMotion = { true }
        let motion = ManualMotion()
        motion.install(on: controller)
        click(model, controller, group: "🔯 故障转移", anchor: 250)
        motion.hop()
        motion.settleAll()
        click(model, controller, group: "🤖 AI 服务", anchor: 362)
        motion.forget()
        motion.hop()
        #expect(motion.animations == [nil, FlyoutPresentation.listOut, FlyoutPresentation.listIn])
        #expect(controller.flyoutPresentation?.lists.map(\.offset) == [0, 0])
        #expect(try cardOnScreen(controller) == controller.flyoutPlacement?.panelFrame)
        motion.settleAll()
        #expect(controller.flyoutPresentation?.detail == .group("🤖 AI 服务"))

        #expect(FlyoutView.slide(side: .left, reduceMotion: true) == 0)
        #expect(FlyoutView.slide(side: .right, reduceMotion: true) == 0)
        #expect(FlyoutView.slide(side: .left, reduceMotion: false) == FlyoutView.slideDistance)
        #expect(FlyoutView.slide(side: .right, reduceMotion: false) == -FlyoutView.slideDistance)
    }

    /// However a list closes - on its own, by a swap or with the panel - its rows leave the
    /// window: once the card has faded, the window holds no card, so nothing in it follows
    /// the model. Closing the panel drops the window's content altogether.
    @Test(arguments: [MenuBarModel.Detail.group("🤖 AI 服务"), .global, .subscriptions, .menu(.core)])
    func aClosedFlyoutHoldsNothingBoundToTheModel(_ detail: MenuBarModel.Detail) throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        model.toggleDetail(detail, anchor: 300)
        let window = try #require(controller.flyoutWindow)
        let presentation = try #require(controller.flyoutPresentation)
        settle(controller.window, window)
        #expect(presentation.detail == detail)
        #expect(window.contentView.map(scrollViews(in:))?.count == 1)
        model.closeDetail()
        settle(controller.window, window)
        #expect(controller.flyoutDetail == nil)
        #expect(presentation.detail == nil)
        #expect(presentation.placement == nil)
        #expect(presentation.lists.isEmpty)
        let content = try #require(window.contentView)
        #expect(scrollViews(in: content).isEmpty)

        model.toggleDetail(detail, anchor: 300)
        let other: MenuBarModel.Detail = detail == .global ? .subscriptions : .global
        model.toggleDetail(other, anchor: 300)
        settle(controller.window, window)
        #expect(controller.flyoutWindow === window)
        #expect(presentation.detail == other)
        settle(controller.window, window)
        #expect(scrollViews(in: content).count == 1)

        controller.closePanel()
        #expect(controller.flyoutWindow == nil)
        #expect(window.contentView == nil)
        #expect(presentation.detail == nil)
        #expect(presentation.lists.isEmpty)
    }

    /// Every open after the card has gone puts it in place at once, hidden, with its list;
    /// once the list has been laid out, the next turn fades the card in. Every close fades
    /// it out and lets go of its list.
    @Test func everyOpenFadesTheCardIn() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        let motion = ManualMotion()
        motion.install(on: controller)
        let details: [MenuBarModel.Detail] = [.group("🤖 AI 服务"), .global, .subscriptions, .menu(.core)]
        for detail in details {
            for _ in 0..<2 {
                motion.forget()
                model.toggleDetail(detail, anchor: 300)
                let presentation = try #require(controller.flyoutPresentation)
                #expect(motion.animations == [nil])
                #expect(!motion.hasHopPending)
                #expect(!presentation.isShown)
                #expect(presentation.detail == nil)
                #expect(presentation.placement != nil)
                #expect(lists(presentation).map(\.0) == [detail])
                #expect(lists(presentation).map(\.isVisible) == [false])
                settle(controller.window, controller.flyoutWindow)
                #expect(!presentation.isShown)
                #expect(motion.hasHopPending)
                motion.hop()
                #expect(motion.animations == [nil, FlyoutPresentation.motion])
                #expect(presentation.isShown)
                #expect(presentation.detail == detail)
                #expect(lists(presentation).map(\.isVisible) == [true])
                motion.settleAll()
                settle(controller.window, controller.flyoutWindow)
                motion.forget()
                model.closeDetail()
                #expect(motion.animations == [FlyoutPresentation.motion])
                #expect(!presentation.isShown)
                #expect(presentation.detail == detail)
                motion.settleAll()
                #expect(presentation.detail == nil)
                #expect(presentation.lists.isEmpty)
            }
        }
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
        #expect(controller.flyoutDetail == nil)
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

    /// A click on the flyout's card acts there; in the main panel it closes the flyout first;
    /// in either window's transparent room it closes both and goes no further.
    @Test func clicksOutsideTheFlyoutCloseIt() throws {
        let model = MenuBarModel(platform: .mock())
        let (controller, _) = openController(model)
        var window = try openFlyout(model, controller)
        let flyout = try #require(controller.flyoutFrameInWindow)
        #expect(!controller.handleClick(in: window, at: NSPoint(x: flyout.midX, y: flyout.midY)))
        #expect(controller.flyoutWindow === window)

        let panel = controller.panelFrameInWindow
        #expect(!controller.handleClick(in: controller.window, at: NSPoint(x: panel.midX, y: panel.maxY - 40)))
        #expect(controller.flyoutDetail == nil)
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
