import AppKit
import Observation
import SwiftUI

/// The flyout window's content: one card, with the panel's material, corners, shadow and
/// rows, that shows the open second-level list.
///
/// The window is the whole column beside the panel and never moves; the card is drawn at
/// the opening row (`FlyoutPresentation.placement`), as tall as its list. Its lists are
/// drawn from `FlyoutPresentation.lists`: the shown one, ones fading out and one being
/// built, hidden, before a swap starts. Swapping lists glides the card to the new row and
/// height while the old list fades out and the new one fades in inside it; the card's
/// material never leaves, so nothing turns see-through. While no list is open, the window
/// holds no card: nothing in it follows the model.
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
            if let placement = presentation.placement {
                card(at: placement)
                    .opacity(presentation.isShown ? 1 : 0)
                    .offset(
                        x: presentation.isShown ? 0 : Self.slide(side: placement.side, reduceMotion: reduceMotion)
                    )
                    .allowsHitTesting(presentation.isShown)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A menu-like surface, like the panel (`MenuBarView`): controls look active whether
        // or not the window is key.
        .environment(\.controlActiveState, .key)
    }

    private func card(at placement: FlyoutPlacement) -> some View {
        #if DEBUG
            let hoveredEntryID = hoveredEntryID ?? presentation.benchmarkHoveredEntryID
        #endif
        let window = presentation.windowFrame
        return ZStack(alignment: .top) {
            ForEach(presentation.lists) { list in
                DetailList(
                    model: model,
                    detail: list.detail,
                    maxHeight: list.placement.panelFrame.height,
                    hoveredEntryID: hoveredEntryID,
                    dismiss: dismiss,
                    openSettings: { PanelSettingsOpener.open(dismiss: dismiss, openSettings: openSettings) }
                )
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    guard presentation.listHeightChanged(height, of: list.detail) else { return }
                    heightChanged(height)
                }
                .opacity(list.isVisible ? 1 : 0)
                .offset(y: list.offset)
                .allowsHitTesting(list.isVisible && list.detail == presentation.detail)
            }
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

/// What the flyout window shows: the open list, where its card goes and whether it shows.
///
/// A list new to the card is first added to it hidden, with nothing else changing: building
/// a long list takes a frame of its own. Once it has been laid out, on the next turn of the
/// main run loop, the card fades (and slides) in on a first `show`, or glides on a swap while
/// its lists fade through. A list still in the card (one fading out) is shown at once. A
/// `show` replaces a list still being built, which never shows. `dismiss` fades the card out,
/// after which it holds no list: a hidden card is not in the view at all, so nothing of it
/// follows the model.
@Observable
public final class FlyoutPresentation {
    /// Runs a change with `animation` (none: at once) and calls back once it has settled.
    public typealias Animator = (_ animation: Animation?, _ change: () -> Void, _ settled: @escaping () -> Void) -> Void
    /// Runs `work` later, once the frame that laid out a new list has been committed.
    public typealias Hop = (_ work: @escaping @MainActor @Sendable () -> Void) -> Void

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

    public static let nextTurn: Hop = { work in
        DispatchQueue.main.async { work() }
    }

    /// The card's fade and slide as it comes and goes.
    public static let motion = PanelMotion.expand
    /// A swap's glide, its height and its lists' drift.
    public static let swapMotion = PanelMotion.swap
    /// A swap's lists: the old one fades out before the two could read as one muddle of
    /// names, the new one fades in over the glide.
    public static let listOut = Animation.easeOut(duration: 0.1)
    public static let listIn = Animation.easeOut(duration: 0.22).delay(0.06)
    /// How far a swap's lists drift with the glide: the old one away, the new one into place.
    public static let drift: CGFloat = 10

    /// A list in the card.
    struct CardList: Identifiable, Equatable {
        /// New each time a list is added, so its view is always built afresh and reports its
        /// height, even when the same list left the card in the same turn.
        let id: Int
        let detail: MenuBarModel.Detail
        var placement: FlyoutPlacement
        /// Where it is drawn from its place, down positive; 0 while shown.
        var offset: CGFloat
        var isVisible = false
        /// The generation it started fading out in; nil unless it is leaving.
        var leaving: Int?
    }

    /// The window the card is drawn in, on screen.
    public let windowFrame: NSRect
    /// The list the card shows, or the one fading out with it; nil until the first list has
    /// been laid out and once the card has gone.
    public private(set) var detail: MenuBarModel.Detail?
    /// Where the card goes.
    public private(set) var placement: FlyoutPlacement?
    /// The card's height: its list's, less than the placement's while a search narrows it.
    public private(set) var height: CGFloat = 0
    var isShown: Bool
    /// Every list in the card, in drawing order.
    private(set) var lists: [CardList] = []
    #if DEBUG
        /// The row the panel benchmark hovers, as the list's own hover override would.
        public var benchmarkHoveredEntryID: String?
    #endif
    @ObservationIgnored private let animator: Animator
    @ObservationIgnored private let hop: Hop
    @ObservationIgnored private let reduceMotion: () -> Bool
    /// Counts shows and dismissals: a fade-out, or a list's reveal, that comes after a newer
    /// one leaves the card alone.
    @ObservationIgnored private var generation = 0
    /// The list added hidden, waiting for its layout.
    @ObservationIgnored private var staged: MenuBarModel.Detail?
    /// Each list's last laid-out height.
    @ObservationIgnored private var listHeights: [MenuBarModel.Detail: CGFloat] = [:]

    /// `animator` runs every change and `hop` waits out a new list's first frame; tests run
    /// both by hand. `reduceMotion` drops the glide and the lists' drift on a swap.
    public init(
        windowFrame: NSRect,
        animator: @escaping Animator = FlyoutPresentation.panelMotion,
        hop: @escaping Hop = FlyoutPresentation.nextTurn,
        reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.windowFrame = windowFrame
        self.animator = animator
        self.hop = hop
        self.reduceMotion = reduceMotion
        isShown = false
    }

    /// Renders and layout tests: `detail` already shown in a window around its card.
    init(showing detail: MenuBarModel.Detail, at placement: FlyoutPlacement) {
        windowFrame = placement.windowFrame
        animator = FlyoutPresentation.panelMotion
        hop = FlyoutPresentation.nextTurn
        reduceMotion = { false }
        self.detail = detail
        self.placement = placement
        height = placement.panelFrame.height
        lists = [CardList(id: 0, detail: detail, placement: placement, offset: 0, isVisible: true)]
        isShown = true
    }

    /// Shows `detail` at `placement`: at once if the card still holds it, otherwise once it
    /// has been built and laid out, hidden, in the card.
    public func show(_ detail: MenuBarModel.Detail, at placement: FlyoutPlacement) {
        generation += 1
        // A card fading out stays: a click on another row closes the open list just before
        // it opens its own, in the same turn.
        if self.detail != nil, !isShown { animator(Self.motion, { isShown = true }, {}) }
        if self.detail != nil, detail != staged, lists.contains(where: { $0.detail == detail }) {
            animator(
                nil,
                {
                    dropStaged()
                    update(detail) { $0.placement = placement }
                }, {})
            reveal(detail)
            return
        }
        let drift = self.detail == nil ? 0 : contentDrift(to: placement)
        animator(
            nil,
            {
                dropStaged()
                if self.detail == nil {
                    self.placement = placement
                    height = placement.panelFrame.height
                }
                lists.append(CardList(id: generation, detail: detail, placement: placement, offset: drift))
            }, {})
        staged = detail
    }

    /// Fades the card out, then lets go of its lists and calls `completion`, unless the card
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
        lists = []
        staged = nil
        listHeights = [:]
        #if DEBUG
            benchmarkHoveredEntryID = nil
        #endif
    }

    /// A list in the card reports its height; returns whether it is the shown list's. The
    /// list being built reveals itself on its first report, on the next turn of the run loop.
    func listHeightChanged(_ listHeight: CGFloat, of list: MenuBarModel.Detail) -> Bool {
        guard lists.contains(where: { $0.detail == list }) else { return false }
        let isFirstReport = listHeights[list] == nil
        listHeights[list] = listHeight
        if list == staged {
            if isFirstReport {
                let stagedIn = generation
                hop { [weak self] in
                    guard let self, generation == stagedIn, staged == list else { return }
                    reveal(list)
                }
            }
            return false
        }
        guard list == detail else { return false }
        if height != listHeight { height = listHeight }
        return true
    }

    /// The animated part of a show: a first list fades the card in; otherwise the card glides
    /// to `new`'s place and height while the shown list fades out and `new` fades in.
    private func reveal(_ new: MenuBarModel.Detail) {
        staged = nil
        guard let target = lists.first(where: { $0.detail == new }) else { return }
        let listHeight = listHeights[new] ?? target.placement.panelFrame.height
        guard let old = detail else {
            animator(
                Self.motion,
                {
                    height = listHeight
                    update(new) { $0.isVisible = true }
                    detail = new
                    isShown = true
                }, {})
            return
        }
        let drift = contentDrift(to: target.placement)
        animator(
            reduceMotion() ? nil : Self.swapMotion,
            {
                placement = target.placement
                height = listHeight
                update(new) {
                    $0.offset = 0
                    $0.leaving = nil
                }
                if old != new { update(old) { $0.offset = -drift } }
            }, {})
        if old != new {
            let leaving = generation
            animator(
                Self.listOut,
                {
                    update(old) {
                        $0.isVisible = false
                        $0.leaving = leaving
                    }
                },
                { [weak self] in self?.remove(old, leftIn: leaving) })
        }
        animator(
            Self.listIn,
            {
                update(new) { $0.isVisible = true }
                detail = new
            }, {})
    }

    /// Where a list starts on a swap to `placement`: below its place when the new row is
    /// below the shown list's, above when it is above; the old list leaves the other way.
    private func contentDrift(to placement: FlyoutPlacement) -> CGFloat {
        guard !reduceMotion(), let current = self.placement else { return 0 }
        let (from, to) = (current.rowTop, placement.rowTop)
        return to < from ? Self.drift : to > from ? -Self.drift : 0
    }

    private func update(_ list: MenuBarModel.Detail, _ change: (inout CardList) -> Void) {
        guard let index = lists.firstIndex(where: { $0.detail == list }) else { return }
        change(&lists[index])
    }

    /// Drops the list being built before it ever shows.
    private func dropStaged() {
        guard let staged else { return }
        lists.removeAll { $0.detail == staged }
        listHeights[staged] = nil
        self.staged = nil
    }

    /// Lets go of a list once its fade-out has settled, unless it came back meanwhile.
    private func remove(_ list: MenuBarModel.Detail, leftIn leaving: Int) {
        guard lists.contains(where: { $0.detail == list && $0.leaving == leaving }) else { return }
        lists.removeAll { $0.detail == list }
        listHeights[list] = nil
    }
}
