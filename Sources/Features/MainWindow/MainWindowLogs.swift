import AppKit
import SwiftUI

struct MainWindowLogs: View {
    let rows: [MainWindowLog]
    @State private var tail = LogTailMonitor()

    var body: some View {
        List(rows) { row in
            line(row)
                .background(LogTailProbe(monitor: tail))
        }
        .listStyle(.plain)
    }

    private func line(_ row: MainWindowLog) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: row.time)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 59, alignment: .leading)
            Text(verbatim: row.level.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(levelColor(row.level))
                .frame(width: 51, alignment: .leading)
            Text(verbatim: row.message)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(2)
                .truncationMode(.middle)
                .help(Text(verbatim: row.message))
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func levelColor(_ level: MainWindowLogLevel) -> Color {
        switch level {
        case .debug: .secondary
        case .info: .primary
        case .warning: MainWindowColor.fair
        case .error: MainWindowColor.critical
        }
    }
}

// The native List hosts its rows separately from the SwiftUI scroll viewport.
private final class LogTailMonitor {
    private weak var scrollView: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var previousY: CGFloat?
    private var follows = true
    private var scrollingToTail = false

    func observe(_ scrollView: NSScrollView) {
        guard self.scrollView !== scrollView, let document = scrollView.documentView else { return }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        self.scrollView = scrollView
        let clip = scrollView.contentView
        previousY = clip.bounds.minY
        follows = true
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        document.postsFrameChangedNotifications = true
        observers = [
            NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.positionChanged() }
            },
            NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: clip, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrollToTail() }
            },
            NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: document, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrollToTail() }
            },
        ]
        scrollToTail()
    }

    private func positionChanged() {
        guard let scrollView, let document = scrollView.documentView else { return }
        let bounds = scrollView.contentView.bounds
        guard previousY != bounds.minY else { return }
        previousY = bounds.minY
        guard !scrollingToTail else { return }
        let remaining = document.isFlipped ? document.frame.maxY - bounds.maxY : bounds.minY - document.frame.minY
        follows = remaining <= 4
    }

    private func scrollToTail() {
        guard follows, !scrollingToTail, let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let bottom = document.isFlipped ? max(document.frame.maxY - clip.bounds.height, 0) : document.frame.minY
        guard clip.bounds.height > 0, abs(clip.bounds.minY - bottom) > 0.5 else { return }
        scrollingToTail = true
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: bottom))
        scrollView.reflectScrolledClipView(clip)
        scrollingToTail = false
    }

    deinit {
        MainActor.assumeIsolated {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }
    }
}

private struct LogTailProbe: NSViewRepresentable {
    let monitor: LogTailMonitor

    func makeNSView(context: Context) -> Probe { Probe(monitor: monitor) }
    func updateNSView(_ nsView: Probe, context: Context) {}

    final class Probe: NSView {
        let monitor: LogTailMonitor

        init(monitor: LogTailMonitor) {
            self.monitor = monitor
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, let enclosingScrollView { monitor.observe(enclosingScrollView) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
