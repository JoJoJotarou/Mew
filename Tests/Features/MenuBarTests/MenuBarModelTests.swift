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

    @Test func outboundModeTracksCoreStateAndFallsBackWhenStopped() {
        final class Box {
            var state: CoreState = .stopped
            var preferredMode: ProxyMode = .global
        }
        let box = Box()
        let model = MenuBarModel(
            coreState: { box.state },
            outboundMode: { box.preferredMode }
        )

        #expect(!model.isCoreRunning)
        #expect(model.outboundMode == .global)

        box.state = .running(
            CoreRunningInfo(
                profile: .standby,
                ports: CorePorts(mixed: 7890, controller: 9090),
                mode: .direct,
                overrides: []
            )
        )
        #expect(model.outboundMode == .direct)
    }

    @Test func selectModeRequiresRunningCoreAndDistinctMode() async {
        final class Box {
            var state: CoreState = .stopped
            var selected: [ProxyMode] = []
        }
        let box = Box()
        let model = MenuBarModel(
            coreState: { box.state },
            onSelectMode: { box.selected.append($0) }
        )

        model.selectMode(.global)
        await Task.yield()
        #expect(box.selected.isEmpty)

        box.state = .running(
            CoreRunningInfo(
                profile: .standby,
                ports: CorePorts(mixed: 7890, controller: 9090),
                mode: .rule,
                overrides: []
            )
        )
        model.selectMode(.rule)
        await Task.yield()
        #expect(box.selected.isEmpty)

        model.selectMode(.global)
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(box.selected == [.global])
    }

    @Test func selectModeShowsOptimisticSelectionAndSnapsBackOnFailure() async {
        final class Box {
            var state = CoreState.running(
                CoreRunningInfo(
                    profile: .standby,
                    ports: CorePorts(mixed: 7890, controller: 9090),
                    mode: .rule,
                    overrides: []
                )
            )
            var continuations: [CheckedContinuation<Void, Never>] = []
            var entered: CheckedContinuation<Void, Never>?
            var shouldCommit = false
        }
        let box = Box()
        let model = MenuBarModel(
            coreState: { box.state },
            onSelectMode: { mode in
                await withCheckedContinuation { continuation in
                    box.continuations.append(continuation)
                    box.entered?.resume()
                    box.entered = nil
                }
                if box.shouldCommit {
                    box.state = .running(
                        CoreRunningInfo(
                            profile: .standby,
                            ports: CorePorts(mixed: 7890, controller: 9090),
                            mode: mode,
                            overrides: []
                        )
                    )
                }
            }
        )

        // 1. Failure leaves core state on .rule and snaps outboundMode back after settling.
        model.selectMode(.global)
        #expect(model.pendingOutboundMode == .global)
        #expect(model.outboundMode == .global)
        if box.continuations.isEmpty {
            await withCheckedContinuation { box.entered = $0 }
        }
        box.continuations.removeFirst().resume()
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(model.outboundMode == .rule)

        // 2. Success keeps outboundMode on .direct once core state updates.
        box.shouldCommit = true
        model.selectMode(.direct)
        #expect(model.pendingOutboundMode == .direct)
        #expect(model.outboundMode == .direct)
        if box.continuations.isEmpty {
            await withCheckedContinuation { box.entered = $0 }
        }
        box.continuations.removeFirst().resume()
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(model.outboundMode == .direct)

        // 3. Rapid superseding click back to live mode stays on the newer selection until latest settles.
        box.shouldCommit = false
        model.selectMode(.global)
        #expect(model.pendingOutboundMode == .global)
        if box.continuations.isEmpty {
            await withCheckedContinuation { box.entered = $0 }
        }
        model.selectMode(.direct)
        #expect(model.pendingOutboundMode == .direct)
        #expect(model.outboundMode == .direct)
        if box.continuations.count < 2 {
            await withCheckedContinuation { box.entered = $0 }
        }

        // Resuming the older .global request must not clear the newer .direct pending mode.
        box.continuations.removeFirst().resume()
        await Task.yield()
        #expect(model.pendingOutboundMode == .direct)

        box.continuations.removeFirst().resume()
        while model.pendingOutboundMode != nil {
            await Task.yield()
        }
        #expect(model.outboundMode == .direct)
    }

    @Test func systemProxyAndTunExposeExplicitUnavailableReasonsBeforeM3() {
        let runningInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        let model = MenuBarModel(coreState: { .running(runningInfo) })

        #expect(!model.systemProxyUnavailableReason.isEmpty)
        #expect(!model.tunUnavailableReason.isEmpty)
    }
}
