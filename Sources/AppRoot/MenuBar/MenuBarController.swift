import AppKit
import MenuBarFeature
import OSLog
import Observation
import SwiftUI

/// The status item, the panel it toggles and the panel's flyout. AppKit owns the windows;
/// SwiftUI fills them.
///
/// While a window is visible it never changes size or moves. The panel's window is as tall
/// as the panel may get on this screen, and the panel sits at its top over transparent
/// room: resizing a window from the top moves its content for a frame, which reads as the
/// panel jumping; inside a fixed window, SwiftUI animates every expand and collapse
/// smoothly. The flyouts work the same way: one window per panel session, the whole column
/// beside the panel, in which SwiftUI draws one card (`FlyoutView`). Swapping lists glides
/// that card to the new row and fades its lists through, so it never turns see-through.
@MainActor
public final class MenuBarController: NSObject {
    private let model: MenuBarModel
    private var statusItem: NSStatusItem?
    private let panel = MenuBarPanel()
    private lazy var hostingView: PanelHostingView<MenuBarView> = {
        // `layOut(at:)` gives the screen's cap before the panel first shows.
        let view = PanelHostingView(rootView: makeRootView(maxPanelHeight: 0))
        // `layOut(at:)` sizes the window; the content's ideal size must not.
        view.sizingOptions = []
        return view
    }()
    private var monitors: [Any] = []
    /// The panel's laid-out height, without its shadow: final at once while it animates.
    private var panelHeight: CGFloat = 0
    private var placement: PanelPlacement?
    private var isOpen = false
    /// The flyout window, from the first flyout of a panel session until the panel closes.
    private var flyout: Flyout?
    /// The list the flyout shows; nil while none is open, even as the card fades out.
    private var openDetail: MenuBarModel.Detail?
    /// Runs the flyout card's changes with its motion; tests settle them by hand.
    var flyoutAnimator: FlyoutPresentation.Animator = FlyoutPresentation.panelMotion
    /// Waits out a new list's first frame before the card moves; tests run it by hand.
    var flyoutHop: FlyoutPresentation.Hop = FlyoutPresentation.nextTurn
    /// Whether a swap drops the card's glide; tests turn it on.
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Off in tests: windows are placed and sized, never put on screen.
    var showsWindows = true
    #if DEBUG
        /// For `FlyoutSwapCapture`: windows show without taking the keyboard, and real
        /// clicks pass through them.
        var showsWindowsPassively = false
    #endif
    /// ⌘Q; tests replace it.
    var quit: () -> Void = { NSApp.terminate(nil) }

    /// The flyout window and what its card shows.
    private final class Flyout {
        let window = MenuBarPanel()
        let presentation: FlyoutPresentation

        init(presentation: FlyoutPresentation) {
            self.presentation = presentation
        }

        /// The card in window coordinates; the rest of the window is transparent.
        var cardFrameInWindow: NSRect? {
            guard let placement = presentation.placement else { return nil }
            let frame = placement.panelFrame
            return NSRect(
                x: frame.minX - window.frame.minX,
                y: frame.maxY - window.frame.minY - presentation.height,
                width: frame.width,
                height: presentation.height
            )
        }
    }

    /// No side effects: call `install()` once the app has finished launching.
    public init(model: MenuBarModel) {
        self.model = model
        super.init()
        panel.contentView = hostingView
        model.onDetailChange = { [weak self] in self?.detailChanged() }
    }

    var isPanelOpen: Bool { isOpen }

