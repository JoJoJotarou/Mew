import AppKit
import SwiftUI

/// Where a flyout's card goes, in screen coordinates. Pure geometry; the card is drawn in
/// the column window (`columnFrame(mainPanelFrame:mainPanelTop:visibleFrame:)`), which
/// never changes while it is visible.
///
/// - Side: right of the main panel, like a macOS submenu, or left when the right lacks
///   room; `PanelMetrics.flyoutGap` apart, shape to shape. With room on neither side (a
///   very narrow screen), the side with more room, pushed back inside the visible frame.
/// - Width: `PanelMetrics.flyoutWidth`, narrower than the panel.
/// - Height: its list's, up to the same cap as the main panel.
/// - Top: its first item level with the row that opened it, like a macOS submenu, then
///   moved up as far as it must to stay inside the visible frame.
///
/// A window around one card (`windowFrame`, and the column) adds room for the shadow on
/// every side but the one facing the main panel, where it stops at the gap: it never covers the main panel's edge, so no click meant
/// for the main panel lands in the flyout's transparent room.
public struct FlyoutPlacement: Equatable, Sendable {
    public enum Side: Equatable, Sendable {
        case left
        case right
    }

    public let side: Side
    /// The top of the row that opened it, on screen.
    public let rowTop: CGFloat
    /// The flyout itself, without its shadow.
    public let panelFrame: NSRect
    /// The window: `panelFrame` plus `windowInsets`.
    public let windowFrame: NSRect
    /// The room for the shadow on each side of the flyout, inside its window.
    public let windowInsets: EdgeInsets

    /// `mainPanelFrame` is the main panel's shape on screen; `rowTop` the top of the row
    /// that opened the flyout; `contentHeight` the flyout's list, already shrunk to whole
    /// rows when the cap cuts into it (`contentHeight(of:in:cappedAt:)`); `maxHeight` the
    /// main panel's cap on this screen, which no flyout may exceed.
    public init(
        mainPanelFrame: NSRect,
        rowTop: CGFloat,
        contentHeight: CGFloat,
        maxHeight: CGFloat,
        visibleFrame: NSRect
    ) {
        let width = PanelMetrics.flyoutWidth
        let (side, x) = Self.column(beside: mainPanelFrame, in: visibleFrame)
        self.side = side
        self.rowTop = rowTop

        let height = min(contentHeight, maxHeight)
        var top = min(rowTop + DetailList.firstRowTop, visibleFrame.maxY)
        top = max(top, visibleFrame.minY + PanelMetrics.screenMargin + height)
        panelFrame = NSRect(x: x, y: top - height, width: width, height: height)

        windowInsets = Self.windowInsets(side: side)
        windowFrame = NSRect(
            x: panelFrame.minX - windowInsets.leading,
            y: panelFrame.minY - windowInsets.bottom,
            width: width + windowInsets.leading + windowInsets.trailing,
            height: height + windowInsets.top + windowInsets.bottom
        )
    }

    /// The side the flyouts take beside `mainPanelFrame`, and their left edge.
    static func column(beside mainPanelFrame: NSRect, in visibleFrame: NSRect) -> (Side, CGFloat) {
        let width = PanelMetrics.flyoutWidth
        let gap = PanelMetrics.flyoutGap
        let margin = PanelMetrics.screenMargin
        let roomRight = visibleFrame.maxX - margin - (mainPanelFrame.maxX + gap)
        let roomLeft = mainPanelFrame.minX - gap - (visibleFrame.minX + margin)
        let side: Side =
            if roomRight >= width {
                .right
            } else if roomLeft >= width {
                .left
            } else {
                roomRight >= roomLeft ? .right : .left
            }
        let x =
            side == .right
            ? min(mainPanelFrame.maxX + gap, visibleFrame.maxX - margin - width)
            : max(mainPanelFrame.minX - gap - width, visibleFrame.minX + margin)
        return (side, x)
    }

    static func windowInsets(side: Side) -> EdgeInsets {
        let shadow = PanelMetrics.shadowInsets
        let gap = PanelMetrics.flyoutGap
        return EdgeInsets(
            top: shadow.top,
            leading: side == .right ? min(shadow.left, gap) : shadow.left,
            bottom: shadow.bottom,
            trailing: side == .left ? min(shadow.right, gap) : shadow.right
        )
    }

    /// The one window every flyout of a panel session is drawn in, on screen: the whole
    /// column beside the main panel on the flyouts' side, from the highest a flyout's top
    /// can reach (the first row level with the panel's top edge, or the screen's top) down
    /// to the screen's bottom margin, plus shadow room. Every `FlyoutPlacement` for the
    /// same panel lies inside it, so the window never moves or resizes while it shows.
    /// `mainPanelTop` is the main panel's top edge.
    public static func columnFrame(mainPanelFrame: NSRect, mainPanelTop: CGFloat, visibleFrame: NSRect) -> NSRect {
        let (side, x) = column(beside: mainPanelFrame, in: visibleFrame)
        let insets = windowInsets(side: side)
        let top = min(mainPanelTop + DetailList.firstRowTop, visibleFrame.maxY)
        let bottom = visibleFrame.minY + PanelMetrics.screenMargin
        return NSRect(
            x: x - insets.leading,
            y: bottom - insets.bottom,
            width: PanelMetrics.flyoutWidth + insets.leading + insets.trailing,
            height: top - bottom + insets.top + insets.bottom
        )
    }

    /// A second-level list's height in a flyout, before any search narrows it: the list's
    /// own, or the cap shrunk to whole rows (`DetailList.height(of:in:cappedAt:)`), so no
    /// row is cut at rest and the window is sized to exactly what the list takes.
    @MainActor
    public static func contentHeight(of detail: MenuBarModel.Detail, in model: MenuBarModel, cappedAt cap: CGFloat)
        -> CGFloat
    {
        DetailList.height(of: detail, in: model, cappedAt: cap)
    }
}
