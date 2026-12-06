import AppKit
import AppKitBridge
import Platform
import SwiftUI

/// The whole panel: hero, switches, then the middle (`PanelMiddle`), then the
/// bottom menu (`BottomMenu`). Includes the room for its own shadow
/// (`PanelMetrics.shadowInsets`), so the window around it stays transparent.
///
/// The panel always takes its own height and sits at the top of whatever space it gets,
/// so a window taller than the panel only adds transparent room below it, where SwiftUI
/// animates the panel's bottom edge. `panelHeightChanged` tells the window where the
/// panel ends. Second-level lists open beside it, in a flyout (`FlyoutView`).
public struct MenuBarView: View {
    private let model: MenuBarModel
    private let maxHeight: CGFloat
    private let panelHeightChanged: (CGFloat) -> Void
    private let dismiss: () -> Void
    private let openMainWindow: (OpenWindowAction) -> Void
    private let presentSettings: (OpenSettingsAction) -> Void
    @State private var scroll: MiddleScrollState
    private let partFramesChanged: ((PanelPart, CGRect) -> Void)?
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `maxHeight` caps the panel itself (not its shadow) to fit the screen
    /// (`PanelMetrics.heightCap`); `panelHeightChanged` reports the panel's laid-out height
    /// (not its shadow), final at once while it is still animating; `dismiss` closes the
    /// window.
    public init(
        model: MenuBarModel,
        maxHeight: CGFloat,
        panelHeightChanged: @escaping (CGFloat) -> Void,
        dismiss: @escaping () -> Void,
        openMainWindow: @escaping (OpenWindowAction) -> Void,
        presentSettings: @escaping (OpenSettingsAction) -> Void
    ) {
        self.init(
            model: model, maxHeight: maxHeight, scroll: MiddleScrollState(),
            partFramesChanged: nil, panelHeightChanged: panelHeightChanged, dismiss: dismiss,
            openMainWindow: openMainWindow, presentSettings: presentSettings)
    }

    /// For tests and renders: `scroll` lets them read where rows sit;
    /// `partFramesChanged` reports where each part of the panel sits, in the panel's
    /// coordinates, whenever its layout changes.
    init(
        model: MenuBarModel,
        maxHeight: CGFloat,
        scroll: MiddleScrollState = MiddleScrollState(),
        partFramesChanged: ((PanelPart, CGRect) -> Void)?,
        panelHeightChanged: @escaping (CGFloat) -> Void,
        dismiss: @escaping () -> Void,
        openMainWindow: @escaping (OpenWindowAction) -> Void,
        presentSettings: @escaping (OpenSettingsAction) -> Void
    ) {
        self.model = model
        self.maxHeight = maxHeight
        self.panelHeightChanged = panelHeightChanged
        self.dismiss = dismiss
        self.openMainWindow = openMainWindow
        self.presentSettings = presentSettings
        _scroll = State(initialValue: scroll)
        self.partFramesChanged = partFramesChanged
    }

    public var body: some View {
        let motion = reduceMotion ? nil : PanelMotion.expand
        content
            .frame(width: PanelMetrics.width)
            .frame(maxHeight: maxHeight)
            .animation(motion, value: model.mode)
            .onChange(of: model.settingsRequests) { showSettings() }
            .coordinateSpace(.named(PanelSurface.coordinateSpace))
            // The content's height, up to the cap, whatever height the window offers.
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                panelHeightChanged(height)
            }
            .panelChrome(
                material: model.material, systemMaterial: model.systemMaterial,
                isDark: colorScheme == .dark
            )
            .padding(
                EdgeInsets(
                    top: PanelMetrics.shadowInsets.top,
                    leading: PanelMetrics.shadowInsets.left,
                    bottom: PanelMetrics.shadowInsets.bottom,
                    trailing: PanelMetrics.shadowInsets.right
                )
            )
            .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Hero, switches, middle and bottom menu. Hero, switches and bottom menu keep one
    /// height in every state (a state banner is the one exception); only the middle changes,
    /// with the mode.
    private var content: some View {
        VStack(spacing: 0) {
            HeroView(
                model: model, openSettings: showSettings,
                openMainWindow: {
                    dismiss()
                    openMainWindow(openWindow)
                }
            )
            .reportFrame(.hero, to: partFramesChanged)
            ControlsSection(model: model)
                .reportFrame(.controls, to: partFramesChanged)
            Hairline()
            PanelMiddle(model: model, scroll: scroll)
                .frame(maxHeight: .infinity, alignment: .top)
                .reportFrame(.middle, to: partFramesChanged)
            Hairline()
            BottomMenu(
                model: model, checkForUpdates: checkForUpdates, openSettings: showSettings,
                quit: { NSApp.terminate(nil) }, dismiss: dismiss
            )
            .reportFrame(.bottomMenu, to: partFramesChanged)
        }
    }

    private func showSettings() {
        dismiss()
        presentSettings(openSettings)
    }

    /// Sparkle's window opens over other apps only once Mew is active.
    private func checkForUpdates() {
        dismiss()
        NSApp.activate(ignoringOtherApps: true)
        model.checkForUpdates()
    }
}

/// The panel's parts, top to bottom, for `partFramesChanged`.
enum PanelPart: Hashable {
    case hero
    case controls
    case middle
    case bottomMenu
}

extension View {
    /// Reports this part's frame in the panel whenever its layout changes; nothing without
    /// a receiver.
    @ViewBuilder
    fileprivate func reportFrame(_ part: PanelPart, to report: ((PanelPart, CGRect) -> Void)?) -> some View {
        if let report {
            onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(PanelSurface.coordinateSpace))
            } action: { frame in
                report(part, frame)
            }
        } else {
            self
        }
    }
}

#if DEBUG
    #Preview {
        MenuBarView(
            model: MenuBarModel(platform: .mock()), maxHeight: 900, panelHeightChanged: { _ in }, dismiss: {},
            openMainWindow: { _ in }, presentSettings: { _ in })
    }
#endif
