import AppKit
import Observation
import SwiftUI

/// A second-level list in its own window beside the panel, with the panel's material,
/// corners, shadow and rows.
///
/// Like the main panel, it takes its own height (up to the placement's) and sits at the
/// top of its window: when a search shortens the list, the window keeps its size and only
/// transparent room grows below. `heightChanged` tells the window where the flyout ends.
public struct FlyoutView: View {
    private let model: MenuBarModel
    private let detail: MenuBarModel.Detail
    private let placement: FlyoutPlacement
    private let presentation: FlyoutPresentation
    private let hoveredEntryID: String?
    private let heightChanged: (CGFloat) -> Void
    private let dismiss: () -> Void
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How far it slides out from the main panel as it appears.
    static let slideDistance: CGFloat = 4

    /// `heightChanged` reports the flyout's laid-out height; `dismiss` closes the panel,
    /// for a submenu action that hands over to another app.
    public init(
        model: MenuBarModel,
        detail: MenuBarModel.Detail,
        placement: FlyoutPlacement,
        presentation: FlyoutPresentation,
        heightChanged: @escaping (CGFloat) -> Void,
        dismiss: @escaping () -> Void
    ) {
        self.init(
            model: model,
            detail: detail,
            placement: placement,
            presentation: presentation,
            hoveredEntryID: nil,
            heightChanged: heightChanged,
            dismiss: dismiss
        )
    }

    init(
        model: MenuBarModel,
        detail: MenuBarModel.Detail,
        placement: FlyoutPlacement,
        presentation: FlyoutPresentation,
        hoveredEntryID: String? = nil,
        heightChanged: @escaping (CGFloat) -> Void,
        dismiss: @escaping () -> Void
    ) {
        self.model = model
        self.detail = detail
        self.placement = placement
        self.presentation = presentation
        self.hoveredEntryID = hoveredEntryID
        self.heightChanged = heightChanged
        self.dismiss = dismiss
    }

    public var body: some View {
        // It starts nearer the main panel and slides away from it.
        let slide = placement.side == .left ? Self.slideDistance : -Self.slideDistance
        #if DEBUG
            let hoveredEntryID = hoveredEntryID ?? presentation.benchmarkHoveredEntryID
        #endif
        DetailList(
            model: model,
            detail: detail,
            maxHeight: placement.panelFrame.height,
            hoveredEntryID: hoveredEntryID,
            dismiss: dismiss,
            openSettings: { PanelSettingsOpener.open(dismiss: dismiss, openSettings: openSettings) }
        )
        .frame(width: PanelMetrics.flyoutWidth)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            heightChanged(height)
        }
        .panelChrome(material: model.material, isDark: colorScheme == .dark)
        .opacity(presentation.isShown ? 1 : 0)
        .offset(x: presentation.isShown || reduceMotion ? 0 : slide)
        .padding(placement.windowInsets)
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear {
            withAnimation(PanelMotion.expand) { presentation.isShown = true }
        }
    }
}

/// Whether a flyout shows: it fades in (and slides) as it appears, and fades out on
/// `dismiss` before its window goes away.
@Observable
public final class FlyoutPresentation {
    var isShown: Bool
    #if DEBUG
        /// The row the panel benchmark hovers, as the list's own hover override would.
        public var benchmarkHoveredEntryID: String?
    #endif

    public convenience init() {
        self.init(isShown: false)
    }

    /// Renders start shown, with no animation to wait for.
    init(isShown: Bool) {
        self.isShown = isShown
    }

    /// Fades the flyout out, then calls `completion`, which takes its window away.
    public func dismiss(completion: @escaping () -> Void) {
        withAnimation(PanelMotion.expand) {
            isShown = false
        } completion: {
            completion()
        }
    }
}
