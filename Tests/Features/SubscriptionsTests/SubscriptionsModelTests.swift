import Foundation
import Platform
import Profiles
import Testing

@testable import SubscriptionsFeature

@MainActor
struct SubscriptionsModelTests {
    private func makeModel(
        subscriptions: [Subscription] = [],
        error: ProfileStoreError? = nil,
        saveError: ProfileStoreError? = nil,
        deleteError: ProfileStoreError? = nil,
        updater: MockSubscriptionUpdater = MockSubscriptionUpdater(),
        preferences: MockPreferencesStore = MockPreferencesStore(),
        onActiveChange: (@MainActor () -> Void)? = nil
    ) -> (
        model: SubscriptionsModel, store: MockSubscriptionStore, updater: MockSubscriptionUpdater,
        preferences: MockPreferencesStore
    ) {
        let store = MockSubscriptionStore(
            subscriptions: subscriptions,
            error: error,
            saveError: saveError,
            deleteError: deleteError
        )
        let model = SubscriptionsModel(
            store: store,
            updater: updater,
            preferences: preferences,
            onActiveSubscriptionDidChange: onActiveChange
        )
        return (model, store, updater, preferences)
    }

    @Test func startsIdleWithoutReading() {
        let (model, _, _, _) = makeModel(error: .corrupt(path: "/x", problem: "bad"))

        #expect(model.state == .idle)
    }

    @Test func loadKeepsTheStoreOrderAndFields() {
        let (model, _, _, _) = makeModel(subscriptions: SubscriptionSamples.all)

        model.load()

        #expect(model.state == .loaded(SubscriptionSamples.all))
        guard case .loaded(let subscriptions) = model.state else {
            Issue.record("Expected loaded state")
            return
        }
        #expect(subscriptions.map(\.id) == ["a", "b", "c", "d", "e"])
        #expect(subscriptions[0].usage?.total == 200_000_000_000)
        #expect(subscriptions[3].lastFailure?.reason == .httpStatus(403))
    }

