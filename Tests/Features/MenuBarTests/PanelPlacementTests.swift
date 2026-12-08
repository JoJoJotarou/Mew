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
}
