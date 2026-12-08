import AppKit
import DesignSystem
import SwiftUI
import Testing

@testable import MenuBarFeature

@MainActor
struct FlyoutPlacementTests {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    private let maxHeight: CGFloat = 720

    @Test func opensToTheRightWhenSpaceAllows() {
        let main = NSRect(x: 400, y: 300, width: Metrics.panelWidth, height: 320)
        let placement = FlyoutPlacement(
            mainPanelFrame: main,
            rowTop: 520,
            contentHeight: 200,
            maxHeight: maxHeight,
            visibleFrame: screen
        )

        #expect(placement.side == .right)
        #expect(placement.panelFrame.minX == main.maxX + Metrics.flyoutGap)
        #expect(placement.panelFrame.width == Metrics.flyoutWidth)
        #expect(placement.panelFrame.maxY - PanelMetrics.flyoutFirstRowTop == 520)
        #expect(placement.windowInsets.leading == Metrics.flyoutGap)
        #expect(placement.windowInsets.trailing == PanelMetrics.shadowInsets.right)
        #expect(placement.windowFrame.minX == main.maxX)
    }

    @Test func fallsBackToLeftWhenRightLacksRoom() {
        let main = NSRect(x: 1050, y: 300, width: Metrics.panelWidth, height: 320)
        let placement = FlyoutPlacement(
            mainPanelFrame: main,
            rowTop: 520,
            contentHeight: 200,
            maxHeight: maxHeight,
            visibleFrame: screen
        )

        #expect(placement.side == .left)
        #expect(placement.panelFrame.maxX == main.minX - Metrics.flyoutGap)
        #expect(placement.panelFrame.width == Metrics.flyoutWidth)
        #expect(placement.windowInsets.trailing == Metrics.flyoutGap)
        #expect(placement.windowInsets.leading == PanelMetrics.shadowInsets.left)
        #expect(placement.windowFrame.maxX == main.minX)
    }

    @Test func clampsInsideNarrowScreenOnSideWithMoreRoom() {
        let narrow = NSRect(x: 0, y: 0, width: 640, height: 700)
        let mainRightBiased = NSRect(x: 240, y: 200, width: Metrics.panelWidth, height: 300)
        let leftPlacement = FlyoutPlacement(
            mainPanelFrame: mainRightBiased,
            rowTop: 400,
            contentHeight: 180,
            maxHeight: 500,
            visibleFrame: narrow
        )
        #expect(leftPlacement.side == .left)
        #expect(leftPlacement.panelFrame.minX == narrow.minX + Metrics.screenMargin)

        let mainLeftBiased = NSRect(x: 20, y: 200, width: Metrics.panelWidth, height: 300)
        let rightPlacement = FlyoutPlacement(
            mainPanelFrame: mainLeftBiased,
            rowTop: 400,
            contentHeight: 180,
            maxHeight: 500,
            visibleFrame: narrow
        )
        #expect(rightPlacement.side == .right)
        #expect(rightPlacement.panelFrame.maxX == narrow.maxX - Metrics.screenMargin)
    }

    @Test func clampsBottomToScreenMarginAndExpandsRoomHeight() {
        let main = NSRect(x: 400, y: 100, width: Metrics.panelWidth, height: 300)
        let placement = FlyoutPlacement(
            mainPanelFrame: main,
            rowTop: 150,
            contentHeight: 200,
            roomHeight: 350,
            maxHeight: maxHeight,
            visibleFrame: screen
        )

        #expect(placement.openingFrame.minY >= screen.minY + Metrics.screenMargin)
        #expect(placement.panelFrame.maxY == placement.openingFrame.maxY)
        #expect(placement.panelFrame.height >= placement.openingFrame.height)
    }
}
