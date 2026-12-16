import CoreFoundation
import DesignSystem
import Foundation
import Profiles
import Runtime
import Testing

@testable import MenuBarFeature

@MainActor
struct SubscriptionMenuBarTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeSubscription(
        id: String,
        name: String,
        upload: Int64? = nil,
        download: Int64? = nil,
        total: Int64? = nil,
        expire: Date? = nil,
        lastUpdated: Date? = nil,
        lastFailure: SubscriptionFailure? = nil
    ) -> Subscription {
        var sub = Subscription(
            id: id,
            name: name,
            url: URL(string: "https://example.com/\(id)")!
        )
        sub.lastUpdated = lastUpdated
        sub.lastFailure = lastFailure
        if upload != nil || download != nil || total != nil || expire != nil {
            sub.usage = SubscriptionUsage(upload: upload, download: download, total: total, expire: expire)
        }
        return sub
    }

    @Test func badgePrecedenceFollowsUpdatingFailedExpiredExpiresSoonLowTraffic() {
        let soonExpire = Self.now.addingTimeInterval(3 * 86_400)
        let expiredDate = Self.now.addingTimeInterval(-60)
        let farExpire = Self.now.addingTimeInterval(30 * 86_400)

        // All conditions present: updating wins first.
        let allConditions = makeSubscription(
            id: "a",
            name: "All",
            upload: 95_000_000_000,
            download: 0,
            total: 100_000_000_000,
            expire: expiredDate,
            lastFailure: SubscriptionFailure(date: Self.now, reason: .timedOut)
        )
        #expect(SubscriptionFormatting.badge(for: allConditions, isUpdating: true, now: Self.now) == .updating)

        // Not updating: failed wins over expired/lowTraffic.
        #expect(SubscriptionFormatting.badge(for: allConditions, isUpdating: false, now: Self.now) == .failed)

        // No failure: expired wins over lowTraffic.
        let expiredAndLow = makeSubscription(
            id: "b",
            name: "Expired",
            upload: 95_000_000_000,
            download: 0,
            total: 100_000_000_000,
            expire: expiredDate
        )
        #expect(SubscriptionFormatting.badge(for: expiredAndLow, isUpdating: false, now: Self.now) == .expired)

        // Expiring within 7 days wins over lowTraffic.
        let soonAndLow = makeSubscription(
            id: "c",
            name: "Soon",
            upload: 90_000_000_000,
            download: 0,
            total: 100_000_000_000,
            expire: soonExpire
        )
        #expect(
            SubscriptionFormatting.badge(for: soonAndLow, isUpdating: false, now: Self.now) == .expiresSoon(days: 3)
        )

        // Remaining traffic <= 15% triggers lowTraffic badge when expiry is far.
        let lowTraffic = makeSubscription(
            id: "d",
            name: "Low",
            upload: 5_000_000_000,
            download: 80_000_000_000,
            total: 100_000_000_000,
            expire: farExpire
        )
        #expect(
            SubscriptionFormatting.badge(for: lowTraffic, isUpdating: false, now: Self.now)
                == .lowTraffic(percentLeft: 15)
        )

        // Normal usage (> 15% remaining and > 7 days expiry) returns nil (shows usage).
        let healthy = makeSubscription(
            id: "e",
            name: "Healthy",
            upload: 10_000_000_000,
            download: 30_000_000_000,
            total: 200_000_000_000,
            expire: farExpire
        )
        #expect(SubscriptionFormatting.badge(for: healthy, isUpdating: false, now: Self.now) == nil)
        #expect(SubscriptionFormatting.quotaText(healthy.usage!) == "37 GB / 186 GB")
    }

    @Test func trafficAndExpiryAlertThresholdsAndFormatting() {
        let normal = SubscriptionUsage(upload: 40_000_000_000, download: 40_000_000_000, total: 100_000_000_000)
        let warning = SubscriptionUsage(upload: 85_000_000_000, download: 0, total: 100_000_000_000)
        let critical = SubscriptionUsage(upload: 95_000_000_000, download: 0, total: 100_000_000_000)
        let exhausted = SubscriptionUsage(upload: 110_000_000_000, download: 0, total: 100_000_000_000)

        #expect(SubscriptionFormatting.trafficAlert(normal) == nil)
        #expect(SubscriptionFormatting.trafficAlert(warning) == .warning)
        #expect(SubscriptionFormatting.trafficAlert(critical) == .critical)
        #expect(SubscriptionFormatting.trafficAlert(exhausted) == .critical)
        #expect(SubscriptionFormatting.fractionUsed(exhausted) == 1.0)

        #expect(SubscriptionFormatting.expiryAlert(Self.now.addingTimeInterval(8 * 86_400), now: Self.now) == nil)
        #expect(SubscriptionFormatting.expiryAlert(Self.now.addingTimeInterval(7 * 86_400), now: Self.now) == .warning)
        #expect(SubscriptionFormatting.expiryAlert(Self.now, now: Self.now) == .critical)
        #expect(SubscriptionFormatting.expiryAlert(Self.now.addingTimeInterval(-1), now: Self.now) == .critical)

        #expect(
            SubscriptionFormatting.relativeTimeString(since: Self.now.addingTimeInterval(-30), now: Self.now)
                == String(localized: "Just now", bundle: .module)
        )
        #expect(
            SubscriptionFormatting.relativeTimeString(since: Self.now.addingTimeInterval(-5 * 60), now: Self.now)
                == String(localized: "5 min ago", bundle: .module)
        )
        #expect(
            SubscriptionFormatting.relativeTimeString(since: Self.now.addingTimeInterval(-3 * 3_600), now: Self.now)
                == String(localized: "3 hr ago", bundle: .module)
        )
        #expect(
            SubscriptionFormatting.relativeTimeString(since: Self.now.addingTimeInterval(-2 * 86_400), now: Self.now)
                == String(localized: "\(2) days ago", bundle: .module)
        )

        // Subscription with quota and no expiry date reports "No expiry".
        let perpetual = makeSubscription(
            id: "perpetual",
            name: "Perpetual Plan",
            upload: 5_000_000_000,
            download: 20_000_000_000,
            total: 100_000_000_000,
            expire: nil,
            lastUpdated: Self.now.addingTimeInterval(-30)
        )
        let perpetualValue = SubscriptionFormatting.accessibilityValue(
            for: perpetual,
            isUpdating: false,
            now: Self.now
        )
        #expect(perpetualValue.contains("23 GB / 93 GB"))
        #expect(perpetualValue.contains(String(localized: "No expiry", bundle: .module)))
    }

    @Test func emptyStateWithoutClipboardURLOpensMainWindowAndRejectsNonHTTPSClipboard() {
        final class Box {
            var openedMain = 0
            var clipboard: String? = "http://insecure.example.com/sub"
        }
        let box = Box()
        let model = MenuBarModel(
            subscriptions: { [] },
            clipboardText: { box.clipboard },
            onOpenMainWindow: { box.openedMain += 1 }
        )

        #expect(model.clipboardSubscriptionURL == nil)
        model.panelDidOpen()
        #expect(
            model.mainPanelRows.map(\.id) == [
                PanelRowID.outboundMode,
                PanelRowID.subscriptions,
                PanelRowID.groups,
                PanelRowID.copyProxyCommand,
                PanelRowID.core,
                PanelRowID.checkForUpdates,
                PanelRowID.settings,
                PanelRowID.quit,
            ])
        #expect(model.mainPanelRows.first(where: { $0.id == PanelRowID.subscriptions })?.opensFlyout == false)

        // Activating "No Subscriptions / Add Subscription…" opens Main Window and closes panel.
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptions)
        #expect(!model.openFocusedSubmenu())  // No flyout when empty.
        #expect(model.activateFocusedRow())
        #expect(box.openedMain == 1)
        #expect(!model.isPanelOpen)

        // Valid HTTPS clipboard URL surfaces the direct empty-state import row on panel open.
        box.clipboard = "  https://sub.example.com/profile?token=1 \n"
        model.panelDidOpen()
        #expect(model.clipboardSubscriptionURL == URL(string: "https://sub.example.com/profile?token=1"))
        #expect(
            model.mainPanelRows.map(\.id) == [
                PanelRowID.outboundMode,
                PanelRowID.subscriptions,
                PanelRowID.subscriptionEmptyImport,
                PanelRowID.groups,
                PanelRowID.copyProxyCommand,
                PanelRowID.core,
                PanelRowID.checkForUpdates,
                PanelRowID.settings,
                PanelRowID.quit,
            ])
    }

    @Test func storeLoadErrorDoesNotCollapseToEmptyStateOrClipboardImport() {
        var openedMain = 0
        var clipboardReads = 0
        let model = MenuBarModel(
            subscriptions: { [] },
            subscriptionsLoadError: { "Could not read subscriptions.json" },
            clipboardText: {
                clipboardReads += 1
                return "https://sub.example.com/profile"
            },
            onOpenMainWindow: { openedMain += 1 }
        )

        let readsAfterInit = clipboardReads
        model.panelDidOpen()
        #expect(clipboardReads == readsAfterInit + 1)
        #expect(model.subscriptionsLoadError == "Could not read subscriptions.json")
        #expect(!model.mainPanelRows.contains { $0.id == PanelRowID.subscriptionEmptyImport })

        // Arrow navigation uses the cached clipboard URL instead of polling pasteboard per keystroke.
        #expect(model.moveFocusDown())  // Hero issues row (blocking store load error)
        #expect(model.keyboard.focusedRowID == PanelRowID.issues)
        #expect(model.moveFocusDown())  // Subscription row
        #expect(clipboardReads == readsAfterInit + 1)

        // Activating the failed Subscription row opens the Main Window instead of a flyout.
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptions)
        #expect(!model.openFocusedSubmenu())
        #expect(model.activateFocusedRow())
        #expect(openedMain == 1)
    }

    @Test func emptyStateClipboardImportRunsImmediatelyAndRecordsFailureInline() async {
        final class Box {
            var subs: [Subscription] = []
            var clipboard: String? = "https://sub.example.com/sub"
            var importedRaw: [String?] = []
            var nextError: String? = "HTTP 502"
        }
        let box = Box()
        let model = MenuBarModel(
            subscriptions: { box.subs },
            clipboardText: { box.clipboard },
            onImportSubscriptionFromClipboard: { raw in
                box.importedRaw.append(raw)
                if let err = box.nextError {
                    return err
                }
                box.subs = [
                    Subscription(id: "new", name: "sub.example.com", url: URL(string: "https://sub.example.com/sub")!)
                ]
                return nil
            }
        )

        model.panelDidOpen()
        _ = model.moveFocusDown()  // main.subscriptions
        _ = model.moveFocusDown()  // main.subscriptions.importClipboard
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptionEmptyImport)
        #expect(model.activateFocusedRow())
        while model.isImportingFromClipboard {
            await Task.yield()
        }
        #expect(box.importedRaw == ["https://sub.example.com/sub"])
        #expect(model.clipboardImportError == "HTTP 502")
        #expect(model.isPanelOpen)

        // Succeeding clears error and refreshes keyboard rows.
        box.nextError = nil
        #expect(model.activateFocusedRow())
        while model.isImportingFromClipboard {
            await Task.yield()
        }
        #expect(model.clipboardImportError == nil)
        #expect(model.subscriptions.count == 1)
        #expect(model.mainPanelRows.contains { $0.id == PanelRowID.subscriptionEmptyImport } == false)
    }

    @Test func flyoutHeightAccountsForTwoLineRowsHairlineAndActionsAndCapsCleanly() {
        let modelEmpty = MenuBarModel(subscriptions: { [] })
        let tailHeight = SubscriptionsFlyoutLayout.tailHeight  // 4 + 1 + 3*28 + 8 = 97
        #expect(modelEmpty.flyoutContentHeight(for: .subscriptions, cappedAt: 600) == 8 + 44 + 4 + tailHeight)

        let threeSubs = (1...3).map { makeSubscription(id: "\($0)", name: "Sub \($0)") }
        let modelThree = MenuBarModel(subscriptions: { threeSubs })
        #expect(modelThree.flyoutContentHeight(for: .subscriptions, cappedAt: 600) == 8 + 3 * 44 + 4 + tailHeight)

        // Capping at 220 pt fits 2 whole 44 pt rows + 8 top + 97 tail = 193 pt (no sliced row).
        let capped = modelThree.flyoutContentHeight(for: .subscriptions, cappedAt: 220)
        #expect(capped == 8 + 2 * 44 + tailHeight)
        #expect(capped <= 220)

        // Very tight maxHeight still keeps at least 1 row.
        let minimum = modelThree.flyoutContentHeight(for: .subscriptions, cappedAt: 120)
        #expect(minimum == 8 + 44 + tailHeight)
    }

    @Test func keyboardNavigationThroughSubscriptionFlyoutAndActions() async {
        final class Box {
            var subs: [Subscription] = []
            var activeID: String = "a"
            var updateAllCount = 0
            var importCount = 0
            var openedMain = 0
        }
        let box = Box()
        let subA = makeSubscription(id: "a", name: "Tokyo")
        let subB = makeSubscription(id: "b", name: "Osaka")
        box.subs = [subA, subB]

        let model = MenuBarModel(
            subscriptions: { box.subs },
            activeSubscriptionID: { box.activeID },
            clipboardText: { "https://new.example.com/sub" },
            onSelectSubscription: { box.activeID = $0 },
            onUpdateAllSubscriptions: { box.updateAllCount += 1 },
            onImportSubscriptionFromClipboard: { _ in
                box.importCount += 1
                return nil
            },
            onOpenMainWindow: { box.openedMain += 1 }
        )

        model.panelDidOpen()
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptions)
        #expect(model.openFocusedSubmenu())
        #expect(model.activeFlyout == .subscriptions)
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptionItem("a"))

        // Move down to Osaka and activate with Return -> switches active while keeping flyout open.
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptionItem("b"))
        #expect(model.activateFocusedRow())
        #expect(box.activeID == "b")
        #expect(model.activeFlyout == .subscriptions)

        // Move down to Update All and activate -> runs updateAll while keeping flyout open.
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptionUpdateAll)
        #expect(model.activateFocusedRow())
        while model.isUpdatingAllSubscriptions {
            await Task.yield()
        }
        #expect(box.updateAllCount == 1)
        #expect(model.activeFlyout == .subscriptions)

        // Move down to Import from Clipboard and activate -> runs import while keeping flyout open.
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptionImportClipboard)
        #expect(model.activateFocusedRow())
        while model.isImportingFromClipboard {
            await Task.yield()
        }
        #expect(box.importCount == 1)
        #expect(model.activeFlyout == .subscriptions)

        // Move down to Manage Subscriptions… and activate -> closes panel and opens Main Window.
        #expect(model.moveFocusDown())
        #expect(model.keyboard.focusedRowID == PanelRowID.subscriptionManage)
        #expect(model.activateFocusedRow())
        #expect(box.openedMain == 1)
        #expect(!model.isPanelOpen)
        #expect(model.activeFlyout == nil)

        // Reopen flyout and verify ← closes flyout back to main panel.
        model.panelDidOpen()
        model.openFlyout(.subscriptions, anchorOffset: 80, focusFirst: true)
        #expect(model.goBackFromKeyboard())
        #expect(model.activeFlyout == nil)
        #expect(model.isPanelOpen)
    }

    @Test func clipboardImportInOpenFlyoutNotifiesLayoutChangeOnSuccessOnly() async {
        final class Box {
            var subs: [Subscription] = []
            var nextError: String? = "HTTP 502"
            var layoutNotifications = 0
        }
        let box = Box()
        let first = makeSubscription(id: "a", name: "Tokyo")
        let second = makeSubscription(id: "b", name: "Osaka")
        box.subs = [first]

        let model = MenuBarModel(
            subscriptions: { box.subs },
            activeSubscriptionID: { first.id },
            clipboardText: { "https://osaka.example.com/sub" },
            onImportSubscriptionFromClipboard: { _ in
                if let error = box.nextError {
                    return error
                }
                box.subs.append(second)
                return nil
            }
        )
        model.onFlyoutLayoutChange = {
            box.layoutNotifications += 1
        }

        model.panelDidOpen()
        model.openFlyout(.subscriptions, anchorOffset: 80, focusFirst: true)

        // Failed import does not trigger flyout layout resize.
        model.importSubscriptionFromClipboard()
        while model.isImportingFromClipboard {
            await Task.yield()
        }
        #expect(model.clipboardImportError == "HTTP 502")
        #expect(box.layoutNotifications == 0)

        // Successful import notifies flyout layout change and updates keyboard rows.
        box.nextError = nil
        model.importSubscriptionFromClipboard()
        while model.isImportingFromClipboard {
            await Task.yield()
        }
        #expect(model.clipboardImportError == nil)
        #expect(box.layoutNotifications == 1)
        #expect(model.flyoutRows(for: .subscriptions).map(\.id).contains(PanelRowID.subscriptionItem("b")))
    }

    @Test func entryTrailingSlotShowsSpinnerCheckHeldCheckOrUpdateButton() {
        // Spinner wins above everything.
        #expect(
            SubscriptionEntry.trailing(
                isCurrent: true, isHovered: true, isKeyboardFocused: true, isUpdating: true, heldSinceSelect: true)
                == .spinner
        )
        // Current row at rest shows check.
        #expect(
            SubscriptionEntry.trailing(
                isCurrent: true, isHovered: false, isKeyboardFocused: false, isUpdating: false, heldSinceSelect: false)
                == .check
        )
        // Current row keeps check right after pointer click until pointer leaves.
        #expect(
            SubscriptionEntry.trailing(
                isCurrent: true, isHovered: true, isKeyboardFocused: false, isUpdating: false, heldSinceSelect: true)
                == .check
        )
        // Hovered row (not just clicked) shows update button.
        #expect(
            SubscriptionEntry.trailing(
                isCurrent: true, isHovered: true, isKeyboardFocused: false, isUpdating: false, heldSinceSelect: false)
                == .update
        )
        // Keyboard-focused row shows update button.
        #expect(
            SubscriptionEntry.trailing(
                isCurrent: true, isHovered: false, isKeyboardFocused: true, isUpdating: false, heldSinceSelect: false)
                == .update
        )
        #expect(
            SubscriptionEntry.trailing(
                isCurrent: false, isHovered: false, isKeyboardFocused: true, isUpdating: false, heldSinceSelect: false)
                == .update
        )
        // Non-current idle row shows nothing.
        #expect(
            SubscriptionEntry.trailing(
                isCurrent: false, isHovered: false, isKeyboardFocused: false, isUpdating: false, heldSinceSelect: false)
                == .none
        )
    }
}
