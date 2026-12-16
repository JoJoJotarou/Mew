import AppKit
import DesignSystem
import KeyboardShortcuts
import MenuBarFeature
import OSLog
import Observation
import QuartzCore
import SettingsFeature
import SwiftUI
import os

/// Owns the `NSStatusItem`, the fixed-height `MenuBarPanel` window, and one `MenuBarPanel`
/// window per `FlyoutKind`, enforcing all five menu dismissal rules and keyboard routing.
@MainActor
public final class MenuBarController: NSObject {
    private let model: MenuBarModel
    private weak var takeover: TakeoverCoordinator?
    private let workspaceNotificationCenter: NotificationCenter
    private let defaultNotificationCenter: NotificationCenter
    private let currentApplication: NSRunningApplication
    private var statusItem: NSStatusItem?
    private var lastRenderedState: StatusIconState?
    private var isObservingStatus = false
    private let panel = MenuBarPanel()
    private lazy var hostingView: PanelHostingView<MenuBarView> = {
        let view = PanelHostingView(rootView: makeRootView(maxPanelHeight: 0))
        view.sizingOptions = []
        return view
    }()
    private let eventMonitors = OSAllocatedUnfairLock(uncheckedState: [Any]())
    private let shortcutTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    private var isObservingNotifications = false
    /// The panel's laid-out height excluding shadow insets.
    private var panelHeight: CGFloat = 0
    private var placement: PanelPlacement?
    private var isOpen = false
    private var flyout: FlyoutWindow?
    private var leavingFlyouts: [FlyoutWindow] = []

    /// Off in deterministic headless tests: windows are placed and sized without ordering on screen.
    var showsWindows = true
    /// `⌘Q` handler; tests replace it.
    var quit: () -> Void = { NSApp.terminate(nil) }
    /// Runs a closed flyout's exit fade; headless tests settle immediately.
    var flyoutAnimator: FlyoutPresentation.Animator = FlyoutPresentation.panelMotion
    /// Overrides status-item placement computation in headless tests.
    var panelPlacement: (() -> PanelPlacement?)?

    private final class FlyoutWindow {
        let initialFlyout: Flyout
        let window = MenuBarPanel()
        let presentation: FlyoutPresentation
        var placement: FlyoutPlacement
        var hostingView: PanelHostingView<FlyoutShellView>?
        var height: CGFloat

        init(
            flyout: Flyout,
            placement: FlyoutPlacement,
            isInitiallyShown: Bool,
            animator: @escaping FlyoutPresentation.Animator
        ) {
            self.initialFlyout = flyout
            self.placement = placement
            self.presentation = FlyoutPresentation(isShown: isInitiallyShown, animator: animator)
            self.height = placement.openingFrame.height
        }

        func tearDown() {
            window.orderOut(nil)
            window.contentView = nil
            hostingView = nil
        }

        var frameInWindow: NSRect {
            let insets = placement.windowInsets
            return NSRect(
                x: insets.leading,
                y: placement.windowFrame.height - insets.top - height,
                width: placement.panelFrame.width,
                height: height
            )
        }
    }

    public convenience init(model: AppModel) {
        self.init(
            model: model.menuBar,
            takeover: model.takeover,
            workspaceNotificationCenter: NSWorkspace.shared.notificationCenter,
            defaultNotificationCenter: .default,
            currentApplication: .current
        )
    }

    public convenience init(model: MenuBarModel) {
        self.init(
            model: model,
            takeover: nil,
            workspaceNotificationCenter: NSWorkspace.shared.notificationCenter,
            defaultNotificationCenter: .default,
            currentApplication: .current
        )
    }

    init(
        model: MenuBarModel,
        takeover: TakeoverCoordinator? = nil,
        workspaceNotificationCenter: NotificationCenter,
        defaultNotificationCenter: NotificationCenter,
        currentApplication: NSRunningApplication = .current
    ) {
        self.model = model
        self.takeover = takeover
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.defaultNotificationCenter = defaultNotificationCenter
        self.currentApplication = currentApplication
        super.init()
        panel.contentView = hostingView
        if model.onQuit == nil {
            model.onQuit = { [weak self] in self?.quit() }
        }
        model.onFlyoutChange = { [weak self] in self?.flyoutChanged() }
        model.onFlyoutLayoutChange = { [weak self] in self?.updateFlyoutLayout() }
        model.onDismissRequested = { [weak self] in self?.closePanel() }
        startObservingStatus()
    }

