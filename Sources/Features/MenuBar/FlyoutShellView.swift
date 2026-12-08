import AppKit
import AppKitBridge
import DesignSystem
import Observation
import Runtime
import SwiftUI

/// Animation state for a flyout window: starts visible for off-screen renders, or starts
/// hidden when presented on screen so it fades and slides smoothly into view.
@Observable
public final class FlyoutPresentation {
    public typealias Animator = (_ change: () -> Void, _ settled: @escaping () -> Void) -> Void

    public static let panelMotion: Animator = { change, settled in
        withAnimation(Motion.expand, change, completion: settled)
    }

    var isShown: Bool
    @ObservationIgnored private let animator: Animator

    public convenience init(animator: @escaping Animator = FlyoutPresentation.panelMotion) {
        self.init(isShown: false, animator: animator)
    }

    public init(isShown: Bool, animator: @escaping Animator = FlyoutPresentation.panelMotion) {
        self.isShown = isShown
        self.animator = animator
    }

    public func dismiss(completion: @escaping () -> Void) {
        animator({ isShown = false }, completion)
    }
}

/// Second-level flyout shell rendered beside the main panel at `Metrics.flyoutWidth`.
///
/// Shares `PanelChrome`, keeps the same window when pushing into a group's nodes, and
/// lays out keyboard-navigable shell entries until M2-04..M2-09 replace each section.
public struct FlyoutShellView: View {
    private let model: MenuBarModel
    private let initialFlyout: Flyout
    private let placement: FlyoutPlacement
    private let presentation: FlyoutPresentation
    private let heightChanged: (CGFloat) -> Void
    @State private var shown: Flyout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public static let slideDistance: CGFloat = 4

    public init(
        model: MenuBarModel,
        flyout: Flyout,
        placement: FlyoutPlacement,
        presentation: FlyoutPresentation = FlyoutPresentation(isShown: true),
        heightChanged: @escaping (CGFloat) -> Void = { _ in }
    ) {
        self.model = model
        self.initialFlyout = flyout
        self.placement = placement
        self.presentation = presentation
        self.heightChanged = heightChanged
        _shown = State(initialValue: flyout)
    }

    public var body: some View {
        let cappedHeight = model.flyoutContentHeight(for: shown, cappedAt: placement.panelFrame.height)

        flyoutContent(for: shown)
            .frame(width: Metrics.flyoutWidth, height: cappedHeight, alignment: .top)
            .clipped()
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                heightChanged(height)
            }
            .panelChrome(room: placement.windowInsets)
            .opacity(presentation.isShown ? 1 : 0)
            .offset(x: Self.slide(side: placement.side, isShown: presentation.isShown, reduceMotion: reduceMotion))
            .padding(placement.windowInsets)
            .frame(maxHeight: .infinity, alignment: .top)
            .onAppear {
                if !presentation.isShown {
                    withAnimation(Motion.expand) { presentation.isShown = true }
                }
            }
            .onChange(of: model.activeFlyout) { _, newValue in
                guard let newValue, newValue.kind == initialFlyout.kind, newValue != shown else { return }
                withAnimation(reduceMotion ? nil : Motion.expand) {
                    shown = newValue
                }
            }
    }

    @ViewBuilder
    private func flyoutContent(for flyout: Flyout) -> some View {
        if flyout.kind == .groups {
            ZStack(alignment: .top) {
                switch flyout {
                case .groups(selectedGroup: nil):
                    ProxyGroupsFlyoutView(model: model)
                        .id(flyout)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading))
                case .groups(selectedGroup: .some(let groupName)):
                    ProxyNodeListView(model: model, groupName: groupName)
                        .id(flyout)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                case .subscriptions, .core:
                    EmptyView()
                }
            }
        } else {
            let layout = FlyoutShellLayout(rows: model.flyoutRows(for: flyout).count)
            content(for: flyout, layout: layout)
        }
    }

    static func slide(side: FlyoutPlacement.Side, isShown: Bool, reduceMotion: Bool) -> CGFloat {
        guard !isShown, !reduceMotion else { return 0 }
        return side == .left ? slideDistance : -slideDistance
    }

    @ViewBuilder
    private func content(for flyout: Flyout, layout: FlyoutShellLayout) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                rows(for: flyout)
            }
            .padding(.top, layout.contentTop)
            .padding(.bottom, FlyoutShellLayout.bottomPadding)
            .scrollBarWithoutTrack()
        }
    }

    @ViewBuilder
    private func rows(for flyout: Flyout) -> some View {
        switch flyout {
        case .subscriptions:
            shellInfoRow(
                title: activeSubscriptionTitle,
                icon: "checkmark.circle"
            )
            shellActionRow(
                id: PanelRowID.subscriptionManage,
                title: Text("Manage Subscriptions…", bundle: .module),
                icon: "list.bullet"
            ) {
                model.activateRow(rowID: PanelRowID.subscriptionManage)
            }
        case .groups:
            EmptyView()
        case .core:
            shellActionRow(
                id: PanelRowID.coreCloseConnections,
                title: Text("Close All Connections", bundle: .module),
                icon: "xmark.circle"
            ) {
                model.activateRow(rowID: PanelRowID.coreCloseConnections)
            }
            .disabled(!model.isCoreRunning)
            shellActionRow(
                id: PanelRowID.coreRestart,
                title: Text("Restart Core", bundle: .module),
                icon: "arrow.clockwise"
            ) {
                model.activateRow(rowID: PanelRowID.coreRestart)
            }
            shellActionRow(
                id: PanelRowID.coreSettings,
                title: Text("Core Settings…", bundle: .module),
                icon: "gearshape"
            ) {
                model.activateRow(rowID: PanelRowID.coreSettings)
            }
        }
    }

    private func shellInfoRow(title: Text, icon: String) -> some View {
        HStack(spacing: Metrics.columnSpacing) {
            RowIcon(systemName: icon)
            title
                .font(Typography.row)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: Metrics.columnSpacing)
        }
        .padding(.horizontal, Metrics.gutter)
        .frame(height: Metrics.rowHeight)
    }

    private func shellActionRow(
        id: String,
        title: Text,
        icon: String,
        opensFlyout: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = model.keyboard.isFlyoutOpen && model.keyboard.flyoutFocusedRowID == id
        return Button(action: action) {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: icon)
                title
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: Metrics.columnSpacing)
                if opensFlyout {
                    DisclosureChevron()
                }
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
    }

    private var activeSubscriptionTitle: Text {
        switch model.activeProfileSummary {
        case .standby:
            Text("Standby", bundle: .module)
        case .subscription(_, let name):
            Text(verbatim: name)
        case nil:
            Text("No active profile", bundle: .module)
        }
    }
}
