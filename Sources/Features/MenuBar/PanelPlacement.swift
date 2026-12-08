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
        self.init(panelX: panelX, panelTop: panelTop, visibleFrame: visibleFrame, shadowInsets: shadowInsets)
    }

    /// Places the panel at the top-right corner of `visibleFrame` (`Metrics.screenMargin`
    /// from the right edge, `Self.gap` below the menu bar). Used when the status item is
    /// hidden behind a MacBook notch or on a different display from a global shortcut.
    public static func topRight(
        visibleFrame: NSRect,
        panelWidth: CGFloat = Metrics.panelWidth,
        shadowInsets: NSEdgeInsets = PanelMetrics.shadowInsets
    ) -> PanelPlacement {
        let margin = Metrics.screenMargin
        let minX = visibleFrame.minX + margin
        let maxX = visibleFrame.maxX - margin - panelWidth
        let panelX = max(maxX, minX)
        let panelTop = visibleFrame.maxY - Self.gap
        return PanelPlacement(
            panelX: panelX,
            panelTop: panelTop,
            visibleFrame: visibleFrame,
            shadowInsets: shadowInsets
        )
    }

    /// Returns whether `statusItemFrame` represents a genuinely visible status-bar icon
    /// on `screenFrame` (rather than a notch-hidden or collapsed frame near the Apple menu).
    public static func isUsableStatusItemFrame(
        _ statusItemFrame: NSRect,
        isVisible: Bool,
        visibleFrame: NSRect,
        screenFrame: NSRect,
        auxiliaryTopRightArea: NSRect? = nil
    ) -> Bool {
        guard isVisible,
            statusItemFrame.width > 1,
            statusItemFrame.height > 1
        else { return false }
        // On notched displays, status items live strictly inside `auxiliaryTopRightArea`;
        // anything pushed into or left of the camera housing is hidden.
        if let topRightArea = auxiliaryTopRightArea, !topRightArea.isEmpty {
            guard statusItemFrame.midX >= topRightArea.minX,
                statusItemFrame.maxX <= topRightArea.maxX + 2
            else { return false }
        } else {
            // Non-notched displays: menu bar status items live on the right side; AppKit
            // collapses overflowed items near `screenFrame.minX` or outside screen bounds.
            let minValidX = screenFrame.minX + min(100, screenFrame.width * 0.2)
            guard statusItemFrame.minX >= minValidX,
                statusItemFrame.maxX <= screenFrame.maxX
            else { return false }
        }
        // Reject frames collapsed to the bottom of the screen (e.g. y = 0).
        let minValidY = visibleFrame.maxY - 60
        let maxValidY = screenFrame.maxY + 4
        return statusItemFrame.minY >= minValidY && statusItemFrame.minY <= maxValidY
    }

    /// Resolves panel placement: anchors under the status item when it is visible on the
    /// target screen, and falls back to `topRight(visibleFrame:)` otherwise.
    public static func resolve(
        statusItemFrame: NSRect?,
        isStatusItemVisible: Bool,
        statusItemMatchesScreen: Bool,
        visibleFrame: NSRect,
        screenFrame: NSRect,
        auxiliaryTopRightArea: NSRect? = nil,
        panelWidth: CGFloat = Metrics.panelWidth,
        shadowInsets: NSEdgeInsets = PanelMetrics.shadowInsets
    ) -> PanelPlacement {
        if statusItemMatchesScreen,
            let statusItemFrame,
            isUsableStatusItemFrame(
                statusItemFrame,
                isVisible: isStatusItemVisible,
                visibleFrame: visibleFrame,
                screenFrame: screenFrame,
                auxiliaryTopRightArea: auxiliaryTopRightArea
            )
        {
            return PanelPlacement(
                statusItemFrame: statusItemFrame,
                visibleFrame: visibleFrame,
                panelWidth: panelWidth,
                shadowInsets: shadowInsets
            )
        }
        return .topRight(
            visibleFrame: visibleFrame,
            panelWidth: panelWidth,
            shadowInsets: shadowInsets
        )
    }

    private init(
        panelX: CGFloat,
        panelTop: CGFloat,
        visibleFrame: NSRect,
        shadowInsets: NSEdgeInsets
    ) {
        panelTopLeft = NSPoint(x: panelX, y: panelTop)
        windowTopLeft = NSPoint(x: panelX - shadowInsets.left, y: panelTop + shadowInsets.top)
        maxPanelHeight = PanelMetrics.heightCap(visibleFrame: visibleFrame, panelTop: panelTop)
        self.visibleFrame = visibleFrame
    }
}
