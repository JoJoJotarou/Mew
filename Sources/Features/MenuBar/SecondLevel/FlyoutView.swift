import AppKit
import Observation
import SwiftUI

/// A second-level list in its own window beside the panel, with the panel's material,
/// corners, shadow and rows.
///
/// Like the main panel, it takes its own height (up to the placement's) and sits at the
/// top of its window: when a search shortens the list, the window keeps its size and only
/// transparent room grows below. `heightChanged` tells the window where the flyout ends.
/// The groups' flyout shows the groups or a group's nodes (`FlyoutLevels`); its window
/// has room for the taller of the two, so a push never resizes it.
public struct FlyoutView: View {
    private let model: MenuBarModel
    private let detail: MenuBarModel.Detail
    private let placement: FlyoutPlacement
    private let presentation: FlyoutPresentation
    private let hoveredEntryID: String?
    private let heightChanged: (CGFloat) -> Void
    private let dismiss: () -> Void
    private let presentSettings: (OpenSettingsAction) -> Void
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How far it slides out from the main panel as it appears.
    public static let slideDistance: CGFloat = 4

    /// `heightChanged` reports the flyout's laid-out height; `dismiss` closes the panel,
    /// for a submenu action that hands over to another app.
    public init(
        model: MenuBarModel,
        detail: MenuBarModel.Detail,
        placement: FlyoutPlacement,
        presentation: FlyoutPresentation,
        heightChanged: @escaping (CGFloat) -> Void,
        dismiss: @escaping () -> Void,
        presentSettings: @escaping (OpenSettingsAction) -> Void
    ) {
        self.init(
            model: model,
            detail: detail,
            placement: placement,
            presentation: presentation,
            hoveredEntryID: nil,
            heightChanged: heightChanged,
            dismiss: dismiss,
            presentSettings: presentSettings
        )
    }

    init(
        model: MenuBarModel,
        detail: MenuBarModel.Detail,
        placement: FlyoutPlacement,
        presentation: FlyoutPresentation,
        hoveredEntryID: String? = nil,
        heightChanged: @escaping (CGFloat) -> Void,
        dismiss: @escaping () -> Void,
        presentSettings: @escaping (OpenSettingsAction) -> Void
    ) {
        self.model = model
        self.detail = detail
        self.placement = placement
        self.presentation = presentation
        self.hoveredEntryID = hoveredEntryID
        self.heightChanged = heightChanged
        self.dismiss = dismiss
        self.presentSettings = presentSettings
    }

    public var body: some View {
        #if DEBUG
            let hoveredEntryID = hoveredEntryID ?? presentation.benchmarkHoveredEntryID
        #endif
        Group {
            if detail.flyout == .groups {
                FlyoutLevels(
                    model: model, opened: detail, maxHeight: placement.panelFrame.height,
                    hoveredEntryID: hoveredEntryID, dismiss: dismiss, openSettings: showSettings)
            } else {
                DetailList(
                    model: model,
                    detail: detail,
                    maxHeight: placement.panelFrame.height,
                    hoveredEntryID: hoveredEntryID,
                    dismiss: dismiss,
                    openSettings: showSettings
                )
            }
        }
        .frame(width: PanelMetrics.flyoutWidth)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            heightChanged(height)
        }
        .panelChrome(
            material: model.material, systemMaterial: model.systemMaterial,
            isDark: colorScheme == .dark, room: placement.windowInsets
        )
        .opacity(presentation.isShown || presentation.isHeld ? 1 : 0)
        .offset(
            x: Self.slide(
                side: placement.side, isShown: presentation.isShown, isHeld: presentation.isHeld,
                reduceMotion: reduceMotion)
        )
        .padding(placement.windowInsets)
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear {
            withAnimation(PanelMotion.expand) { presentation.isShown = true }
        }
    }

    private func showSettings() {
        dismiss()
        presentSettings(openSettings)
    }

    /// How far the flyout sits from its place: nearer the main panel until it shows, so it
    /// slides away from it as it fades in and back as it fades out. Reduce Motion keeps the
    /// fades but drops the slide; a held flyout fades where it is.
    static func slide(side: FlyoutPlacement.Side, isShown: Bool, isHeld: Bool, reduceMotion: Bool) -> CGFloat {
        guard !isShown, !isHeld, !reduceMotion else { return 0 }
        return side == .left ? slideDistance : -slideDistance
    }
}

