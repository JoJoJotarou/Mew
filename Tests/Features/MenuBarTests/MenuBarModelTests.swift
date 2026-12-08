import CoreFoundation
import Profiles
import Runtime
import Testing

@testable import MenuBarFeature

@MainActor
struct MenuBarModelTests {
    @Test func tracksCoreStateAndOpenCloseCallbacks() {
        final class StateBox {
            var state: CoreState = .stopped
        }
        let stateBox = StateBox()
        var openChanges: [Bool] = []
        var openedMain = 0
        var openedSettings = 0
        var quits = 0

        let model = MenuBarModel(
            coreState: { stateBox.state },
            onOpenMainWindow: { openedMain += 1 },
            onOpenSettings: { openedSettings += 1 },
            onQuit: { quits += 1 },
            onPanelOpenChange: { openChanges.append($0) }
        )

        #expect(!model.isCoreRunning)
        #expect(model.activeProfileSummary == nil)

        stateBox.state = .running(
            CoreRunningInfo(
                profile: .subscription(id: "sub-1", name: "Tokyo"),
                ports: CorePorts(mixed: 7890, controller: 9090),
                mode: .rule,
                overrides: []
            )
        )
        #expect(model.isCoreRunning)
        #expect(model.activeProfileSummary == .subscription(id: "sub-1", name: "Tokyo"))

        model.panelDidOpen()
        #expect(model.isPanelOpen)
        #expect(openChanges == [true])

        model.requestOpenMainWindow()
        #expect(openedMain == 1)
        #expect(!model.isPanelOpen)
        #expect(openChanges == [true, false])

        model.panelDidOpen()
        model.requestOpenSettings()
        #expect(openedSettings == 1)
        #expect(!model.isPanelOpen)

        model.panelDidOpen()
        model.requestQuit()
        #expect(quits == 1)
        #expect(!model.isPanelOpen)
    }

    @Test func flyoutPushPopAndEscapeFlow() {
        let model = MenuBarModel()
        model.panelDidOpen()

        model.toggleFlyout(.groups(selectedGroup: nil), anchorOffset: 100)
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        #expect(model.flyoutAnchorOffset == 100)

        model.pushGroup(PanelRowID.groupDefault)
        #expect(model.activeFlyout == .groups(selectedGroup: PanelRowID.groupDefault))

        #expect(model.escape())
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        #expect(model.isPanelOpen)

        #expect(model.escape())
        #expect(model.activeFlyout == nil)
        #expect(model.isPanelOpen)

        #expect(!model.escape())
        #expect(!model.isPanelOpen)
    }

    @Test func openFlyoutReassigningSameFlyoutClearsPendingFocusFlag() {
        let model = MenuBarModel()
        model.panelDidOpen()

        model.openFlyout(.subscriptions, anchorOffset: 80, focusFirst: true)
        #expect(model.keyboard.flyoutFocusedRowID == PanelRowID.subscriptionManage)

        // Reassigning the same flyout must not leave `pendingKeyboardFocusFirst` armed for the next open.
        model.openFlyout(.subscriptions, anchorOffset: 80, focusFirst: true)
        model.closeFlyout()
        model.openFlyout(.groups(selectedGroup: nil), anchorOffset: 100, focusFirst: false)
        #expect(model.keyboard.flyoutFocusedRowID == nil)
    }

    @Test func panelClickBeganPreventsImmediateReopenOfSameFlyoutKind() {
        let model = MenuBarModel()
        model.panelDidOpen()
        model.toggleFlyout(.subscriptions, anchorOffset: 80)
        #expect(model.activeFlyout == .subscriptions)

        model.panelClickBegan()
        #expect(model.activeFlyout == nil)

        model.toggleFlyout(.subscriptions, anchorOffset: 80)
        #expect(model.activeFlyout == nil)

        model.toggleFlyout(.core, anchorOffset: 136)
        #expect(model.activeFlyout == .core)
    }

    @Test func keyboardNavigationOpensPushesAndActivatesRows() {
        var openedSettings = 0
        let model = MenuBarModel(onOpenSettings: { openedSettings += 1 })
        model.panelDidOpen()

        // Navigate down to Proxy Groups (2nd row) and open with →.
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptions)
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.groups)
        #expect(model.openFocusedSubmenu())
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        #expect(model.keyboard.focusedRowID == PanelRowID.groupDefault)

        // Push into group with →.
        #expect(model.openFocusedSubmenu())
        #expect(model.activeFlyout == .groups(selectedGroup: PanelRowID.groupDefault))
        #expect(model.keyboard.focusedRowID == PanelRowID.nodeDirect)

        // ← steps back to groups, ← again closes flyout back to main panel.
        #expect(model.goBackFromKeyboard())
        #expect(model.activeFlyout == .groups(selectedGroup: nil))
        #expect(model.goBackFromKeyboard())
        #expect(model.activeFlyout == nil)
        #expect(model.keyboard.focusedRowID == PanelRowID.groups)

        // Navigate to Settings… and press Return.
        _ = model.moveFocusDown()  // core
        _ = model.moveFocusDown()  // settings
        #expect(model.keyboard.focusedRowID == PanelRowID.settings)
        #expect(model.activateFocusedRow())
        #expect(openedSettings == 1)
        #expect(!model.isPanelOpen)
    }
}
