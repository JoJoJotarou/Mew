import AppKit
import Observation
import SwiftUI

/// The flyout window's content: one card, with the panel's material, corners, shadow and
/// rows, that shows the open second-level list.
///
/// The window is the whole column beside the panel and never moves; the card is drawn at
/// the opening row (`FlyoutPresentation.placement`), as tall as its list. Swapping lists
/// glides the card to the new row and height while the old list fades out and the new one
/// fades in inside it; the card's material never leaves, so nothing turns see-through.
/// While no list is open, the window holds no card: nothing in it follows the model.
public struct FlyoutView: View {
    private let model: MenuBarModel
    private let presentation: FlyoutPresentation
    private let hoveredEntryID: String?
    private let heightChanged: (CGFloat) -> Void
    private let dismiss: () -> Void
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How far it slides out from the main panel as it appears.
    public static let slideDistance: CGFloat = 4
    /// A swap's lists, inside the gliding card: the old one blurs away, the new one comes
    /// into focus, both within the card's glide (`PanelMotion.expand`, 0.25 s). They overlap
    /// only while both are faint and blurred: two sharp lists on top of each other read as
    /// a muddle, and a gap between them as a blink.
    static let listOut = Animation.easeOut(duration: 0.12)
    static let listIn = Animation.easeOut(duration: 0.18).delay(0.06)
    static let listFade = AnyTransition.modifier(
        active: ListFade(blur: 6, opacity: 0), identity: ListFade(blur: 0, opacity: 1))

    /// `heightChanged` reports the open list's laid-out height; `dismiss` closes the panel,
    /// for a submenu action that hands over to another app.
    public init(
        model: MenuBarModel,
        presentation: FlyoutPresentation,
        heightChanged: @escaping (CGFloat) -> Void = { _ in },
        dismiss: @escaping () -> Void
    ) {
        self.init(
            model: model,
            presentation: presentation,
            hoveredEntryID: nil,
            heightChanged: heightChanged,
            dismiss: dismiss
        )
    }

    init(
        model: MenuBarModel,
        presentation: FlyoutPresentation,
        hoveredEntryID: String? = nil,
        heightChanged: @escaping (CGFloat) -> Void,
        dismiss: @escaping () -> Void
    ) {
        self.model = model
        self.presentation = presentation
        self.hoveredEntryID = hoveredEntryID
        self.heightChanged = heightChanged
        self.dismiss = dismiss
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            if presentation.isShown, let placement = presentation.placement, let detail = presentation.detail {
                card(detail, at: placement)
                    .transition(
                        .opacity.combined(
                            with: .offset(x: Self.slide(side: placement.side, reduceMotion: reduceMotion))))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A menu-like surface, like the panel (`MenuBarView`): controls look active whether
        // or not the window is key.
        .environment(\.controlActiveState, .key)
    }

    private func card(_ detail: MenuBarModel.Detail, at placement: FlyoutPlacement) -> some View {
        #if DEBUG
            let hoveredEntryID = hoveredEntryID ?? presentation.benchmarkHoveredEntryID
        #endif
        let window = presentation.windowFrame
        return ZStack(alignment: .top) {
            DetailList(
                model: model,
                detail: detail,
                maxHeight: placement.panelFrame.height,
                hoveredEntryID: hoveredEntryID,
                dismiss: dismiss,
                openSettings: { PanelSettingsOpener.open(dismiss: dismiss, openSettings: openSettings) }
            )
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                guard presentation.listHeightChanged(height, of: detail) else { return }
                heightChanged(height)
            }
            .id(detail)
            .transition(
                .asymmetric(
                    insertion: Self.listFade.animation(Self.listIn),
                    removal: Self.listFade.animation(Self.listOut)))
        }
        .frame(width: PanelMetrics.flyoutWidth, height: presentation.height, alignment: .top)
        .panelChrome(material: model.material, isDark: colorScheme == .dark)
        .offset(x: placement.panelFrame.minX - window.minX, y: window.maxY - placement.panelFrame.maxY)
    }

    /// How far the card sits from its place while hidden: nearer the main panel, so it
    /// slides away from it as it fades in and back as it fades out. Reduce Motion keeps the
    /// fades but drops the slide.
    static func slide(side: FlyoutPlacement.Side, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion else { return 0 }
        return side == .left ? slideDistance : -slideDistance
    }
}