/// The groups' flyout's two levels, like a navigation stack inside one window: the groups,
/// or a group's nodes pushed over them. A push slides the nodes in from the trailing edge
/// as the groups leave to the leading edge; back does the reverse. The flyout's height
/// moves to the new level's in the same animation, inside a window already tall enough
/// for either (`FlyoutPlacement.roomHeight`), so the window never resizes and only the
/// flyout's bottom edge glides. Reduce Motion cross-fades the levels instead.
struct FlyoutLevels: View {
    let model: MenuBarModel
    let maxHeight: CGFloat
    let hoveredEntryID: String?
    let dismiss: () -> Void
    let openSettings: () -> Void
    /// The level on screen: follows the model's list while it stays in this flyout, and
    /// keeps the last one while the flyout fades out.
    @State private var shown: MenuBarModel.Detail
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `opened` is the level the flyout opens at: the groups, or a group's nodes.
    init(
        model: MenuBarModel, opened: MenuBarModel.Detail, maxHeight: CGFloat, hoveredEntryID: String?,
        dismiss: @escaping () -> Void, openSettings: @escaping () -> Void
    ) {
        self.model = model
        self.maxHeight = maxHeight
        self.hoveredEntryID = hoveredEntryID
        self.dismiss = dismiss
        self.openSettings = openSettings
        _shown = State(initialValue: opened)
    }

    var body: some View {
        ZStack(alignment: .top) {
            DetailList(
                model: model, detail: shown, maxHeight: maxHeight, hoveredEntryID: hoveredEntryID,
                dismiss: dismiss, openSettings: openSettings
            )
            .id(shown)
            .transition(transition(isPushed: shown != .groups))
        }
        .frame(height: DetailList.shownHeight(of: shown, in: model, cappedAt: maxHeight), alignment: .top)
        .clipped()
        .onChange(of: model.detail) { _, detail in
            guard let detail, detail.flyout == .groups, detail != shown else { return }
            withAnimation(PanelMotion.expand) { shown = detail }
        }
    }

    /// A level enters and leaves on its own side: the groups on the leading one, nodes on
    /// the trailing one.
    private func transition(isPushed: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .move(edge: isPushed ? .trailing : .leading)
    }
}

/// Whether a flyout shows: it fades in (and slides) as it appears, and fades out on
/// `dismiss` before its window goes away, unless the flyout replacing it holds it (`hold()`).
@Observable
public final class FlyoutPresentation {
    /// Runs a change with the panel's motion and calls back once it has settled.
    public typealias Animator = (_ change: () -> Void, _ settled: @escaping () -> Void) -> Void

    public static let panelMotion: Animator = { change, settled in
        withAnimation(PanelMotion.expand, change, completion: settled)
    }

    var isShown: Bool
    /// The flyout replacing this one fades in above it: its window fades it out instead,
    /// staying opaque under the new one (`MenuBarController`), so the view stays as it is.
    private(set) var isHeld = false
    #if DEBUG
        /// The row the panel benchmark hovers, as the list's own hover override would.
        public var benchmarkHoveredEntryID: String?
    #endif
    @ObservationIgnored private let animator: Animator

    /// `animator` runs the fade that takes it away; tests settle it by hand.
    public convenience init(animator: @escaping Animator = FlyoutPresentation.panelMotion) {
        self.init(isShown: false, animator: animator)
    }

    /// Renders start shown, with no animation to wait for.
    init(isShown: Bool, animator: @escaping Animator = FlyoutPresentation.panelMotion) {
        self.isShown = isShown
        self.animator = animator
    }

    /// Fades the flyout out, then calls `completion`, which takes its window away.
    public func dismiss(completion: @escaping () -> Void) {
        animator({ isShown = false }, completion)
    }

    /// Stops the view's own fade: called in the same turn as `dismiss`, before a frame shows.
    public func hold() {
        isHeld = true
    }
}
