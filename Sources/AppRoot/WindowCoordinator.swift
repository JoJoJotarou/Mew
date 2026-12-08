import AppKit
import SwiftUI

/// Coordinates Dock icon visibility for the app's managed windows (`MainWindow` and `Settings`):
/// shows the Dock icon (`.regular`) whenever at least one managed window is open, and hides
/// it (`.accessory`) when all managed windows close.
public final class WindowCoordinator {
    public static let mainWindowID = "main"

    private var openWindows: Set<ObjectIdentifier> = []
    private let setActivationPolicy: @MainActor (NSApplication.ActivationPolicy) -> Void
    private let currentActivationPolicy: @MainActor () -> NSApplication.ActivationPolicy
    private let activateApp: @MainActor () -> Void

    public convenience init() {
        self.init(
            setActivationPolicy: { _ = NSApp.setActivationPolicy($0) },
            currentActivationPolicy: { NSApp.activationPolicy() },
            activateApp: { NSApp.activate(ignoringOtherApps: true) }
        )
    }

    init(
        setActivationPolicy: @escaping @MainActor (NSApplication.ActivationPolicy) -> Void,
        currentActivationPolicy: @escaping @MainActor () -> NSApplication.ActivationPolicy,
        activateApp: @escaping @MainActor () -> Void
    ) {
        self.setActivationPolicy = setActivationPolicy
        self.currentActivationPolicy = currentActivationPolicy
        self.activateApp = activateApp
    }

    public var hasOpenWindows: Bool {
        !openWindows.isEmpty
    }

    public func present(_ show: () -> Void) {
        setActivationPolicy(.regular)
        show()
        activateApp()
    }

    public func didOpen(_ window: NSWindow) {
        openWindows.insert(ObjectIdentifier(window))
        if currentActivationPolicy() != .regular {
            setActivationPolicy(.regular)
        }
    }

    public func willClose(_ window: NSWindow) {
        guard openWindows.remove(ObjectIdentifier(window)) != nil, openWindows.isEmpty else { return }
        setActivationPolicy(.accessory)
    }
}

/// Observes a SwiftUI scene's backing `NSWindow` and reports open/close events to `WindowCoordinator`.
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
        private weak var observedWindow: NSWindow?

        init(windows: WindowCoordinator, preventsRestoration: Bool) {
            self.windows = windows
            self.preventsRestoration = preventsRestoration
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if let old = observedWindow, newWindow !== old {
                windows.willClose(old)
                NotificationCenter.default.removeObserver(
                    self, name: NSWindow.didBecomeKeyNotification, object: old)
                NotificationCenter.default.removeObserver(
                    self, name: NSWindow.willCloseNotification, object: old)
                observedWindow = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, observedWindow !== window else { return }
            observedWindow = window
            if preventsRestoration {
                // On macOS 14 (`restorationBehavior(.disabled)` requires macOS 15+), clearing
                // `isRestorable` is best-effort suppression of automatic window restoration.
                window.isRestorable = false
            }
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(becameKey),
                name: NSWindow.didBecomeKeyNotification,
                object: window
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(willClose),
                name: NSWindow.willCloseNotification,
                object: window
            )
            if window.isVisible {
                windows.didOpen(window)
            }
        }

        @objc private func becameKey(_ notification: Notification) {
            guard let window else { return }
            windows.didOpen(window)
        }

        @objc private func willClose(_ notification: Notification) {
            guard let window = (notification.object as? NSWindow) ?? window ?? observedWindow else { return }
            windows.willClose(window)
        }
    }
}
