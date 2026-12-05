import AppKit
import SwiftUI

/// Only the windows registered by AppScenes contribute to the app's Dock presence.
final class WindowCoordinator {
    static let mainWindowID = "main"
    private var openWindows: Set<ObjectIdentifier> = []

    func present(_ show: () -> Void) {
        NSApp.setActivationPolicy(.regular)
        show()
        NSApp.activate(ignoringOtherApps: true)
    }

    func didOpen(_ window: NSWindow) {
        openWindows.insert(ObjectIdentifier(window))
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    func willClose(_ window: NSWindow) {
        guard openWindows.remove(ObjectIdentifier(window)) != nil, openWindows.isEmpty else { return }
        NSApp.setActivationPolicy(.accessory)
    }
}

struct SceneWindowReader: NSViewRepresentable {
    let windows: WindowCoordinator
    var preventsRestoration = false

    func makeNSView(context: Context) -> Reader {
        Reader(windows: windows, preventsRestoration: preventsRestoration)
    }

    func updateNSView(_ view: Reader, context: Context) {}

    final class Reader: NSView {
        private let windows: WindowCoordinator
        private let preventsRestoration: Bool

        init(windows: WindowCoordinator, preventsRestoration: Bool) {
            self.windows = windows
            self.preventsRestoration = preventsRestoration
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            NotificationCenter.default.removeObserver(self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            if preventsRestoration { window.isRestorable = false }
            NotificationCenter.default.addObserver(
                self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.addObserver(
                self, selector: #selector(willClose), name: NSWindow.willCloseNotification, object: window)
            if window.isVisible { windows.didOpen(window) }
        }

        @objc private func becameKey(_ notification: Notification) {
            guard let window else { return }
            windows.didOpen(window)
        }

        @objc private func willClose(_ notification: Notification) {
            guard let window else { return }
            windows.willClose(window)
        }
    }
}
