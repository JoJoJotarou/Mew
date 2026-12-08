import AppKit
import DesignSystem
import SwiftUI

/// Pure screen-coordinate placement for a flyout beside the main panel:
/// - Opens to the right of `mainPanelFrame` first; falls back to the left when the right
///   lacks room for `Metrics.flyoutWidth` plus `Metrics.flyoutGap` and `Metrics.screenMargin`.
/// - Aligns its first item (`firstRowOffset` below the flyout top) with `rowTop`, then
///   clamps inside `visibleFrame` with `Metrics.screenMargin`.
/// - Trims the window's shadow inset on the edge facing the main panel so the flyout's
///   transparent shadow room never overlaps or intercepts clicks on the main panel.
public struct FlyoutPlacement: Equatable, Sendable {
    public enum Side: Equatable, Sendable {
        case left
        case right
    }

    public let side: Side
    /// The flyout room without its shadow (for multi-level flyouts, tall enough for the tallest level).
    public let panelFrame: NSRect
    /// The flyout shape as it opens at its initial level's height.
    public let openingFrame: NSRect
    /// The window frame (`panelFrame` expanded by `windowInsets`).
    public let windowFrame: NSRect
    /// Shadow room around `panelFrame`, trimmed on the main-panel-facing edge.
    public let windowInsets: EdgeInsets

    public init(
        mainPanelFrame: NSRect,
        rowTop: CGFloat,
        contentHeight: CGFloat,
        roomHeight: CGFloat? = nil,
        maxHeight: CGFloat,
        visibleFrame: NSRect,
        firstRowOffset: CGFloat = PanelMetrics.flyoutFirstRowTop
    ) {
        let width = Metrics.flyoutWidth
        let gap = Metrics.flyoutGap
        let margin = Metrics.screenMargin
        let roomRight = visibleFrame.maxX - margin - (mainPanelFrame.maxX + gap)
        let roomLeft = mainPanelFrame.minX - gap - (visibleFrame.minX + margin)

        if roomRight >= width {
            side = .right
        } else if roomLeft >= width {
            side = .left
        } else {
            side = roomRight >= roomLeft ? .right : .left
        }

        let x =
            side == .right
            ? min(mainPanelFrame.maxX + gap, max(visibleFrame.minX + margin, visibleFrame.maxX - margin - width))
            : max(
                mainPanelFrame.minX - gap - width, min(visibleFrame.minX + margin, visibleFrame.maxX - margin - width))

        let height = min(contentHeight, maxHeight)
        let maxTop = visibleFrame.maxY - margin
        let minTop = visibleFrame.minY + margin + height
        let desiredTop = min(rowTop + firstRowOffset, maxTop)
        let top = min(max(desiredTop, minTop), maxTop)
        openingFrame = NSRect(x: x, y: top - height, width: width, height: height)

        let room = max(height, min(roomHeight ?? contentHeight, maxHeight, max(top - visibleFrame.minY - margin, 0)))
        panelFrame = NSRect(x: x, y: top - room, width: width, height: room)

        let shadow = PanelMetrics.shadowInsets
        let actualGap: CGFloat =
            side == .right
            ? max(x - mainPanelFrame.maxX, 0)
            : max(mainPanelFrame.minX - (x + width), 0)

        windowInsets = EdgeInsets(
            top: shadow.top,
            leading: side == .right ? min(shadow.left, actualGap) : shadow.left,
            bottom: shadow.bottom,
            trailing: side == .left ? min(shadow.right, actualGap) : shadow.right
        )
        windowFrame = NSRect(
            x: panelFrame.minX - windowInsets.leading,
            y: panelFrame.minY - windowInsets.bottom,
            width: width + windowInsets.leading + windowInsets.trailing,
            height: room + windowInsets.top + windowInsets.bottom
        )
    }
}
