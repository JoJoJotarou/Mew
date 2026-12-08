import AppKit
import DesignSystem
import Testing

@testable import MenuBarFeature

@MainActor
struct PanelPlacementTests {
    private let insets = PanelMetrics.shadowInsets
    private static let thirteenInch = NSRect(x: 0, y: 0, width: 1470, height: 830)
    private static let twentyFourInch = NSRect(x: 0, y: 0, width: 2240, height: 1190)

    private func makePlacement(
        visibleFrame: NSRect,
        statusItemX: CGFloat = 1000,
        statusItemY: CGFloat? = nil
    ) -> PanelPlacement {
        PanelPlacement(
            statusItemFrame: NSRect(x: statusItemX, y: statusItemY ?? visibleFrame.maxY, width: 24, height: 24),
            visibleFrame: visibleFrame
        )
    }

    @Test func centersUnderStatusItemWithFivePointGap() {
        let placement = makePlacement(visibleFrame: Self.thirteenInch, statusItemX: 1000)
        #expect(placement.panelTopLeft.x == 1012 - Metrics.panelWidth / 2)
        #expect(placement.panelTopLeft.y == Self.thirteenInch.maxY - 5)
        #expect(placement.windowTopLeft.x == placement.panelTopLeft.x - insets.left)
        #expect(placement.windowTopLeft.y == placement.panelTopLeft.y + insets.top)
    }

    @Test func clampsToLeftAndRightScreenMargins() {
        let leftEdge = makePlacement(visibleFrame: Self.thirteenInch, statusItemX: 10)
        #expect(leftEdge.panelTopLeft.x == Self.thirteenInch.minX + Metrics.screenMargin)

        let rightEdge = makePlacement(visibleFrame: Self.thirteenInch, statusItemX: 1450)
        #expect(rightEdge.panelTopLeft.x + Metrics.panelWidth == Self.thirteenInch.maxX - Metrics.screenMargin)
    }

