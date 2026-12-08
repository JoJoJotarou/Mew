import AppKit
import SwiftUI

extension View {
    /// Gives the enclosing `ScrollView` macOS's overlay scroll bar without its track: the
    /// knob shows while scrolling and can be dragged, nothing is drawn behind it, and it
    /// takes no width, even when System Settings asks for scroll bars to always show.
    /// Apply it to the scroll view's content, not to the `ScrollView` itself.
    public func scrollBarWithoutTrack() -> some View {
        background(ScrollBarProbe())
    }
}

/// An overlay scroller that draws its knob but not the track behind it.
public final class TracklessScroller: NSScroller {
    override public class var isCompatibleWithOverlayScrollers: Bool { true }

    override public func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
}

/// Reaches the `NSScrollView` behind a SwiftUI `ScrollView` from inside its content.
private struct ScrollBarProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ nsView: ProbeView, context: Context) {}
}

private final class ProbeView: NSView {
    /// Watches the scroll view's style: AppKit sets it back to the system's whenever that
    /// changes (a mouse plugged in, System Settings), and it must stay overlay.
    private var styleObservation: NSKeyValueObservation?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        styleObservation = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let scrollView = enclosingScrollView else {
            styleObservation = nil
            return
        }
        if !(scrollView.verticalScroller is TracklessScroller) {
            scrollView.verticalScroller = TracklessScroller()
        }
        scrollView.scrollerStyle = .overlay
        styleObservation = scrollView.observe(\.scrollerStyle) { scrollView, _ in
            MainActor.assumeIsolated {
                if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
            }
        }
    }

    /// Never takes a click meant for the content above it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
