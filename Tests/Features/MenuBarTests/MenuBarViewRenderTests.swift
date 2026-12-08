import AppKit
import DesignSystem
import Profiles
import RenderSupport
import Runtime
import SwiftUI
import Testing

@testable import MenuBarFeature

@MainActor
struct MenuBarViewRenderTests {
    @Test func panelRunning() throws {
        let model = makeRunningModel()
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelRunningDark() throws {
        let model = makeRunningModel()
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelStopped() throws {
        let model = MenuBarModel(coreState: { .stopped })
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelStoppedDark() throws {
        let model = MenuBarModel(coreState: { .stopped })
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func panelFocusedRow() throws {
        let model = makeRunningModel()
        model.panelDidOpen()
        model.moveFocusDown()
        try renderPanel(model, appearance: .aqua)
    }

    @Test func panelFocusedRowDark() throws {
        let model = makeRunningModel()
        model.panelDidOpen()
        model.moveFocusDown()
        try renderPanel(model, appearance: .darkAqua)
    }

    @Test func flyoutGroups() throws {
        try renderGroupsFlyout(appearance: .aqua)
    }

    @Test func flyoutGroupsDark() throws {
        try renderGroupsFlyout(appearance: .darkAqua)
    }

    private func makeRunningModel() -> MenuBarModel {
        let info = CoreRunningInfo(
            profile: .subscription(id: "sub-1", name: "Tokyo High-Speed"),
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        return MenuBarModel(coreState: { .running(info) })
    }

    private func renderPanel(
        _ model: MenuBarModel,
        appearance: NSAppearance.Name,
        function: String = #function
    ) throws {
        let view = MenuBarView(model: model, maxHeight: 664)
            .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
        try render(view, appearance: appearance, function: function)
    }

    private func renderGroupsFlyout(
        appearance: NSAppearance.Name,
        function: String = #function
    ) throws {
        let model = makeRunningModel()
        model.panelDidOpen()
        model.openFlyout(.groups(selectedGroup: nil), anchorOffset: 100)
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let main = NSRect(x: 400, y: 300, width: Metrics.panelWidth, height: 320)
        let maxHeight: CGFloat = 664
        let flyout = Flyout.groups(selectedGroup: nil)
        let placement = FlyoutPlacement(
            mainPanelFrame: main,
            rowTop: 520,
            contentHeight: model.flyoutContentHeight(for: flyout, cappedAt: maxHeight),
            roomHeight: model.flyoutRoomHeight(for: flyout, cappedAt: maxHeight),
            maxHeight: maxHeight,
            visibleFrame: screen
        )
        let view = FlyoutShellView(
            model: model,
            flyout: flyout,
            placement: placement,
            presentation: FlyoutPresentation(isShown: true)
        )
        .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
        try render(view, size: placement.windowFrame.size, appearance: appearance, function: function)
    }
}