    @Test func capsHeightAtEightyPercentAndRoomBelowStatusItem() {
        #expect(makePlacement(visibleFrame: Self.thirteenInch).maxPanelHeight == 830 * 0.8)
        #expect(makePlacement(visibleFrame: Self.twentyFourInch).maxPanelHeight == 1190 * 0.8)

        let lowItem = makePlacement(visibleFrame: Self.twentyFourInch, statusItemY: 700)
        #expect(lowItem.maxPanelHeight == 700 - PanelPlacement.gap - Metrics.screenMargin)

        let oddHeight = makePlacement(visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 801))
        #expect(oddHeight.maxPanelHeight == 801 * 0.8)
    }

    @Test func clampsMaxHeightToZeroWhenNoRoomBelowStatusItem() {
        let tooLow = makePlacement(visibleFrame: Self.thirteenInch, statusItemY: 5)
        #expect(tooLow.maxPanelHeight == 0)
    }

    @Test func topRightAnchorsAtRightMarginBelowMenuBar() {
        let placement = PanelPlacement.topRight(visibleFrame: Self.thirteenInch)
        #expect(placement.panelTopLeft.x + Metrics.panelWidth == Self.thirteenInch.maxX - Metrics.screenMargin)
        #expect(placement.panelTopLeft.y == Self.thirteenInch.maxY - PanelPlacement.gap)
        #expect(placement.windowTopLeft.x == placement.panelTopLeft.x - insets.left)
        #expect(placement.windowTopLeft.y == placement.panelTopLeft.y + insets.top)
        #expect(placement.maxPanelHeight == 830 * 0.8)
    }

    @Test func resolveUsesStatusItemWhenVisibleOnTargetScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1470, height: 867)
        let statusFrame = NSRect(x: 1120, y: 830, width: 24, height: 37)
        let resolved = PanelPlacement.resolve(
            statusItemFrame: statusFrame,
            isStatusItemVisible: true,
            statusItemMatchesScreen: true,
            visibleFrame: Self.thirteenInch,
            screenFrame: screen
        )
        let expected = PanelPlacement(statusItemFrame: statusFrame, visibleFrame: Self.thirteenInch)
        #expect(resolved == expected)
    }

    @Test func resolveFallsBackToTopRightWhenNotchHiddenCollapsedOrOnOtherDisplay() {
        let screen = NSRect(x: 0, y: 0, width: 1470, height: 867)
        let expected = PanelPlacement.topRight(visibleFrame: Self.thirteenInch)

        // Status item hidden behind notch (occlusionState not visible).
        #expect(
            PanelPlacement.resolve(
                statusItemFrame: NSRect(x: 1120, y: 830, width: 24, height: 37),
                isStatusItemVisible: false,
                statusItemMatchesScreen: true,
                visibleFrame: Self.thirteenInch,
                screenFrame: screen
            ) == expected
        )

        // Status item frame collapsed near top-left Apple menu (x = 0).
        #expect(
            PanelPlacement.resolve(
                statusItemFrame: NSRect(x: 0, y: 830, width: 24, height: 37),
                isStatusItemVisible: true,
                statusItemMatchesScreen: true,
                visibleFrame: Self.thirteenInch,
                screenFrame: screen
            ) == expected
        )

        // Status item frame collapsed to zero size or bottom of screen.
        #expect(
            PanelPlacement.resolve(
                statusItemFrame: NSRect(x: 1120, y: 830, width: 0, height: 0),
                isStatusItemVisible: true,
                statusItemMatchesScreen: true,
                visibleFrame: Self.thirteenInch,
                screenFrame: screen
            ) == expected
        )
        #expect(
            PanelPlacement.resolve(
                statusItemFrame: NSRect(x: 1120, y: 0, width: 24, height: 24),
                isStatusItemVisible: true,
                statusItemMatchesScreen: true,
                visibleFrame: Self.thirteenInch,
                screenFrame: screen
            ) == expected
        )

        // Global shortcut pressed while cursor is on another display.
        #expect(
            PanelPlacement.resolve(
                statusItemFrame: NSRect(x: 1120, y: 830, width: 24, height: 37),
                isStatusItemVisible: true,
                statusItemMatchesScreen: false,
                visibleFrame: Self.thirteenInch,
                screenFrame: screen
            ) == expected
        )

        // Missing status item frame.
        #expect(
            PanelPlacement.resolve(
                statusItemFrame: nil,
                isStatusItemVisible: false,
                statusItemMatchesScreen: false,
                visibleFrame: Self.thirteenInch,
                screenFrame: screen
            ) == expected
        )
    }

    @Test func resolveHandlesNotchedDisplaysAndNegativeOriginSecondaryMonitors() {
        // Notched display: status item inside auxiliaryTopRightArea anchors under the icon,
        // while an item behind or left of the camera housing falls back to topRight.
        let notchedScreen = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let notchedVisible = NSRect(x: 0, y: 0, width: 1512, height: 945)
        let rightStrip = NSRect(x: 860, y: 945, width: 652, height: 37)

        let visibleItem = NSRect(x: 1180, y: 945, width: 24, height: 37)
        #expect(
            PanelPlacement.resolve(
                statusItemFrame: visibleItem,
                isStatusItemVisible: true,
                statusItemMatchesScreen: true,
                visibleFrame: notchedVisible,
                screenFrame: notchedScreen,
                auxiliaryTopRightArea: rightStrip
            ) == PanelPlacement(statusItemFrame: visibleItem, visibleFrame: notchedVisible)
        )

        let behindNotch = NSRect(x: 740, y: 945, width: 24, height: 37)
        #expect(
            PanelPlacement.resolve(
                statusItemFrame: behindNotch,
                isStatusItemVisible: true,
                statusItemMatchesScreen: true,
                visibleFrame: notchedVisible,
                screenFrame: notchedScreen,
                auxiliaryTopRightArea: rightStrip
            ) == PanelPlacement.topRight(visibleFrame: notchedVisible)
        )

        // Secondary display positioned to the left of main (negative X coordinates).
        let leftMonitor = NSRect(x: -1920, y: 0, width: 1920, height: 1080)
        let leftVisible = NSRect(x: -1920, y: 0, width: 1920, height: 1055)
        let validLeftItem = NSRect(x: -320, y: 1055, width: 24, height: 25)
        #expect(
            PanelPlacement.resolve(
                statusItemFrame: validLeftItem,
                isStatusItemVisible: true,
                statusItemMatchesScreen: true,
                visibleFrame: leftVisible,
                screenFrame: leftMonitor
            ) == PanelPlacement(statusItemFrame: validLeftItem, visibleFrame: leftVisible)
        )

        let collapsedLeftItem = NSRect(x: -1920, y: 1055, width: 24, height: 25)
        #expect(
            PanelPlacement.resolve(
                statusItemFrame: collapsedLeftItem,
                isStatusItemVisible: true,
                statusItemMatchesScreen: true,
                visibleFrame: leftVisible,
                screenFrame: leftMonitor
            ) == PanelPlacement.topRight(visibleFrame: leftVisible)
        )
    }
}