    /// Puts the status item in the menu bar.
    public func install() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = item.button else {
            Log.menuBar.fault("status item has no button")
            return
        }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        button.setAccessibilityIdentifier("MewStatusItem")
        statusItem = item
        observeStatus()
        Log.menuBar.notice("status item installed")
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if isOpen { closePanel() } else { openPanel() }
    }

    // MARK: Open and close

    func openPanel() {
        guard let button = statusItem?.button, let buttonWindow = button.window else {
            Log.menuBar.error("cannot open the panel: the status item has no window")
            return
        }
        guard let screen = buttonWindow.screen ?? NSScreen.main else {
            Log.menuBar.error("cannot open the panel: no screen")
            return
        }
        let placement = PanelPlacement(
            statusItemFrame: buttonWindow.convertToScreen(button.convert(button.bounds, to: nil)),
            visibleFrame: screen.visibleFrame,
            panelWidth: PanelMetrics.width,
            shadowInsets: PanelMetrics.shadowInsets
        )
        open(at: placement)
        installMonitors()
        button.highlight(true)
    }

    /// Lays the panel out at `placement` and shows it.
    func open(at placement: PanelPlacement) {
        layOut(at: placement)
        isOpen = true
        model.panelDidOpen()
        present(panel)
    }

    /// Whether the windows on screen take the keyboard.
    private var takesKeyboard: Bool {
        #if DEBUG
            showsWindows && !showsWindowsPassively
        #else
            showsWindows
        #endif
    }

    /// Puts a window on screen and gives it the keyboard.
    private func present(_ window: NSWindow) {
        if takesKeyboard {
            window.makeKeyAndOrderFront(nil)
        } else if showsWindows {
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
        }
    }

    /// Pins and sizes the window without showing it, so a test can check its frame.
    func layOut(at placement: PanelPlacement) {
        let insets = PanelMetrics.shadowInsets
        self.placement = placement
        panel.pinnedTopLeft = placement.windowTopLeft
        hostingView.rootView = makeRootView(maxPanelHeight: placement.maxPanelHeight)
        // `MenuBarPanel` keeps the top-left corner pinned, whatever origin this passes.
        panel.setFrame(
            NSRect(
                x: 0,
                y: 0,
                width: PanelMetrics.width + insets.left + insets.right,
                height: placement.maxPanelHeight + insets.top + insets.bottom
            ),
            display: true
        )
    }

    /// Closes the panel and its flyout at once.
    func closePanel() {
        guard isOpen else { return }
        isOpen = false
        closeFlyout(animated: false)
        panel.orderOut(nil)
        removeMonitors()
        model.panelDidClose()
        statusItem?.button?.highlight(false)
    }

    /// The panel's window, for tests of its sizing.
    var window: NSWindow { panel }

    private func makeRootView(maxPanelHeight: CGFloat) -> MenuBarView {
        MenuBarView(
            model: model,
            maxHeight: maxPanelHeight,
            panelHeightChanged: { [weak self] height in self?.panelHeight = height },
            dismiss: { [weak self] in self?.closePanel() }
        )
    }

    /// The panel itself in window coordinates; the rest of the window is transparent.
    var panelFrameInWindow: NSRect {
        let insets = PanelMetrics.shadowInsets
        return NSRect(
            x: insets.left,
            y: panel.frame.height - insets.top - panelHeight,
            width: PanelMetrics.width,
            height: panelHeight
        )
    }

    /// The panel itself on screen.
    var panelFrameOnScreen: NSRect {
        panelFrameInWindow.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
    }

    // MARK: Flyout

    /// The flyout window and where its card sits, for tests and benchmarks.
    var flyoutWindow: NSWindow? { flyout?.window }
    var flyoutDetail: MenuBarModel.Detail? { openDetail }
    var flyoutPlacement: FlyoutPlacement? { openDetail == nil ? nil : flyout?.presentation.placement }
    var flyoutFrameInWindow: NSRect? { openDetail == nil ? nil : flyout?.cardFrameInWindow }
    #if DEBUG
        /// For `PanelBenchmark`, which hovers rows through it.
        var flyoutPresentation: FlyoutPresentation? { flyout?.presentation }
    #endif

    /// Keeps the flyout in step with the model's open list: shows it, swaps it, or closes
    /// it and hands the keyboard back to the panel.
    private func detailChanged() {
        let wanted = isOpen ? model.detail : nil
        guard wanted != openDetail else { return }
        if let wanted {
            showFlyout(wanted)
        } else {
            closeFlyout(animated: true)
            if isOpen, takesKeyboard { panel.makeKey() }
        }
    }

    /// Shows `detail`'s card, its first item level with the row that opened it, as tall as
    /// its list up to the cap; the window takes the keyboard for its search.
    private func showFlyout(_ detail: MenuBarModel.Detail) {
        guard let placement else {
            Log.menuBar.error("cannot show a flyout: the panel was never laid out")
            return
        }
        let main = panelFrameOnScreen
        let card = FlyoutPlacement(
            mainPanelFrame: main,
            rowTop: main.maxY - model.detailAnchor,
            contentHeight: FlyoutPlacement.contentHeight(of: detail, in: model, cappedAt: placement.maxPanelHeight),
            maxHeight: placement.maxPanelHeight,
            visibleFrame: placement.visibleFrame
        )
        let flyout = flyout ?? makeFlyout(beside: main, in: placement)
        openDetail = detail
        flyout.presentation.show(detail, at: card)
        present(flyout.window)
    }

    /// The flyout window for this panel session: the whole column beside the panel, on
    /// the side every card of this session takes.
    private func makeFlyout(beside main: NSRect, in placement: PanelPlacement) -> Flyout {
        let frame = FlyoutPlacement.columnFrame(
            mainPanelFrame: main,
            mainPanelTop: panel.frame.maxY - PanelMetrics.shadowInsets.top,
            visibleFrame: placement.visibleFrame
        )
        let flyout = Flyout(
            presentation: FlyoutPresentation(
                windowFrame: frame, animator: flyoutAnimator, hop: flyoutHop, reduceMotion: reduceMotion)
        )
        let hosting = PanelHostingView(
            rootView: FlyoutView(
                model: model,
                presentation: flyout.presentation,
                dismiss: { [weak self] in self?.closePanel() }
            )
        )
        hosting.sizingOptions = []
        flyout.window.contentView = hosting
        flyout.window.setFrame(frame, display: false)
        self.flyout = flyout
        return flyout
    }

    /// Takes the card away: after it fades out, leaving the window empty and off screen
    /// until the next list opens; or at once, with the window, as the panel closes.
    private func closeFlyout(animated: Bool) {
        openDetail = nil
        guard let flyout else { return }
        guard animated else {
            flyout.presentation.clear()
            flyout.window.orderOut(nil)
            // AppKit may keep an ordered-out window alive; without content, nothing in it
            // follows the model.
            flyout.window.contentView = nil
            self.flyout = nil
            return
        }
        flyout.presentation.dismiss { [weak window = flyout.window] in
            window?.orderOut(nil)
        }
    }

    // MARK: Event monitors

    private func installMonitors() {
        removeMonitors()
        // A click in another app.
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            handler: { [weak self] _ in
                MainActor.assumeIsolated { self?.closePanel() }
            }
        ) {
            monitors.append(global)
        }
        // A click in another of this app's windows, or in a panel window's transparent
        // room; the status item toggles on its own.
        if let localMouse = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            handler: { [weak self] event in
                let isConsumed = MainActor.assumeIsolated {
                    self?.handleClick(in: event.window, at: event.locationInWindow) ?? false
                }
                return isConsumed ? nil : event
            }
        ) {
            monitors.append(localMouse)
        }
        if let localKey = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown,
            handler: { [weak self] event in
                let isHandled = MainActor.assumeIsolated { self?.handleKey(event, in: event.window) ?? false }
                return isHandled ? nil : event
            }
        ) {
            monitors.append(localKey)
        }
    }

    /// A mouse-down anywhere in the app while the panel is open. On the flyout's card it
    /// acts as usual. In the main panel it closes the flyout first, then acts as usual (on the
    /// flyout's own row that is all it does). In either window's transparent room, or in
    /// another of the app's windows, it closes both. Returns whether the click must not
    /// reach the window: it landed in transparent room.
    func handleClick(in window: NSWindow?, at point: NSPoint) -> Bool {
        if let flyout, window === flyout.window {
            // A card fading out takes no clicks.
            guard openDetail != nil, let card = flyout.cardFrameInWindow, card.contains(point) else {
                closePanel()
                return true
            }
            return false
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

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    /// Keys typed in the panel or its flyout: Esc steps back; ⌘, and ⌘Q act as their rows
    /// in the bottom menu (`PanelShortcut`); debug builds also switch chart, material and
    /// state from the keyboard. Anything else reaches the key window, so typing goes to the
    /// flyout's search field while it is open.
    func handleKey(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard window === panel || (flyout != nil && window === flyout?.window) else { return false }
        if event.keyCode == 53 {  // Escape
            escape()
            return true
        }
        if let shortcut = PanelShortcut(
            charactersIgnoringModifiers: event.charactersIgnoringModifiers, modifierFlags: event.modifierFlags)
        {
            switch shortcut {
            // The panel opens Settings, as its 设置… row does.
            case .settings: model.requestSettings()
            case .quit: quit()
            }
            return true
        }
        #if DEBUG
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard let digit = event.charactersIgnoringModifiers.flatMap(Int.init) else { return false }
            let modifier: MenuBarModel.ShortcutModifier? =
                switch flags {
                case .command: .command
                case .option: .option
                case .control: .control
                default: nil
                }
            guard let modifier else { return false }
            return model.handleDebugShortcut(digit: digit, modifier: modifier)
        #else
            return false
        #endif
    }

    /// Esc closes the flyout first, then the panel.
    func escape() {
        if !model.goBack() { closePanel() }
    }

    // MARK: Status icon

    /// Redraws the icon whenever the core state changes.
    private func observeStatus() {
        withObservationTracking {
            updateIcon()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeStatus() }
        }
    }

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        guard let image = StatusIcon.image() else {
            Log.menuBar.fault("the app's asset catalog has no \(StatusIcon.assetName, privacy: .public)")
            button.title = "Mew"
            return
        }
        button.image = image
        button.appearsDisabled = !model.isCoreRunning
    }
}
