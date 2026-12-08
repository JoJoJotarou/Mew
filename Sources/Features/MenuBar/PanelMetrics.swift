import AppKit
import DesignSystem
import SwiftUI

/// Window-layer layout helpers derived from `DesignSystem.Metrics`.
public enum PanelMetrics {
    /// Room around the panel for its tight menu-like shadow; the window is this much larger.
    public static let shadowInsets = NSEdgeInsets(top: 4, left: 12, bottom: 16, right: 12)

    /// SwiftUI edge insets matching `shadowInsets`.
    public static let shadowEdgeInsets = EdgeInsets(
        top: shadowInsets.top,
        leading: shadowInsets.left,
        bottom: shadowInsets.bottom,
        trailing: shadowInsets.right
    )

    /// Gap between the status item and the top edge of the main panel.
    public static let statusItemGap: CGFloat = 5

    /// Vertical inset from a flyout's top edge to its first row, aligned with the opening row.
    public static let flyoutFirstRowTop: CGFloat = 8

    /// Maximum height of the panel and its flyouts on `visibleFrame` below `panelTop`:
    /// 80% of the screen's visible height, clamped by the room below `panelTop` down to
    /// `Metrics.screenMargin`.
    public static func heightCap(visibleFrame: NSRect, panelTop: CGFloat) -> CGFloat {
        let room = max(panelTop - visibleFrame.minY - Metrics.screenMargin, 0)
        return min(visibleFrame.height * Metrics.heightCapFraction, room)
    }
}