    @Test func loadKeepsExistingActiveIDAndNormalizesMissingActiveID() {
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "b"])
        let (model, _, _, _) = makeModel(subscriptions: SubscriptionSamples.all, preferences: preferences)

        model.load()
        #expect(model.activeSubscriptionID == "b")

        preferences[.activeSubscriptionID] = "missing"
        model.load()
        #expect(model.activeSubscriptionID == "")
    }

    @Test func loadNotifiesWhenClearingDanglingActiveID() {
        var activeChangeCount = 0
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "b"])
        let (model, _, _, _) = makeModel(subscriptions: SubscriptionSamples.all, preferences: preferences) {
            activeChangeCount += 1
        }

        model.load()
        #expect(model.activeSubscriptionID == "b")
        #expect(activeChangeCount == 0)

        preferences[.activeSubscriptionID] = "missing"
        model.load()
        #expect(model.activeSubscriptionID == "")
        #expect(activeChangeCount == 1)
    }

    @Test func aReadFailureIsAnErrorNotAnEmptyList() {
        let error = ProfileStoreError.corrupt(path: "/data/subscriptions.json", problem: "not JSON")
        let (model, _, _, _) = makeModel(subscriptions: SubscriptionSamples.all, error: error)

        model.load()

        #expect(model.state == .failed(error))
    }

    @Test func reasonPassesThroughUnreachableAndFormatsTooLarge() {
        #expect(
            SubscriptionsText.reason(
                .unreachable(code: -1009, problem: "The Internet connection appears to be offline."))
                == "The Internet connection appears to be offline.")
        #expect(SubscriptionsText.reason(.tooLarge(limit: 20_000_000)).contains("19 MB"))
        #expect(SubscriptionsText.reason(.tooLarge(limit: 20 * 1_024 * 1_024)).contains("20 MB"))
    }

    @Test func validateURLChecksSchemeAndHost() {
        let (model, _, _, _) = makeModel()

        #expect(model.validateURL("   ") == .failure(.empty))
        #expect(model.validateURL("not a url") == .failure(.invalidURL))
        #expect(model.validateURL("https://") == .failure(.invalidURL))
        #expect(model.validateURL("http://example.com/sub") == .failure(.notHTTPS))
        #expect(
            model.validateURL("  https://example.com/sub?token=1 \n")
                == .success(URL(string: "https://example.com/sub?token=1")!)
        )
    }

    @Test func importFromClipboardAcceptsHTTPSAndRejectsOthers() {
        let (model, _, _, _) = makeModel()

        #expect(
            model.importFromClipboard(" https://sub.example.com/clash ")
                == .valid(URL(string: "https://sub.example.com/clash")!))

        guard case .invalid(let emptyMessage) = model.importFromClipboard(nil) else {
            Issue.record("Expected invalid result for nil clipboard")
            return
        }
        #expect(!emptyMessage.isEmpty)

        guard case .invalid(let httpMessage) = model.importFromClipboard("http://sub.example.com/clash") else {
            Issue.record("Expected invalid result for HTTP clipboard")
            return
        }
        #expect(!httpMessage.isEmpty)
    }

    @Test func addDownloadsValidatesAutoActivatesAndDerivesHostFallbackName() async {
        var activeChangeCount = 0
        let (model, store, updater, _) = makeModel {
            activeChangeCount += 1
        }
        model.load()

        let firstError = await model.add(urlString: "https://alpha.example.com/sub", name: "  ")
        #expect(firstError == nil)
        #expect(updater.calls.count == 1)
        #expect(store.subscriptions.count == 1)
        #expect(store.subscriptions[0].name == "alpha.example.com")
        #expect(model.activeSubscriptionID == store.subscriptions[0].id)
        #expect(activeChangeCount == 1)

        let secondError = await model.add(urlString: "https://beta.example.com/sub", name: "  Beta  ")
        #expect(secondError == nil)
        #expect(store.subscriptions.count == 2)
        #expect(store.subscriptions[1].name == "Beta")
        #expect(model.activeSubscriptionID == store.subscriptions[0].id)
        #expect(activeChangeCount == 1)
    }

    @Test func addNamePriorityUserThenServerThenFragmentThenHost() async {
        // 1. User-entered name wins over server Content-Disposition and URL fragment.
        let serverUpdater = MockSubscriptionUpdater { sub in
            var next = sub
            if next.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                next.name = "ServerAirport"
            }
            next.lastUpdated = Date(timeIntervalSince1970: 1_800_000_000)
            return .success(next)
        }
        let (model1, store1, _, _) = makeModel(updater: serverUpdater)
        model1.load()

        #expect(await model1.add(urlString: "https://sub.example.com/sub#FragName", name: "  UserAirport  ") == nil)
        #expect(store1.subscriptions.last?.name == "UserAirport")

        // 2. Server Content-Disposition wins over URL #fragment when user name is blank.
        #expect(await model1.add(urlString: "https://sub.example.com/sub#FragName", name: "  ") == nil)
        #expect(store1.subscriptions.last?.name == "ServerAirport")

        // 3. URL #fragment (decoded & trimmed) wins over URL host when server provides no name.
        let noNameUpdater = MockSubscriptionUpdater()
        let (model2, store2, _, _) = makeModel(updater: noNameUpdater)
        model2.load()

        #expect(await model2.add(urlString: "https://sub.example.com/sub#%E7%9A%AE%E5%8D%A1%E4%B8%98", name: "") == nil)
        #expect(store2.subscriptions.last?.name == "皮卡丘")

        // 4. Blank fragment falls back to URL host.
        #expect(await model2.add(urlString: "https://fallback.example.com/sub#", name: "") == nil)
        #expect(store2.subscriptions.last?.name == "fallback.example.com")
    }

    @Test func updatingExistingSubscriptionsPreservesNamesWhenUpdaterSuppliesOne() async {
        let existingA = Subscription(name: "Custom A", url: URL(string: "https://a.example.com/sub")!)
        let existingB = Subscription(name: "Custom B", url: URL(string: "https://b.example.com/sub")!)
        let renamingUpdater = MockSubscriptionUpdater { sub in
            var next = sub
            next.name = "Upstream Overwrite"
            next.lastUpdated = Date(timeIntervalSince1970: 1_800_000_000)
            return .success(next)
        }
        let (model, store, _, _) = makeModel(
            subscriptions: [existingA, existingB],
            updater: renamingUpdater
        )
        model.load()

        await model.update(id: existingA.id)
        #expect(store.subscriptions.first(where: { $0.id == existingA.id })?.name == "Custom A")

        await model.updateAll()
        #expect(store.subscriptions.first(where: { $0.id == existingA.id })?.name == "Custom A")
        #expect(store.subscriptions.first(where: { $0.id == existingB.id })?.name == "Custom B")
    }

    @Test func addRejectsNonHTTPSAndFetchFailureWithoutSaving() async {
        let updater = MockSubscriptionUpdater { sub in
            var failed = sub
            failed.lastFailure = SubscriptionFailure(
                date: Date(timeIntervalSince1970: 1_800_000_000), reason: .httpStatus(502))
            failed.consecutiveFailures = 1
            return .success(failed)
        }
        let (model, store, _, _) = makeModel(updater: updater)
        model.load()

        let httpError = await model.add(urlString: "http://example.com/sub", name: "Plain")
        #expect(httpError != nil)
        #expect(updater.calls.isEmpty)
        #expect(store.subscriptions.isEmpty)

        let fetchError = await model.add(urlString: "https://example.com/sub", name: "Broken")
        #expect(fetchError?.contains("502") == true)
        #expect(store.subscriptions.isEmpty)
        #expect(store.deletedIDs.count == 1)
        #expect(model.activeSubscriptionID == "")
    }

    @Test func selectActivePersistsAndFiresCallbackOnlyOnChange() {
        var activeChangeCount = 0
        let (model, _, _, preferences) = makeModel(subscriptions: SubscriptionSamples.all) {
            activeChangeCount += 1
        }
        model.load()

        model.selectActive(id: "b")
        #expect(model.activeSubscriptionID == "b")
        #expect(preferences[.activeSubscriptionID] == "b")
        #expect(activeChangeCount == 1)

        model.selectActive(id: "b")
        model.selectActive(id: "nonexistent")
        #expect(activeChangeCount == 1)
    }

    @Test func renameTrimsValidatesAndPersists() {
        let (model, store, _, _) = makeModel(subscriptions: [SubscriptionSamples.full])
        model.load()

        model.rename(id: "a", to: "   ")
        #expect(model.actionError != nil)
        #expect(store.subscriptions[0].name == "Tokyo Fiber")

        model.actionError = nil
        model.rename(id: "a", to: "  Osaka Fiber  ")
        #expect(model.actionError == nil)
        #expect(store.subscriptions[0].name == "Osaka Fiber")
        #expect(model.state == .loaded(store.subscriptions))
    }

    @Test func setUpdateIntervalPersistsChoiceAndAutomatic() {
        let (model, store, _, _) = makeModel(subscriptions: [SubscriptionSamples.full])
        model.load()

        model.setUpdateInterval(id: "a", interval: 6 * 3_600)
        #expect(store.subscriptions[0].updateInterval == TimeInterval(6 * 3_600))

        model.setUpdateInterval(id: "a", interval: nil)
        #expect(store.subscriptions[0].updateInterval == nil)
    }

    @Test func moveReordersAndPersists() {
        let (model, store, _, _) = makeModel(subscriptions: [
            SubscriptionSamples.full, SubscriptionSamples.usedOnly, SubscriptionSamples.bare,
        ])
        model.load()

        model.move(ids: ["a"], toOffset: 3)
        #expect(store.subscriptions.map(\.id) == ["b", "c", "a"])

        model.move(ids: ["a"], toOffset: 1)
        #expect(store.subscriptions.map(\.id) == ["b", "a", "c"])
    }

    @Test func moveHandlesSingleMultiNoOpAndClampedOffsets() {
        let (model, store, _, _) = makeModel(subscriptions: [
            SubscriptionSamples.full, SubscriptionSamples.usedOnly, SubscriptionSamples.bare,
        ])
        model.load()

        // Move down by 1 uses `index + 2` because removal happens before insertion.
        model.move(ids: ["a"], toOffset: 0 + 2)
        #expect(store.subscriptions.map(\.id) == ["b", "a", "c"])

        model.move(ids: ["b"], toOffset: 0 + 2)
        #expect(store.subscriptions.map(\.id) == ["a", "b", "c"])

        // Move up by 1 uses `index - 1`.
        model.move(ids: ["c"], toOffset: 2 - 1)
        #expect(store.subscriptions.map(\.id) == ["a", "c", "b"])

        model.move(ids: ["c"], toOffset: 1 - 1)
        #expect(store.subscriptions.map(\.id) == ["c", "a", "b"])

        // Out-of-range and negative destination clamping.
        model.move(ids: ["b"], toOffset: -10)
        #expect(store.subscriptions.map(\.id) == ["b", "c", "a"])

        model.move(ids: ["b"], toOffset: 99)
        #expect(store.subscriptions.map(\.id) == ["c", "a", "b"])

        // Multi-id move preserves relative list order.
        model.move(ids: ["c", "b"], toOffset: 2)
        #expect(store.subscriptions.map(\.id) == ["a", "c", "b"])

        // No-op move leaves order unchanged and skips persistence.
        store.saveError = .unwritable(path: "/data/subscriptions.json", problem: "read-only")
        model.move(ids: ["a"], toOffset: 0)
        model.move(ids: ["a"], toOffset: 1)
        #expect(model.actionError == nil)
        #expect(store.subscriptions.map(\.id) == ["a", "c", "b"])
    }

    @Test func deleteRemovesDataReassignsActiveAndClearsWhenLast() {
        var activeChangeCount = 0
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "a"])
        let (model, store, _, _) = makeModel(
            subscriptions: [SubscriptionSamples.full, SubscriptionSamples.usedOnly],
            preferences: preferences
        ) {
            activeChangeCount += 1
        }
        model.load()

        // Deleting active selects the first remaining subscription.
        model.delete(id: "a")
        #expect(store.subscriptions.map(\.id) == ["b"])
        #expect(store.deletedIDs == ["a"])
        #expect(model.activeSubscriptionID == "b")
        #expect(activeChangeCount == 1)

        // Deleting the last subscription clears active ID.
        model.delete(id: "b")
        #expect(store.subscriptions.isEmpty)
        #expect(store.deletedIDs == ["a", "b"])
        #expect(model.activeSubscriptionID == "")
        #expect(activeChangeCount == 2)
    }

    @Test func deleteInactiveDoesNotNotifyActiveChange() {
        var activeChangeCount = 0
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "a"])
        let (model, store, _, _) = makeModel(
            subscriptions: [SubscriptionSamples.full, SubscriptionSamples.usedOnly],
            preferences: preferences
        ) {
            activeChangeCount += 1
        }
        model.load()

        model.delete(id: "b")
        #expect(store.subscriptions.map(\.id) == ["a"])
        #expect(model.activeSubscriptionID == "a")
        #expect(activeChangeCount == 0)
    }

    @Test func deleteFailureWhenSaveFailsLeavesListIntactWithoutDeletingData() {
        var activeChangeCount = 0
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "a"])
        let (model, store, _, _) = makeModel(
            subscriptions: [SubscriptionSamples.full, SubscriptionSamples.usedOnly],
            saveError: .unwritable(path: "/data/subscriptions.json", problem: "read-only"),
            preferences: preferences
        ) {
            activeChangeCount += 1
        }
        model.load()

        model.delete(id: "a")

        #expect(model.state == .loaded([SubscriptionSamples.full, SubscriptionSamples.usedOnly]))
        #expect(store.subscriptions.map(\.id) == ["a", "b"])
        #expect(store.deletedIDs.isEmpty)
        #expect(model.actionError != nil)
        #expect(model.activeSubscriptionID == "a")
        #expect(activeChangeCount == 0)
    }

    @Test func deleteDuringUpdateDoesNotResurrectAndCleansUpData() async {
        let gate = UpdateGate()
        let updater = MockSubscriptionUpdater { sub in
            await gate.wait()
            var next = sub
            next.lastUpdated = Date(timeIntervalSince1970: 1_900_000_000)
            return .success(next)
        }
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "a"])
        let (model, store, _, _) = makeModel(
            subscriptions: [SubscriptionSamples.full, SubscriptionSamples.usedOnly],
            updater: updater,
            preferences: preferences
        )
        model.load()

        let task = Task { await model.update(id: "a") }
        await Task.yield()
        #expect(model.updatingIDs == ["a"])

        model.delete(id: "a")
        #expect(store.subscriptions.map(\.id) == ["b"])
        #expect(store.deletedIDs == ["a"])

        gate.release()
        await task.value

        #expect(model.updatingIDs.isEmpty)
        #expect(model.state == .loaded([SubscriptionSamples.usedOnly]))
        #expect(store.subscriptions.map(\.id) == ["b"])
        #expect(store.deletedIDs == ["a", "a"])
    }

    @Test func deleteDuringUpdateAllDoesNotResurrectAndCleansUpData() async {
        let gate = UpdateGate()
        let updatedDate = Date(timeIntervalSince1970: 1_900_000_000)
        let updater = MockSubscriptionUpdater { sub in
            if sub.id == "a" {
                await gate.wait()
            }
            var next = sub
            next.lastUpdated = updatedDate
            return .success(next)
        }
        let (model, store, _, _) = makeModel(
            subscriptions: [SubscriptionSamples.full, SubscriptionSamples.usedOnly],
            updater: updater
        )
        model.load()

        let task = Task { await model.updateAll() }
        await Task.yield()
        #expect(model.isUpdatingAll)

        model.delete(id: "a")
        #expect(store.subscriptions.map(\.id) == ["b"])
        #expect(store.deletedIDs == ["a"])

        gate.release()
        await task.value

        #expect(!model.isUpdatingAll)
        #expect(model.updatingIDs.isEmpty)
        #expect(store.subscriptions.map(\.id) == ["b"])
        #expect(store.subscriptions[0].lastUpdated == updatedDate)
        #expect(store.deletedIDs == ["a", "a"])
    }

    @Test func updatePreservesConcurrentRenameAndTracksUpdatingIDs() async {
        var activeChangeCount = 0
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "a"])
        let updatedDate = Date(timeIntervalSince1970: 1_900_000_000)
        let gate = UpdateGate()
        let updater = MockSubscriptionUpdater { sub in
            await gate.wait()
            var next = sub
            next.lastUpdated = updatedDate
            next.lastFailure = nil
            next.consecutiveFailures = 0
            return .success(next)
        }
        let (model, store, _, _) = makeModel(
            subscriptions: [SubscriptionSamples.failedAfterSuccess, SubscriptionSamples.full],
            updater: updater,
            preferences: preferences
        ) {
            activeChangeCount += 1
        }
        model.load()

        let task = Task { await model.update(id: "a") }
        await Task.yield()
        #expect(model.updatingIDs == ["a"])

        // User renames and changes update interval while download is in flight.
        model.rename(id: "a", to: "Renamed Tokyo")
        model.setUpdateInterval(id: "a", interval: 12 * 3_600)

        gate.release()
        await task.value

        #expect(model.updatingIDs.isEmpty)
        #expect(store.subscriptions[1].name == "Renamed Tokyo")
        #expect(store.subscriptions[1].updateInterval == TimeInterval(12 * 3_600))
        #expect(store.subscriptions[1].lastUpdated == updatedDate)
        #expect(activeChangeCount == 1)
    }

    @Test func updateFailureRetainsPreviousUpdatedDateWithoutNotifyingActiveChange() async {
        var activeChangeCount = 0
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "a"])
        let updater = MockSubscriptionUpdater { sub in
            var failed = sub
            failed.lastFailure = SubscriptionFailure(
                date: Date(timeIntervalSince1970: 1_850_000_000), reason: .timedOut)
            failed.consecutiveFailures += 1
            return .success(failed)
        }
        let (model, store, _, _) = makeModel(
            subscriptions: [SubscriptionSamples.full],
            updater: updater,
            preferences: preferences
        ) {
            activeChangeCount += 1
        }
        model.load()

        await model.update(id: "a")
        #expect(store.subscriptions[0].lastUpdated == SubscriptionSamples.full.lastUpdated)
        #expect(store.subscriptions[0].lastFailure?.reason == .timedOut)
        #expect(activeChangeCount == 0)
    }

    @Test func updateAllUpdatesConcurrentlyInOrderAndNotifiesIfActiveSucceeded() async {
        var activeChangeCount = 0
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "b"])
        let updatedDate = Date(timeIntervalSince1970: 1_900_000_000)
        let updater = MockSubscriptionUpdater { sub in
            var next = sub
            if sub.id == "c" {
                next.lastFailure = SubscriptionFailure(date: updatedDate, reason: .httpStatus(500))
                next.consecutiveFailures += 1
            } else {
                next.lastUpdated = updatedDate
                next.lastFailure = nil
                next.consecutiveFailures = 0
            }
            return .success(next)
        }
        let (model, store, _, _) = makeModel(
            subscriptions: [SubscriptionSamples.full, SubscriptionSamples.usedOnly, SubscriptionSamples.bare],
            updater: updater,
            preferences: preferences
        ) {
            activeChangeCount += 1
        }
        model.load()

        await model.updateAll()

        #expect(!model.isUpdatingAll)
        #expect(model.updatingIDs.isEmpty)
        #expect(updater.calls.count == 3)
        #expect(store.subscriptions.map(\.id) == ["a", "b", "c"])
        #expect(store.subscriptions[0].lastUpdated == updatedDate)
        #expect(store.subscriptions[1].lastUpdated == updatedDate)
        #expect(store.subscriptions[2].lastFailure?.reason == .httpStatus(500))
        #expect(activeChangeCount == 1)
    }
}