    deinit {
        cancelShortcutListener()
        removeEventMonitors()
        workspaceNotificationCenter.removeObserver(self)
        defaultNotificationCenter.removeObserver(self)
    }

    private(set) var currentStatusIconState: StatusIconState = .stopped
    /// Test hook fired whenever `updateIcon()` recomputes `currentStatusIconState`.
    var onStatusIconStateUpdated: ((StatusIconState) -> Void)?
    var isPanelOpen: Bool { isOpen }
    var window: NSWindow { panel }
    var flyoutWindow: NSWindow? { flyout?.window }
    var flyoutPlacement: FlyoutPlacement? { flyout?.placement }
    var flyoutFrameInWindow: NSRect? { flyout?.frameInWindow }

    /// Installs the `NSStatusItem` in the system menu bar (call after launch finishes).
    public func install() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = item.button else {
            Log.app.fault("status item has no button")
            return
        }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        button.setAccessibilityIdentifier("MewStatusItem")
        statusItem = item
        lastRenderedState = nil
        updateIcon()
        startObservingStatus()
        installShortcutListener()
        Log.app.notice("status item installed")
    }

    /// Opens the panel when closed, or closes it when open.
    func togglePanel(fromShortcut: Bool = false) {
        if isOpen {
            closePanel()
        } else {
            openPanel(fromShortcut: fromShortcut)
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        togglePanel(fromShortcut: false)
    }

    var hasActiveShortcutListener: Bool {
        shortcutTask.withLock { $0 != nil }
    }

    func installShortcutListener(
        events: @escaping @Sendable () -> AsyncStream<Void> = {
            AsyncStream { continuation in
                let task = Task {
                    for await _ in KeyboardShortcuts.events(.keyUp, for: .togglePanel) {
                        continuation.yield(())
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    ) {
        cancelShortcutListener()
        let stream = events()
        let task = Task { [weak self] in
            for await _ in stream {
                guard !Task.isCancelled else { break }
                self?.togglePanel(fromShortcut: true)
            }
        }
        shortcutTask.withLock { $0 = task }
    }

    nonisolated func cancelShortcutListener() {
        let task = shortcutTask.withLock { task in
            let current = task
            task = nil
            return current
        }
        task?.cancel()
    }

    // MARK: Open & close

    func openPanel(fromShortcut: Bool = false) {
        guard let placement = panelPlacement?() ?? statusItemPlacement(fromShortcut: fromShortcut) else {
            return
        }
        open(at: placement)
        if showsWindows {
            installEventMonitors()
        }
        statusItem?.button?.highlight(true)
    }

    private func statusItemPlacement(fromShortcut: Bool) -> PanelPlacement? {
        guard let button = statusItem?.button else {
            Log.app.error("cannot open the panel: the status item is not installed")
            return nil
        }
        let buttonWindow = button.window
        let targetScreen: NSScreen? =
            if fromShortcut {
                screenContainingMouse() ?? buttonWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
            } else {
                buttonWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
            }
        guard let screen = targetScreen else {
            Log.app.error("cannot open the panel: no screen")
            return nil
        }

        let statusItemFrame: NSRect? =
            if let buttonWindow {
                buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            } else {
                nil
            }
        // Direct status-item clicks only happen on a visible icon; for global shortcuts,
        // require the status item's window to be ordered on screen and inside the visible bar.
        let isVisible = !fromShortcut || (buttonWindow?.isVisible ?? false)
        let matchesScreen = buttonWindow?.screen?.frame == screen.frame

        return PanelPlacement.resolve(
            statusItemFrame: statusItemFrame,
            isStatusItemVisible: isVisible,
            statusItemMatchesScreen: matchesScreen,
            visibleFrame: screen.visibleFrame,
            screenFrame: screen.frame,
            auxiliaryTopRightArea: screen.auxiliaryTopRightArea,
            panelWidth: Metrics.panelWidth,
            shadowInsets: PanelMetrics.shadowInsets
        )
    }

    private func screenContainingMouse() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(location) }
    }

    func open(at placement: PanelPlacement) {
        layOut(at: placement)
        isOpen = true
        installNotificationObservers()
        model.panelDidOpen()
        if showsWindows {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func layOut(at placement: PanelPlacement) {
        let insets = PanelMetrics.shadowInsets
        self.placement = placement
        panel.pinnedTopLeft = placement.windowTopLeft
        hostingView.rootView = makeRootView(maxPanelHeight: placement.maxPanelHeight)
        panel.setFrame(
            NSRect(
                x: 0,
                y: 0,
                width: Metrics.panelWidth + insets.left + insets.right,
                height: placement.maxPanelHeight + insets.top + insets.bottom
            ),
            display: true
        )
    }

    public func closePanel() {
        guard isOpen else { return }
        isOpen = false
        closeFlyout(animated: false)
        panel.orderOut(nil)
        removeEventMonitors()
        removeNotificationObservers()
        model.panelDidClose()
        statusItem?.button?.highlight(false)
    }

    var panelFrameInWindow: NSRect {
        let insets = PanelMetrics.shadowInsets
        return NSRect(
            x: insets.left,
            y: panel.frame.height - insets.top - panelHeight,
            width: Metrics.panelWidth,
            height: panelHeight
        )
    }

    var panelFrameOnScreen: NSRect {
        panelFrameInWindow.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
    }

    private func makeRootView(maxPanelHeight: CGFloat) -> MenuBarView {
        MenuBarView(
            model: model,
            maxHeight: maxPanelHeight,
            panelHeightChanged: { [weak self] height in
                self?.panelHeight = height
            }
        )
    }

    // MARK: Flyout windows

    private func flyoutChanged() {
        let wanted = isOpen ? model.activeFlyout : nil
        // Pushing a group's nodes stays inside the existing `.groups` flyout window.
        guard wanted?.kind != flyout?.initialFlyout.kind else { return }

        closeFlyout(animated: showsWindows)
        if let wanted {
            showFlyout(wanted)
        } else if isOpen, showsWindows {
            panel.makeKey()
        }
    }

    private func showFlyout(_ wanted: Flyout) {
        guard let placement else {
            Log.app.error("cannot show a flyout: the panel was never laid out")
            return
        }
        let main = panelFrameOnScreen
        let contentHeight = model.flyoutContentHeight(for: wanted, cappedAt: placement.maxPanelHeight)
        let roomHeight = model.flyoutRoomHeight(for: wanted, cappedAt: placement.maxPanelHeight)
        let flyoutPlacement = FlyoutPlacement(
            mainPanelFrame: main,
            rowTop: main.maxY - model.flyoutAnchorOffset,
            contentHeight: contentHeight,
            roomHeight: roomHeight,
            maxHeight: placement.maxPanelHeight,
            visibleFrame: placement.visibleFrame
        )
        let window = FlyoutWindow(
            flyout: wanted,
            placement: flyoutPlacement,
            isInitiallyShown: !showsWindows,
            animator: flyoutAnimator
        )
        let hosting = PanelHostingView(
            rootView: makeFlyoutRootView(
                flyout: wanted,
                placement: flyoutPlacement,
                presentation: window.presentation,
                window: window
            )
        )
        hosting.sizingOptions = []
        window.hostingView = hosting
        window.window.contentView = hosting
        window.window.setFrame(flyoutPlacement.windowFrame, display: false)
        self.flyout = window
        if showsWindows {
            window.window.makeKeyAndOrderFront(nil)
        }
    }

    private func makeFlyoutRootView(
        flyout: Flyout,
        placement: FlyoutPlacement,
        presentation: FlyoutPresentation,
        window: FlyoutWindow
    ) -> FlyoutShellView {
        FlyoutShellView(
            model: model,
            flyout: flyout,
            placement: placement,
            presentation: presentation,
            heightChanged: { [weak window] height in
                window?.height = height
            }
        )
    }

    private func updateFlyoutLayout() {
        guard isOpen, let flyout, let wanted = model.activeFlyout, wanted.kind == flyout.initialFlyout.kind,
            let placement
        else { return }
        let main = panelFrameOnScreen
        let contentHeight = model.flyoutContentHeight(for: wanted, cappedAt: placement.maxPanelHeight)
        let roomHeight = model.flyoutRoomHeight(for: wanted, cappedAt: placement.maxPanelHeight)
        let updatedPlacement = FlyoutPlacement(
            mainPanelFrame: main,
            rowTop: main.maxY - model.flyoutAnchorOffset,
            contentHeight: contentHeight,
            roomHeight: roomHeight,
            maxHeight: placement.maxPanelHeight,
            visibleFrame: placement.visibleFrame
        )
        guard updatedPlacement != flyout.placement else { return }
        flyout.placement = updatedPlacement
        flyout.height = updatedPlacement.openingFrame.height
        flyout.hostingView?.rootView = makeFlyoutRootView(
            flyout: wanted,
            placement: updatedPlacement,
            presentation: flyout.presentation,
            window: flyout
        )
        if showsWindows && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                flyout.window.animator().setFrame(updatedPlacement.windowFrame, display: true)
            }
        } else {
            flyout.window.setFrame(updatedPlacement.windowFrame, display: true)
        }
    }

    private func closeFlyout(animated: Bool) {
        guard animated else {
            for leaving in leavingFlyouts {
                leaving.tearDown()
            }
            leavingFlyouts.removeAll()
            flyout?.tearDown()
            flyout = nil
            return
        }
        guard let closing = flyout else { return }
        flyout = nil
        leavingFlyouts.append(closing)
        closing.window.ignoresMouseEvents = true
        closing.presentation.dismiss { [weak self] in
            closing.tearDown()
            self?.leavingFlyouts.removeAll { $0 === closing }
        }
    }

    // MARK: Dismissal monitors & observers (all 5 DESIGN.md rules)

    private func installEventMonitors() {
        removeEventMonitors()
        var monitors: [Any] = []
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            handler: { [weak self] _ in
                // Login Items is another process's window, and the panel must remain open beside it
                // while waiting for approval. Read synchronously before any async hop so clicking
                // Allow in System Settings cannot race with dismissal.
                let awaitingApproval = MainActor.assumeIsolated {
                    self?.takeover?.isAwaitingHelperApproval == true
                }
                guard !awaitingApproval else { return }
                MainActor.assumeIsolated { _ = self?.handleGlobalMouseDown() }
            }
        ) {
            monitors.append(global)
        }
        if let localMouse = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            handler: { [weak self] event in
                let consumed = MainActor.assumeIsolated {
                    self?.handleClick(in: event.window, at: event.locationInWindow) ?? false
                }
                return consumed ? nil : event
            }
        ) {
            monitors.append(localMouse)
        }
        if let localKey = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown,
            handler: { [weak self] event in
                let handled = MainActor.assumeIsolated {
                    self?.handleKey(event, in: event.window) ?? false
                }
                return handled ? nil : event
            }
        ) {
            monitors.append(localKey)
        }
        eventMonitors.withLockUnchecked { $0 = monitors }
    }

    private nonisolated func removeEventMonitors() {
        let monitors = eventMonitors.withLockUnchecked { monitors in
            let current = monitors
            monitors.removeAll()
            return current
        }
        monitors.forEach(NSEvent.removeMonitor)
    }

    private func installNotificationObservers() {
        guard !isObservingNotifications else { return }
        isObservingNotifications = true
        workspaceNotificationCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        workspaceNotificationCenter.addObserver(
            self,
            selector: #selector(handleSpaceDidChange(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        defaultNotificationCenter.addObserver(
            self,
            selector: #selector(handleScreenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    private func removeNotificationObservers() {
        guard isObservingNotifications else { return }
        isObservingNotifications = false
        workspaceNotificationCenter.removeObserver(
            self,
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        workspaceNotificationCenter.removeObserver(
            self,
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        defaultNotificationCenter.removeObserver(
            self,
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    @objc private func handleWorkspaceDidActivate(_ notification: Notification) {
        guard takeover?.isAwaitingHelperApproval != true else { return }
        let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if activated?.processIdentifier != currentApplication.processIdentifier {
            closePanel()
        }
    }

    /// Handles a global mouse-down outside the app. Keeps the panel open while Mew is actively
    /// waiting for Login Items approval so clicking Allow in System Settings leaves the panel visible.
    @discardableResult
    func handleGlobalMouseDown() -> Bool {
        guard takeover?.isAwaitingHelperApproval != true else { return false }
        closePanel()
        return true
    }

    @objc private func handleSpaceDidChange(_ notification: Notification) {
        closePanel()
    }

    @objc private func handleScreenParametersDidChange(_ notification: Notification) {
        closePanel()
    }

    /// Handles a mouse-down anywhere in the app while the panel is open.
    /// Returns `true` when the click landed in a panel window's transparent room and should
    /// be consumed after closing the panel.
    func handleClick(in window: NSWindow?, at point: NSPoint) -> Bool {
        if let flyout, window === flyout.window {
            guard !flyout.frameInWindow.contains(point) else { return false }
            closePanel()
            return true
        }
        if window === panel {
            guard panelFrameInWindow.contains(point) else {
                closePanel()
                return true
            }
            model.panelClickBegan()
            return false
        }
        if window !== statusItem?.button?.window {
            closePanel()
        }
        return false
    }

    /// Routes keyboard events (`Esc`, `⌘,`, `⌘Q`, `↑`, `↓`, `Return`, `→`, `←`) while leaving
    /// text input intact when an `NSTextView` is first responder (except `Esc` and `⌘,`/`⌘Q`).
    func handleKey(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard window === panel || (flyout != nil && window === flyout?.window) else {
            return false
        }

        if event.keyCode == 53 {  // Escape
            escape()
            return true
        }

        if let shortcut = PanelShortcut(
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifierFlags: event.modifierFlags
        ) {
            switch shortcut {
            case .settings:
                model.requestOpenSettings()
            case .quit:
                model.requestQuit()
            }
            return true
        }

        let relevantModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])

        if relevantModifiers == .command,
            event.charactersIgnoringModifiers?.lowercased() == "f",
            model.requestSearchFocus()
        {
            return true
        }

        if window?.firstResponder is NSTextView {
            guard model.showsActiveNodeSearch, relevantModifiers.isEmpty else {
                return false
            }
            switch event.keyCode {
            case 126:  // Up arrow
                return model.moveFocusUp()
            case 125:  // Down arrow
                return model.moveFocusDown()
            case 36, 76:  // Return, Keypad Enter
                guard model.keyboard.flyoutFocusedRowID != nil else { return false }
                return model.activateFocusedRow()
            default:
                return false
            }
        }

        guard relevantModifiers.isEmpty else { return false }

        switch event.keyCode {
        case 126:  // Up arrow
            return model.moveFocusUp()
        case 125:  // Down arrow
            return model.moveFocusDown()
        case 124:  // Right arrow
            return model.openFocusedSubmenu()
        case 123:  // Left arrow
            return model.goBackFromKeyboard()
        case 36, 76:  // Return, Keypad Enter
            return model.activateFocusedRow()
        case 49:  // Space — secondary hover action on focused flyout row (test node / update subscription)
            return model.performSecondaryActionOnFocusedRow()
        default:
            return false
        }
    }

    /// Handles `Esc`: pops pushed flyout level -> closes flyout -> closes panel.
    func escape() {
        _ = model.escape()
    }

    // MARK: Status icon

    private func startObservingStatus() {
        guard !isObservingStatus else { return }
        isObservingStatus = true
        observeStatus()
    }

    private func observeStatus() {
        withObservationTracking {
            updateIcon()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeStatus() }
        }
    }

    private func updateIcon() {
        let state = StatusIconState.resolve(
            coreState: model.coreState,
            hasBlockingIssue: model.hasBlockingIssue,
            isActive: model.isTakingOverTraffic
        )
        currentStatusIconState = state
        onStatusIconStateUpdated?(state)

        guard let button = statusItem?.button else { return }
        if lastRenderedState == state, button.image != nil {
            return
        }

        guard let presentation = StatusIcon.presentation(for: state) else {
            Log.app.fault("the app's asset catalog has no \(StatusIcon.assetName, privacy: .public)")
            button.title = "Mew"
            return
        }
        button.title = ""
        button.image = presentation.image
        button.appearsDisabled = presentation.appearsDisabled
        button.setAccessibilityLabel(presentation.accessibilityDescription)
        lastRenderedState = state
    }
}
