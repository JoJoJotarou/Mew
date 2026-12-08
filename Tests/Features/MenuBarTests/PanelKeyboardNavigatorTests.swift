import AppKit
import Testing

@testable import MenuBarFeature

@MainActor
struct PanelKeyboardNavigatorTests {
    @Test func movesUpAndDownSkippingDisabledRowsAndWrapping() {
        let nav = PanelKeyboardNavigator(mainRows: [
            NavigableRow(id: "first", opensFlyout: true),
            NavigableRow(id: "disabled", isEnabled: false),
            NavigableRow(id: "second", opensFlyout: false),
            NavigableRow(id: "last", opensFlyout: false),
        ])

        #expect(nav.focusedRowID == nil)
        #expect(nav.moveDown() == .movedFocus(rowID: "first"))
        #expect(nav.focusedRowID == "first")
        #expect(nav.moveDown() == .movedFocus(rowID: "second"))
        #expect(nav.moveDown() == .movedFocus(rowID: "last"))
        #expect(nav.moveDown() == .movedFocus(rowID: "first"))
        #expect(nav.moveUp() == .movedFocus(rowID: "last"))
        #expect(nav.moveUp() == .movedFocus(rowID: "second"))
        #expect(nav.moveUp() == .movedFocus(rowID: "first"))
    }

    @Test func ignoresNavigationWhenNoEnabledRowsExist() {
        let nav = PanelKeyboardNavigator(mainRows: [
            NavigableRow(id: "a", isEnabled: false),
            NavigableRow(id: "b", isEnabled: false),
        ])

        #expect(nav.moveDown() == .ignored)
        #expect(nav.moveUp() == .ignored)
        #expect(nav.activate() == .ignored)
        #expect(nav.openSubmenu() == .ignored)
        #expect(nav.focusedRowID == nil)
    }

    @Test func tracksMainAndFlyoutFocusSeparatelyThroughPushPopAndBack() {
        let nav = PanelKeyboardNavigator(mainRows: [
            NavigableRow(id: "subs", opensFlyout: true),
            NavigableRow(id: "groups", opensFlyout: true),
            NavigableRow(id: "settings", opensFlyout: false),
        ])

        _ = nav.moveDown()
        _ = nav.moveDown()
        #expect(nav.mainFocusedRowID == "groups")
        #expect(nav.openSubmenu() == .openFlyout(rowID: "groups"))

        // Opening flyout focuses first enabled flyout row while preserving mainFocusedRowID.
        nav.setFlyoutState(
            isOpen: true,
            isPushed: false,
            rows: [
                NavigableRow(id: "g1", opensFlyout: true),
                NavigableRow(id: "g2", opensFlyout: true),
            ],
            focusFirst: true
        )
        #expect(nav.isFlyoutOpen)
        #expect(nav.focusedRowID == "g1")
        #expect(nav.mainFocusedRowID == "groups")

        _ = nav.moveDown()
        #expect(nav.flyoutFocusedRowID == "g2")
        #expect(nav.openSubmenu() == .openFlyout(rowID: "g2"))

        // Push into group's nodes.
        nav.setFlyoutState(
            isOpen: true,
            isPushed: true,
            rows: [
                NavigableRow(id: "n1"),
                NavigableRow(id: "n2"),
            ],
            focusFirst: true
        )
        #expect(nav.hasPushedFlyoutLevel)
        #expect(nav.focusedRowID == "n1")
        #expect(nav.activate() == .activate(rowID: "n1"))

        // ← pops pushed level first and restores focus to g2.
        #expect(nav.goBack() == .popFlyoutLevel)
        nav.setFlyoutState(
            isOpen: true,
            isPushed: false,
            rows: [
                NavigableRow(id: "g1", opensFlyout: true),
                NavigableRow(id: "g2", opensFlyout: true),
            ]
        )
        #expect(!nav.hasPushedFlyoutLevel)
        #expect(nav.flyoutFocusedRowID == "g2")

        // ← again closes flyout and restores focus to main panel row.
        #expect(nav.goBack() == .closeFlyout)
        #expect(!nav.isFlyoutOpen)
        #expect(nav.focusedRowID == "groups")

        // ← at main panel does nothing.
        #expect(nav.goBack() == .ignored)
    }

    @Test func escapeStepsBackThroughLevelsThenClosesPanel() {
        let nav = PanelKeyboardNavigator(mainRows: [NavigableRow(id: "groups", opensFlyout: true)])
        _ = nav.moveDown()
        nav.setFlyoutState(isOpen: true, isPushed: true, rows: [NavigableRow(id: "n1")], focusFirst: true)

        #expect(nav.escape() == .popFlyoutLevel)
        nav.setFlyoutState(isOpen: true, isPushed: false, rows: [NavigableRow(id: "g1", opensFlyout: true)])

        #expect(nav.escape() == .closeFlyout)
        #expect(nav.escape() == .closePanel)
    }

    @Test func panelShortcutsMatchCommandCommaAndCommandQOnly() {
        #expect(PanelShortcut.allCases.map(\.label) == ["⌘,", "⌘Q"])
        #expect(PanelShortcut(charactersIgnoringModifiers: ",", modifierFlags: .command) == .settings)
        #expect(PanelShortcut(charactersIgnoringModifiers: "q", modifierFlags: [.command, .capsLock]) == .quit)
        #expect(PanelShortcut(charactersIgnoringModifiers: "Q", modifierFlags: .command) == .quit)
        #expect(PanelShortcut(charactersIgnoringModifiers: "q", modifierFlags: []) == nil)
        #expect(PanelShortcut(charactersIgnoringModifiers: "q", modifierFlags: [.command, .shift]) == nil)
        #expect(PanelShortcut(charactersIgnoringModifiers: ",", modifierFlags: .option) == nil)
    }
}
