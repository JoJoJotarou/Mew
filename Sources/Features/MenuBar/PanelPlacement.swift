import AppKit
import DesignSystem

/// Pure screen-coordinate placement for the main panel: centered under the status item,
/// kept `Metrics.screenMargin` inside `visibleFrame`, `PanelMetrics.statusItemGap` below
/// the status item, and capped at `PanelMetrics.heightCap(visibleFrame:panelTop:)`.
public struct PanelPlacement: Equatable, Sendable {
    /// The window's top-left corner in screen coordinates (including shadow insets).
    public let windowTopLeft: NSPoint
    /// The panel shape's top-left corner in screen coordinates (excluding shadow insets).
    public let panelTopLeft: NSPoint
    /// The tallest the panel itself may grow on this screen; flyouts share the cap.
    public let maxPanelHeight: CGFloat
    /// The screen's usable area, which flyouts also stay inside.
    public let visibleFrame: NSRect

    public static let gap: CGFloat = PanelMetrics.statusItemGap

    public init(
        statusItemFrame: NSRect,
        visibleFrame: NSRect,
        panelWidth: CGFloat = Metrics.panelWidth,
        shadowInsets: NSEdgeInsets = PanelMetrics.shadowInsets
    ) {
        let margin = Metrics.screenMargin
        let minX = visibleFrame.minX + margin
        let maxX = visibleFrame.maxX - margin - panelWidth
        let panelX = min(max(statusItemFrame.midX - panelWidth / 2, minX), max(maxX, minX))
        let panelTop = min(statusItemFrame.minY, visibleFrame.maxY) - Self.gap
        panelTopLeft = NSPoint(x: panelX, y: panelTop)
        windowTopLeft = NSPoint(x: panelX - shadowInsets.left, y: panelTop + shadowInsets.top)
        maxPanelHeight = PanelMetrics.heightCap(visibleFrame: visibleFrame, panelTop: panelTop)
        self.visibleFrame = visibleFrame
    }
}
