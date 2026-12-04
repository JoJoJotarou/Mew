import AppKit
import MenuBarFeature

/// Where the panel goes: centered under the status item, kept inside the screen's visible
/// frame, and no taller than `PanelMetrics.heightCap`: 80% of the screen's usable height,
/// and never more than the room below the status item. The window is larger than the
/// panel by `shadowInsets` on each side; only the panel itself must stay on screen.
struct PanelPlacement: Equatable {
    /// The window's top-left corner, in screen coordinates.
    let windowTopLeft: NSPoint
    /// The tallest the panel itself may be on this screen; its flyout shares the cap.
    let maxPanelHeight: CGFloat
    /// The screen's usable area, which the flyout also stays inside.
    let visibleFrame: NSRect

    static let gap: CGFloat = 5

    init(statusItemFrame: NSRect, visibleFrame: NSRect, panelWidth: CGFloat, shadowInsets: NSEdgeInsets) {
        let margin = PanelMetrics.screenMargin
        let minX = visibleFrame.minX + margin
        let maxX = visibleFrame.maxX - margin - panelWidth
        let panelX = min(max(statusItemFrame.midX - panelWidth / 2, minX), max(maxX, minX))
        let panelTop = min(statusItemFrame.minY, visibleFrame.maxY) - Self.gap
        windowTopLeft = NSPoint(x: panelX - shadowInsets.left, y: panelTop + shadowInsets.top)
        maxPanelHeight = PanelMetrics.heightCap(visibleFrame: visibleFrame, panelTop: panelTop)
        self.visibleFrame = visibleFrame
    }
}
