import AppKit
import Testing

@testable import AppRoot

@MainActor
struct WindowCoordinatorTests {
    @Test func togglesDockIconWithManagedWindowCount() {
        var policy: NSApplication.ActivationPolicy = .accessory
        var activateCount = 0
        let coordinator = WindowCoordinator(
            setActivationPolicy: { policy = $0 },
            currentActivationPolicy: { policy },
            activateApp: { activateCount += 1 }
        )

        let mainWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        mainWindow.isReleasedWhenClosed = false
        let settingsWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        settingsWindow.isReleasedWhenClosed = false

        var showed = 0
        coordinator.present { showed += 1 }
        #expect(showed == 1)
        #expect(activateCount == 1)
        #expect(policy == .regular)

        coordinator.didOpen(mainWindow)
        coordinator.didOpen(settingsWindow)
        #expect(coordinator.hasOpenWindows)
        #expect(policy == .regular)

        // Closing one of two open windows keeps Dock icon visible.
        coordinator.willClose(settingsWindow)
        #expect(coordinator.hasOpenWindows)
        #expect(policy == .regular)

        // Closing the last window hides Dock icon back to `.accessory`.
        coordinator.willClose(mainWindow)
        #expect(!coordinator.hasOpenWindows)
        #expect(policy == .accessory)
    }

    @Test func readerTracksRealWindowLifecycleAndClearsOnRemoveOrWillClose() {
        var policy: NSApplication.ActivationPolicy = .accessory
        let coordinator = WindowCoordinator(
            setActivationPolicy: { policy = $0 },
            currentActivationPolicy: { policy },
            activateApp: {}
        )

        let window1 = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window1.isReleasedWhenClosed = false
        let reader1 = SceneWindowReader.Reader(windows: coordinator, preventsRestoration: true)
        window1.contentView?.addSubview(reader1)
        #expect(!window1.isRestorable)

        let window2 = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window2.isReleasedWhenClosed = false
        let reader2 = SceneWindowReader.Reader(windows: coordinator, preventsRestoration: false)
        window2.contentView?.addSubview(reader2)

        // Becoming key registers each window and switches Dock policy to `.regular`.
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window1)
        #expect(coordinator.hasOpenWindows)
        #expect(policy == .regular)

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window2)
        #expect(coordinator.hasOpenWindows)
        #expect(policy == .regular)

        // Tearing down the view via `removeFromSuperview()` (without `willCloseNotification`)
        // releases window1 from `WindowCoordinator` while keeping `.regular` for window2.
        reader1.removeFromSuperview()
        #expect(coordinator.hasOpenWindows)
        #expect(policy == .regular)

        // Closing window2 via `willCloseNotification` (and subsequent view removal) transitions
        // cleanly back to `.accessory` with zero leaked `ObjectIdentifier`s.
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window2)
        #expect(!coordinator.hasOpenWindows)
        #expect(policy == .accessory)

        reader2.removeFromSuperview()
        #expect(!coordinator.hasOpenWindows)
        #expect(policy == .accessory)
    }
}