/// A list on its way in or out of the card on a swap.
private struct ListFade: ViewModifier {
    let blur: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content.blur(radius: blur).opacity(opacity)
    }
}

/// What the flyout window shows: the open list, where its card goes and whether it shows.
/// The card fades (and slides) in on a first `show`, glides on a swap while its lists blur
/// across, and fades out on `dismiss`, after which it holds no list. A hidden card is not
/// in the view at all, so nothing of it follows the model.
@Observable
public final class FlyoutPresentation {
    /// Runs a change with `animation` (none: at once) and calls back once it has settled.
    public typealias Animator = (_ animation: Animation?, _ change: () -> Void, _ settled: @escaping () -> Void) -> Void

    public static let panelMotion: Animator = { animation, change, settled in
        guard let animation else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, change)
            settled()
            return
        }
        withAnimation(animation, change, completion: settled)
    }

    /// The card's motion: its fade, slide and glide.
    public static let motion = PanelMotion.expand

    /// The window the card is drawn in, on screen.
    public let windowFrame: NSRect
    /// The open list, or the one fading out; nil once the card has gone.
    public private(set) var detail: MenuBarModel.Detail?
    /// Where the card goes.
    public private(set) var placement: FlyoutPlacement?
    /// The card's height: its list's, less than the placement's while a search narrows it.
    public private(set) var height: CGFloat = 0
    var isShown: Bool
    #if DEBUG
        /// The row the panel benchmark hovers, as the list's own hover override would.
        public var benchmarkHoveredEntryID: String?
    #endif
    @ObservationIgnored private let animator: Animator
    @ObservationIgnored private let reduceMotion: () -> Bool
    /// Counts shows and dismissals: a fade-out that ends after the card was shown again
    /// leaves it alone.
    @ObservationIgnored private var generation = 0

    /// `animator` runs every change; tests settle it by hand.
    /// `reduceMotion` drops the glide on a swap.
    public init(
        windowFrame: NSRect,
        animator: @escaping Animator = FlyoutPresentation.panelMotion,
        reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.windowFrame = windowFrame
        self.animator = animator
        self.reduceMotion = reduceMotion
        isShown = false
    }

    /// Renders and layout tests: `detail` already shown in a window around its card.
    init(showing detail: MenuBarModel.Detail, at placement: FlyoutPlacement) {
        windowFrame = placement.windowFrame
        animator = FlyoutPresentation.panelMotion
        reduceMotion = { false }
        self.detail = detail
        self.placement = placement
        height = placement.panelFrame.height
        isShown = true
    }

    /// Shows `detail` at `placement`. With no card yet, it is put there at once and fades
    /// in; otherwise (a swap, or a card still fading out) the card glides to its new place
    /// and height and the lists blur across inside it.
    public func show(_ detail: MenuBarModel.Detail, at placement: FlyoutPlacement) {
        generation += 1
        guard self.detail != nil else {
            animator(
                nil,
                {
                    self.placement = placement
                    height = placement.panelFrame.height
                    self.detail = detail
                }, {})
            animator(Self.motion, { isShown = true }, {})
            return
        }
        animator(
            reduceMotion() ? nil : Self.motion,
            {
                self.placement = placement
                height = placement.panelFrame.height
            }, {})
        animator(
            Self.motion,
            {
                self.detail = detail
                isShown = true
            }, {})
    }

    /// Fades the card out, then lets go of its list and calls `completion`, unless the card
    /// was shown again meanwhile.
    public func dismiss(completion: @escaping () -> Void) {
        generation += 1
        let dismissal = generation
        animator(
            Self.motion, { isShown = false },
            { [weak self] in
                guard let self, generation == dismissal else { return }
                clear()
                completion()
            })
    }

    /// Takes the card away at once.
    public func clear() {
        generation += 1
        detail = nil
        placement = nil
        isShown = false
        #if DEBUG
            benchmarkHoveredEntryID = nil
        #endif
    }

    /// The list on screen reports its height; returns whether it is the open list's.
    func listHeightChanged(_ listHeight: CGFloat, of list: MenuBarModel.Detail) -> Bool {
        guard list == detail else { return false }
        if height != listHeight { height = listHeight }
        return true
    }
}
