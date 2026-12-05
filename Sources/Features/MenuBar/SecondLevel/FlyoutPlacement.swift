import AppKit
import SwiftUI

/// Where a flyout goes, in screen coordinates. Pure geometry, decided before its window
/// shows and never changed while it is visible.
///
/// - Side: right of the main panel, like a macOS submenu, or left when the right lacks
///   room; `PanelMetrics.flyoutGap` apart, shape to shape. With room on neither side (a
///   very narrow screen), the side with more room, pushed back inside the visible frame.
/// - Width: `PanelMetrics.flyoutWidth`, narrower than the panel.
/// - Height: its list's, up to the same cap as the main panel. The groups' flyout, whose
///   pushed node list may be taller than its groups, gets room for the taller level below
///   the same top, down to the visible frame's margin (`roomHeight`); the flyout takes
///   only its current level's height of it.
/// - Top: its first item level with the row that opened it, like a macOS submenu, then
///   moved up as far as it must to stay inside the visible frame.
///
/// The window adds room for the shadow on every side but the one facing the main panel,
/// where it stops at the gap: it never covers the main panel's edge, so no click meant
/// for the main panel lands in the flyout's transparent room.
public struct FlyoutPlacement: Equatable, Sendable {
    public enum Side: Equatable, Sendable {
        case left
        case right
    }

    public let side: Side
    /// The room the flyout may take, without its shadow: its own frame, or for the groups'
    /// flyout the taller of its levels.
    public let panelFrame: NSRect
    /// The flyout as it opens: the top of `panelFrame` at its first level's height.
    public let openingFrame: NSRect
    /// The window: `panelFrame` plus `windowInsets`.
    public let windowFrame: NSRect
    /// The room for the shadow on each side of the flyout, inside its window.
    public let windowInsets: EdgeInsets

    /// `mainPanelFrame` is the main panel's shape on screen; `rowTop` the top of the row
    /// that opened the flyout; `contentHeight` the flyout's list, already shrunk to whole
    /// rows when the cap cuts into it (`contentHeight(of:in:cappedAt:)`); `maxHeight` the
    /// main panel's cap on this screen, which no flyout may exceed; `roomHeight` the tallest
    /// the flyout may become while open (`roomHeight(of:in:cappedAt:)`), `contentHeight` when
    /// it never changes level.
    public init(
        mainPanelFrame: NSRect,
        rowTop: CGFloat,
        contentHeight: CGFloat,
        roomHeight: CGFloat? = nil,
        maxHeight: CGFloat,
        visibleFrame: NSRect
    ) {
        let width = PanelMetrics.flyoutWidth
        let gap = PanelMetrics.flyoutGap
        let margin = PanelMetrics.screenMargin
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
            ? min(mainPanelFrame.maxX + gap, visibleFrame.maxX - margin - width)
            : max(mainPanelFrame.minX - gap - width, visibleFrame.minX + margin)

        let height = min(contentHeight, maxHeight)
        var top = min(rowTop + DetailList.firstRowTop, visibleFrame.maxY)
        top = max(top, visibleFrame.minY + margin + height)
        openingFrame = NSRect(x: x, y: top - height, width: width, height: height)
        let room = max(height, min(roomHeight ?? contentHeight, maxHeight, top - visibleFrame.minY - margin))
        panelFrame = NSRect(x: x, y: top - room, width: width, height: room)

        let shadow = PanelMetrics.shadowInsets
        windowInsets = EdgeInsets(
            top: shadow.top,
            leading: side == .right ? min(shadow.left, gap) : shadow.left,
            bottom: shadow.bottom,
            trailing: side == .left ? min(shadow.right, gap) : shadow.right
        )
        windowFrame = NSRect(
            x: panelFrame.minX - windowInsets.leading,
            y: panelFrame.minY - windowInsets.bottom,
            width: width + windowInsets.leading + windowInsets.trailing,
            height: room + windowInsets.top + windowInsets.bottom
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

    /// The tallest a flyout may become while open: for the groups' flyout, the taller of
    /// its groups and every group's node list; for any other, its list's height.
    @MainActor
    public static func roomHeight(of detail: MenuBarModel.Detail, in model: MenuBarModel, cappedAt cap: CGFloat)
        -> CGFloat
    {
        guard detail.flyout == .groups else { return contentHeight(of: detail, in: model, cappedAt: cap) }
        return model.groups.reduce(contentHeight(of: .groups, in: model, cappedAt: cap)) { tallest, group in
            max(tallest, contentHeight(of: .group(group.name), in: model, cappedAt: cap))
        }
    }
}
