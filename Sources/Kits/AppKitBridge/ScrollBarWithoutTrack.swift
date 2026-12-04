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

    /// Scrolls the enclosing `ScrollView` once whenever `trigger` changes and both the
    /// viewport and document have non-zero heights, clamping to the scrollable range.
    /// Apply it to the scroll view's content.
    public func initialScrollOffset<Trigger: Equatable>(
        trigger: Trigger,
        offset: @escaping (_ viewportHeight: CGFloat, _ documentHeight: CGFloat) -> CGFloat
    ) -> some View {
        background(InitialScrollProbe(trigger: trigger, offset: offset))
    }

    /// Calls `action` with how far the enclosing `ScrollView` has scrolled from its top,
    /// straight from its clip view, whenever that changes: on every scroll, and when
    /// `initialScrollOffset` moves it. Not called for the starting offset. Apply it to the
    /// scroll view's content.
    public func onScrollOffsetChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        background(ScrollOffsetProbe(action: action))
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

private struct InitialScrollProbe<Trigger: Equatable>: NSViewRepresentable {
    let trigger: Trigger
    let offset: (CGFloat, CGFloat) -> CGFloat

    func makeNSView(context: Context) -> InitialScrollView<Trigger> {
        InitialScrollView(trigger: trigger, offset: offset)
    }

    func updateNSView(_ nsView: InitialScrollView<Trigger>, context: Context) {
        nsView.update(trigger: trigger, offset: offset)
    }
}

private final class InitialScrollView<Trigger: Equatable>: NSView {
    private var trigger: Trigger
    private var appliedTrigger: Trigger?
    private var offset: (CGFloat, CGFloat) -> CGFloat
    private var observers: [NSObjectProtocol] = []

    init(trigger: Trigger, offset: @escaping (CGFloat, CGFloat) -> CGFloat) {
        self.trigger = trigger
        self.offset = offset
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        MainActor.assumeIsolated {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }
    }

    func update(trigger: Trigger, offset: @escaping (CGFloat, CGFloat) -> CGFloat) {
        self.offset = offset
        if self.trigger != trigger {
            self.trigger = trigger
            appliedTrigger = nil
        }
        applyIfReady()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        guard window != nil, let scrollView = enclosingScrollView else { return }
        let views = [scrollView.contentView, scrollView.documentView].compactMap { $0 }
        for target in views {
            target.postsFrameChangedNotifications = true
            let token = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: target, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyIfReady() }
            }
            observers.append(token)
        }
        applyIfReady()
    }

    override func layout() {
        super.layout()
        applyIfReady()
    }

    private func applyIfReady() {
        guard appliedTrigger != trigger,
            window != nil,
            let scrollView = enclosingScrollView,
            let documentView = scrollView.documentView
        else { return }
        let viewportHeight = scrollView.contentView.bounds.height
        let documentHeight = documentView.frame.height
        guard viewportHeight > 0, documentHeight > 0 else { return }
        appliedTrigger = trigger
        let maxOffset = max(documentHeight - viewportHeight, 0)
        let targetY = min(max(offset(viewportHeight, documentHeight), 0), maxOffset)
        if scrollView.contentView.bounds.origin.y != targetY {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct ScrollOffsetProbe: NSViewRepresentable {
    let action: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollOffsetView {
        ScrollOffsetView(action: action)
    }

    func updateNSView(_ nsView: ScrollOffsetView, context: Context) {
        nsView.action = action
    }
}

private final class ScrollOffsetView: NSView {
    var action: (CGFloat) -> Void
    private var observer: NSObjectProtocol?

    init(action: @escaping (CGFloat) -> Void) {
        self.action = action
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        MainActor.assumeIsolated {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard window != nil, let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: nil
        ) { [weak self, weak scrollView] _ in
            MainActor.assumeIsolated {
                guard let self, let scrollView else { return }
                self.action(Self.offsetFromTop(of: scrollView))
            }
        }
    }

    private static func offsetFromTop(of scrollView: NSScrollView) -> CGFloat {
        let clip = scrollView.contentView
        guard let document = scrollView.documentView, !document.isFlipped else { return clip.bounds.minY }
        return document.frame.height - clip.bounds.maxY
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
