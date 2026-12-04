import AppKit

/// The borderless panel under the status item. It never activates the app but can become
/// key, so a search field inside receives typing. Its top-left corner stays pinned while
/// the SwiftUI content grows or shrinks it.
final class MenuBarPanel: NSPanel {
    /// Where the window's top-left corner stays, in screen coordinates.
    var pinnedTopLeft: NSPoint?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        // The SwiftUI shape and its shadow are the whole look.
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(pinned(frameRect), display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(pinned(frameRect), display: displayFlag, animate: animateFlag)
    }

    private func pinned(_ frame: NSRect) -> NSRect {
        guard let topLeft = pinnedTopLeft else { return frame }
        return NSRect(x: topLeft.x, y: topLeft.y - frame.height, width: frame.width, height: frame.height)
    }
}
