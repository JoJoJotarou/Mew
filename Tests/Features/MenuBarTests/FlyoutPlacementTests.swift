import AppKit
import SwiftUI
import Testing

@testable import MenuBarFeature

/// Where a flyout goes beside the main panel, on the two test screens.
@MainActor
struct FlyoutPlacementTests {
    private let gap = PanelMetrics.flyoutGap
    private let margin = PanelMetrics.screenMargin
    private let shortList: CGFloat = 184
    private let longList: CGFloat = 1300

    /// The main panel under a status item `fromRight` points in from the screen's right.
    private func mainPanel(on screen: TestScreen, fromRight: CGFloat = 170, height: CGFloat = 449) -> NSRect {
        let visible = screen.visibleFrame
        let x = min(visible.maxX - fromRight - PanelMetrics.width / 2, visible.maxX - margin - PanelMetrics.width)
        return NSRect(
            x: max(x, visible.minX + margin), y: screen.panelTop - height, width: PanelMetrics.width, height: height)
    }

    private func place(
        _ main: NSRect, on screen: TestScreen, rowTop: CGFloat, contentHeight: CGFloat
    ) -> FlyoutPlacement {
        FlyoutPlacement(
            mainPanelFrame: main, rowTop: rowTop, contentHeight: contentHeight, maxHeight: screen.cap,
            visibleFrame: screen.visibleFrame)
    }

    /// Right of the panel, like a macOS submenu, the gap apart and 320pt wide; the window's
    /// shadow room stops at the gap, so it never covers the main panel.
    @Test(arguments: TestScreen.allCases)
    func rightOfThePanelWhenItFits(_ screen: TestScreen) throws {
        let main = mainPanel(on: screen, fromRight: 600)
        let placement = place(main, on: screen, rowTop: main.maxY - 300, contentHeight: shortList)
        #expect(placement.side == .right)
        #expect(placement.panelFrame.minX == main.maxX + gap)
        #expect(placement.panelFrame.width == 320)
        #expect(placement.windowFrame.minX == main.maxX)
        #expect(placement.windowInsets.trailing == PanelMetrics.shadowInsets.right)
        #expect(placement.windowFrame.contains(placement.panelFrame))

        // Just enough room on the right still opens there.
        let tight = main.offsetBy(
            dx: screen.visibleFrame.maxX - margin - PanelMetrics.flyoutWidth - gap - main.maxX, dy: 0)
        #expect(place(tight, on: screen, rowTop: tight.maxY - 300, contentHeight: shortList).side == .right)
    }

    /// A panel too close to the screen's right edge for a flyout there (the usual spot,
    /// under a status item) gets it on its left.
    @Test(arguments: TestScreen.allCases)
    func leftOnlyWhenTheRightLacksRoom(_ screen: TestScreen) throws {
        let main = mainPanel(on: screen)
        try #require(main.maxX + gap + PanelMetrics.flyoutWidth > screen.visibleFrame.maxX - margin)
        let placement = place(main, on: screen, rowTop: main.maxY - 300, contentHeight: shortList)
        #expect(placement.side == .left)
        #expect(placement.panelFrame.maxX == main.minX - gap)
        #expect(placement.panelFrame.width == PanelMetrics.flyoutWidth)
        #expect(placement.windowFrame.maxX == main.minX)
        #expect(placement.windowInsets.leading == PanelMetrics.shadowInsets.left)
    }

    /// With room on neither side, it takes the roomier side and stays inside the screen.
    @Test func aNarrowScreenKeepsItOnScreen() {
        let visible = NSRect(x: 0, y: 0, width: 800, height: 830)
        let main = NSRect(x: 300, y: 300, width: PanelMetrics.width, height: 500)
        let placement = FlyoutPlacement(
            mainPanelFrame: main, rowTop: 700, contentHeight: shortList, maxHeight: 664, visibleFrame: visible)
        #expect(placement.side == .left)
        #expect(placement.panelFrame.minX == visible.minX + margin)
        #expect(visible.contains(placement.panelFrame))
    }

    /// The first item's top is level with the clicked row's top.
    @Test(arguments: TestScreen.allCases)
    func theHeaderLinesUpWithTheClickedRow(_ screen: TestScreen) {
        let main = mainPanel(on: screen)
        let rowTop = main.maxY - 285
        let placement = place(main, on: screen, rowTop: rowTop, contentHeight: shortList)
        #expect(placement.panelFrame.maxY - DetailList.firstRowTop == rowTop)
    }

    /// A list too long to hang below its row moves up until its bottom meets the margin;
    /// a row at the very top never pushes it above the visible frame.
    @Test(arguments: TestScreen.allCases)
    func itStaysInsideTheVisibleFrame(_ screen: TestScreen) {
        let visible = screen.visibleFrame
        let main = mainPanel(on: screen, height: screen.cap)
        let low = place(main, on: screen, rowTop: main.maxY - 400, contentHeight: longList)
        #expect(low.panelFrame.minY == visible.minY + margin)
        #expect(low.panelFrame.maxY > main.maxY - 400 + DetailList.firstRowTop)
        #expect(low.panelFrame.height == screen.cap)
        let high = place(main, on: screen, rowTop: visible.maxY - 2, contentHeight: shortList)
        #expect(high.panelFrame.maxY == visible.maxY)
        for placement in [low, high] {
            #expect(visible.contains(placement.panelFrame))
        }
    }

    /// A long list takes the cap and scrolls; a short one takes its own height.
    @Test(arguments: TestScreen.allCases)
    func itsHeightIsTheListsUpToTheCap(_ screen: TestScreen) {
        let main = mainPanel(on: screen)
        let long = place(main, on: screen, rowTop: main.maxY - 300, contentHeight: longList)
        #expect(long.panelFrame.height == screen.cap)
        let short = place(main, on: screen, rowTop: main.maxY - 300, contentHeight: shortList)
        #expect(short.panelFrame.height == shortList)
        #expect(
            short.windowFrame.height == shortList + PanelMetrics.shadowInsets.top + PanelMetrics.shadowInsets.bottom)
    }
}
