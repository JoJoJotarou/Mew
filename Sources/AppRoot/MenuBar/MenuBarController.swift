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
/// smoothly. A flyout gets a new window, sized and placed before it shows; swapping one
/// fades and slides the new window in above the old one, which fades out where it is but
/// stays opaque under the new one until that has come in: the desktop never shows through
/// two half-faded flyouts, and where they overlap the new one simply fades in over the old.
@MainActor
public final class MenuBarController: NSObject {
    private let model: MenuBarModel
    private let windows: WindowCoordinator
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
    private var flyout: Flyout?
    /// Flyouts fading out under the open one, bottom first.
    private var leaving: [Flyout] = []
    /// The flyout closed in this turn of the run loop: a click on another row closes the
    /// open list, then opens its own, and the new flyout covers the old one as it fades.
    private var justClosed: Flyout?
    /// Runs a closed flyout's own fade out; tests settle them by hand.
    var flyoutAnimator: FlyoutPresentation.Animator = FlyoutPresentation.panelMotion
    /// Fades a layer of a held flyout's window mask (`hold(_:under:)`); tests settle by hand.
    var fadeLayer: @MainActor (_ layer: CALayer, _ opacity: Float, _ settled: @escaping () -> Void) -> Void =
        MenuBarController.springFade
    /// Off in tests: windows are placed and sized, never put on screen.
    var showsWindows = true
    #if DEBUG
        /// For `FlyoutSwapCapture`: windows show without taking the keyboard, and real
        /// clicks pass through them.
        var showsWindowsPassively = false
    #endif
    /// ⌘Q; tests replace it.
    var quit: () -> Void = { NSApp.terminate(nil) }

    /// A flyout's window and what it shows.
    private final class Flyout {
        let detail: MenuBarModel.Detail
        let window = MenuBarPanel()
        let presentation: FlyoutPresentation
        let placement: FlyoutPlacement
        /// The flyout's laid-out height, without its shadow; less than its window's room
        /// while a search narrows its list.
        var height: CGFloat
        /// While it fades out under the flyout replacing it: its content's mask, the whole
        /// window fading and, above it, the new flyout's area staying opaque.
        var mask: (whole: CALayer, held: CALayer)?
        /// Mask fades that have not settled.
        var runningFades = 0

        init(detail: MenuBarModel.Detail, placement: FlyoutPlacement, animator: @escaping FlyoutPresentation.Animator) {
            self.detail = detail
            self.placement = placement
            presentation = FlyoutPresentation(animator: animator)
            height = placement.openingFrame.height
        }

        /// Takes the window off screen and drops its SwiftUI content. AppKit may keep an
        /// ordered-out window alive; without its content, a closed flyout's rows no longer
        /// follow the model.
        func tearDown() {
            window.orderOut(nil)
            window.contentView = nil
        }

        /// The flyout itself in window coordinates; the rest of the window is transparent.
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

    /// No side effects: call `install()` once the app has finished launching.
    public convenience init(model: AppModel) {
        self.init(model: model.menuBar, windows: model.windows)
    }

    init(model: MenuBarModel, windows: WindowCoordinator = WindowCoordinator()) {
        self.model = model
        self.windows = windows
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
            dismiss: { [weak self] in self?.closePanel() },
            openMainWindow: { [windows] open in
                windows.present { open(id: WindowCoordinator.mainWindowID) }
            },
            presentSettings: { [windows] open in windows.present { open() } }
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

    /// The flyout's window and where it sits, for tests.
    var flyoutWindow: NSWindow? { flyout?.window }
    var flyoutPlacement: FlyoutPlacement? { flyout?.placement }
    var flyoutFrameInWindow: NSRect? { flyout?.frameInWindow }
    /// Every flyout window still on screen, bottom first: the leaving ones, then the open one.
    var flyoutWindows: [NSWindow] { (leaving + [flyout].compactMap { $0 }).map(\.window) }
    /// A leaving flyout's mask, if the flyout above holds it: the area that stays opaque, on
    /// screen, and the opacity of that area and of the rest of the window.
    func heldMask(of window: NSWindow) -> (area: NSRect, held: Float, rest: Float)? {
        guard let flyout = leaving.first(where: { $0.window === window }), let mask = flyout.mask,
            let layer = window.contentView?.layer
        else { return nil }
        var area = mask.held.frame
        if layer.contentsAreFlipped() { area.origin.y = layer.bounds.height - area.maxY }
        return (area.offsetBy(dx: window.frame.minX, dy: window.frame.minY), mask.held.opacity, mask.whole.opacity)
    }
    #if DEBUG
        /// For `PanelBenchmark`, which hovers rows through it.
        var flyoutPresentation: FlyoutPresentation? { flyout?.presentation }
    #endif

    /// Keeps the flyout in step with the model's open list: shows it, swaps it, or closes
    /// it and hands the keyboard back to the panel.
    private func detailChanged() {
        let wanted = isOpen ? model.detail : nil
        // A group's nodes push inside the groups' flyout: the same window.
        guard wanted?.flyout != flyout?.detail.flyout else { return }
        closeFlyout(animated: true)
        if let wanted {
            showFlyout(wanted)
        } else if isOpen, takesKeyboard {
            panel.makeKey()
        }
    }

    /// Sizes and places a new window before it shows: its first item level with the row that
    /// opened it, as tall as its list up to the cap. It takes the keyboard for its search.
    private func showFlyout(_ detail: MenuBarModel.Detail) {
        guard let placement else {
            Log.menuBar.error("cannot show a flyout: the panel was never laid out")
            return
        }
        let main = panelFrameOnScreen
        let flyout = Flyout(
            detail: detail,
            placement: FlyoutPlacement(
                mainPanelFrame: main,
                rowTop: main.maxY - model.detailAnchor,
                contentHeight: FlyoutPlacement.contentHeight(of: detail, in: model, cappedAt: placement.maxPanelHeight),
                roomHeight: FlyoutPlacement.roomHeight(of: detail, in: model, cappedAt: placement.maxPanelHeight),
                maxHeight: placement.maxPanelHeight,
                visibleFrame: placement.visibleFrame
            ),
            animator: flyoutAnimator
        )
        let hosting = PanelHostingView(
            rootView: FlyoutView(
                model: model,
                detail: detail,
                placement: flyout.placement,
                presentation: flyout.presentation,
                heightChanged: { [weak flyout] height in flyout?.height = height },
                dismiss: { [weak self] in self?.closePanel() },
                presentSettings: { [windows] open in windows.present { open() } }
            )
        )
        hosting.sizingOptions = []
        flyout.window.contentView = hosting
        flyout.window.setFrame(flyout.placement.windowFrame, display: false)
        self.flyout = flyout
        // Ordered front after the flyout this click just closed, the new window is above it.
        if let replaced = justClosed, leaving.contains(where: { $0 === replaced }) {
            hold(replaced, under: flyout)
        }
        present(flyout.window)
    }

    /// Fades `old` out with its window's layer mask instead of its view: the whole window
    /// fades as a closing flyout does, except where `new` lies, which stays opaque until
    /// `new` has come in and then fades under it. The view keeps still; it has not drawn a
    /// frame of its own fade yet.
    private func hold(_ old: Flyout, under new: Flyout) {
        guard let content = old.window.contentView else { return }
        content.wantsLayer = true
        guard let layer = content.layer else { return }
        old.presentation.hold()
        var area = new.placement.openingFrame.offsetBy(dx: -old.window.frame.minX, dy: -old.window.frame.minY)
        if layer.contentsAreFlipped() { area.origin.y = layer.bounds.height - area.maxY }
        let whole = CALayer()
        whole.frame = layer.bounds
        whole.backgroundColor = .black
        let held = CALayer()
        held.frame = area
        held.backgroundColor = .black
        held.cornerRadius = PanelMetrics.cornerRadius
        held.cornerCurve = .continuous
        let mask = CALayer()
        mask.frame = layer.bounds
        mask.addSublayer(whole)
        mask.addSublayer(held)
        layer.mask = mask
        old.mask = (whole, held)
        // Then, under the new flyout, the held area fades too: the frosted material's
        // blur in the new window shows what lies behind it, so the old one must leave
        // it gradually, not in one frame.
        fade(old, whole) { [weak self] in
            if held.opacity > 0 { self?.fade(old, held) }
        }
    }

    /// Fades one layer of `flyout`'s mask out; the flyout goes once its last fade settles.
    private func fade(_ flyout: Flyout, _ layer: CALayer, then next: @escaping () -> Void = {}) {
        flyout.runningFades += 1
        fadeLayer(layer, 0) { [weak self] in
            next()
            flyout.runningFades -= 1
            guard flyout.runningFades == 0 else { return }
            self?.finishLeaving(flyout)
        }
    }

    private func finishLeaving(_ flyout: Flyout) {
        flyout.tearDown()
        leaving.removeAll { $0 === flyout }
    }

    /// `PanelMotion.expand`'s curve, a 0.25s spring without bounce, in Core Animation.
    private static func springFade(_ layer: CALayer, to opacity: Float, settled: @escaping () -> Void) {
        let animation = CASpringAnimation(perceptualDuration: 0.25, bounce: 0)
        animation.keyPath = "opacity"
        animation.fromValue = layer.presentation()?.opacity ?? layer.opacity
        animation.toValue = opacity
        animation.duration = animation.settlingDuration
        CATransaction.begin()
        CATransaction.setCompletionBlock(settled)
        layer.opacity = opacity
        layer.add(animation, forKey: "fade")
        CATransaction.commit()
    }

    /// Takes the flyout away: at once, with every flyout still fading, or after it fades
    /// out where it is.
    private func closeFlyout(animated: Bool) {
        guard animated else {
            for gone in leaving + [flyout].compactMap({ $0 }) { gone.tearDown() }
            leaving = []
            flyout = nil
            justClosed = nil
            return
        }
        guard let closing = flyout else { return }
        flyout = nil
        // What the closing flyout covered now shows through it: an older flyout's area held
        // under it fades out too.
        for older in leaving {
            if let held = older.mask?.held, held.opacity > 0 { fade(older, held) }
        }
        leaving.append(closing)
        justClosed = closing
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated { self?.justClosed = nil }
        }
        // Clicks pass through it while it fades.
        closing.window.ignoresMouseEvents = true
        closing.presentation.dismiss { [weak self] in
            // A held flyout goes when its mask has faded.
            guard closing.mask == nil else { return }
            self?.finishLeaving(closing)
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

    /// A mouse-down anywhere in the app while the panel is open. In the flyout it acts as
    /// usual. In the main panel it closes the flyout first, then acts as usual (on the
    /// flyout's own row that is all it does). In either window's transparent room, or in
    /// another of the app's windows, it closes both. Returns whether the click must not
    /// reach the window: it landed in transparent room.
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
