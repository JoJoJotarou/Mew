import Foundation
import OSLog
import Observation
import Platform
import Profiles

extension PreferenceKey where Value == String {
    public static var activeSubscriptionID: Self { Self("activeSubscriptionID", default: "") }
}

public enum SubscriptionInputError: Error, Equatable, Sendable {
    case empty
    case invalidURL
    case notHTTPS
}

public enum ClipboardImportResult: Equatable, Sendable {
    case valid(URL)
    case invalid(String)
}

/// The Subscriptions page's list and management actions, backed by the store and preferences.
@Observable
public final class SubscriptionsModel {
    public enum State: Equatable {
        /// Before the first read.
        case idle
        case loaded([Subscription])
        /// The list could not be read; never shown as an empty list.
        case failed(ProfileStoreError)
    }

    public private(set) var state: State = .idle
    public private(set) var updatingIDs: Set<String> = []
    public private(set) var isUpdatingAll = false
    public var actionError: String?

    public var activeSubscriptionID: String {
        preferences[.activeSubscriptionID]
    }

    /// Localized store load error when `state` is `.failed`, or `nil` otherwise.
    public var loadErrorMessage: String? {
        guard case .failed(let error) = state else { return nil }
        return SubscriptionsText.problemString(error)
    }

    @ObservationIgnored private let store: any SubscriptionStore
    @ObservationIgnored private let updater: any SubscriptionUpdating
    @ObservationIgnored private let preferences: any PreferencesStore
    @ObservationIgnored private let onActiveSubscriptionDidChange: (@MainActor () -> Void)?

    public init(
        store: any SubscriptionStore,
        updater: any SubscriptionUpdating,
        preferences: any PreferencesStore,
        onActiveSubscriptionDidChange: (@MainActor () -> Void)? = nil
    ) {
        self.store = store
        self.updater = updater
        self.preferences = preferences
        self.onActiveSubscriptionDidChange = onActiveSubscriptionDidChange
    }

    /// Reads the list again; the page calls it each time it appears.
    public func load() {
        do {
            let subscriptions = try store.loadSubscriptions()
            state = .loaded(subscriptions)
            let activeID = preferences[.activeSubscriptionID]
            if !activeID.isEmpty, !subscriptions.contains(where: { $0.id == activeID }) {
                preferences[.activeSubscriptionID] = ""
                onActiveSubscriptionDidChange?()
            }
        } catch {
            Log.subscriptions.error("reading subscriptions failed: \(String(describing: error), privacy: .private)")
            state = .failed(error)
        }
    }

    public func validateURL(_ raw: String) -> Result<URL, SubscriptionInputError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard let url = URL(string: trimmed) else { return .failure(.invalidURL) }
        guard let scheme = url.scheme else { return .failure(.invalidURL) }
        guard scheme.lowercased() == "https" else { return .failure(.notHTTPS) }
        guard let host = url.host(), !host.isEmpty else { return .failure(.invalidURL) }
        return .success(url)
    }

    public func importFromClipboard(_ clipboardText: String?) -> ClipboardImportResult {
        guard let clipboardText else {
            return .invalid(SubscriptionsText.clipboardError(.empty))
        }
        switch validateURL(clipboardText) {
        case .success(let url):
            return .valid(url)
        case .failure(let error):
            return .invalid(SubscriptionsText.clipboardError(error))
        }
    }

    /// Downloads and validates a new subscription before adding it to the list.
    /// Returns nil on success, or a localized error message so the sheet can keep displaying it.
    public func add(urlString: String, name: String) async -> String? {
        let url: URL
        switch validateURL(urlString) {
        case .success(let validURL):
            url = validURL
        case .failure(let error):
            return SubscriptionsText.inputError(error)
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = Subscription(name: trimmedName, url: url)

        var updated: Subscription
        do {
            updated = try await updater.update(candidate)
        } catch {
            Log.subscriptions.error("adding subscription failed: \(String(describing: error), privacy: .private)")
            cleanupSubscriptionData(id: candidate.id)
            return SubscriptionsText.problemString(error)
        }

        if Task.isCancelled {
            cleanupSubscriptionData(id: candidate.id)
            return nil
        }

        if let failure = updated.lastFailure {
            cleanupSubscriptionData(id: updated.id)
            return SubscriptionsText.reason(failure.reason)
        }

        if updated.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let fragmentName = url.fragment(percentEncoded: false)
                .map { raw in
                    let cleaned = String(
                        raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                    return cleaned.count > 128
                        ? String(cleaned.prefix(128)).trimmingCharacters(in: .whitespacesAndNewlines)
                        : cleaned
                }
            if let fragmentName, !fragmentName.isEmpty {
                updated.name = fragmentName
            } else {
                updated.name = url.host() ?? url.absoluteString
            }
        }

        if case .idle = state {
            load()
        }
        guard case .loaded(var list) = state else {
            cleanupSubscriptionData(id: updated.id)
            if case .failed(let storeError) = state {
                return SubscriptionsText.problemString(storeError)
            }
            return nil
        }

        list.append(updated)
        do {
            try store.saveSubscriptions(list)
        } catch {
            Log.subscriptions.error("saving added subscription failed: \(String(describing: error), privacy: .private)")
            cleanupSubscriptionData(id: updated.id)
            return SubscriptionsText.problemString(error)
        }

        state = .loaded(list)
        if activeSubscriptionID.isEmpty {
            preferences[.activeSubscriptionID] = updated.id
            onActiveSubscriptionDidChange?()
        }
        return nil
    }

    public func selectActive(id: String) {
        guard case .loaded(let list) = state,
            list.contains(where: { $0.id == id }),
            preferences[.activeSubscriptionID] != id
        else { return }
        preferences[.activeSubscriptionID] = id
        onActiveSubscriptionDidChange?()
    }

    public func rename(id: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            actionError = SubscriptionsText.emptyNameError
            return
        }
        guard case .loaded(var list) = state,
            let index = list.firstIndex(where: { $0.id == id }),
            list[index].name != trimmed
        else { return }
        list[index].name = trimmed
        _ = persist(list)
    }

    public func setUpdateInterval(id: String, interval: TimeInterval?) {
        guard case .loaded(var list) = state,
            let index = list.firstIndex(where: { $0.id == id }),
            list[index].updateInterval != interval
        else { return }
        list[index].updateInterval = interval
        _ = persist(list)
    }

    public func move(ids: [String], toOffset destination: Int) {
        guard case .loaded(var list) = state else { return }
        let idSet = Set(ids)
        let moving = list.filter { idSet.contains($0.id) }
        guard !moving.isEmpty else { return }
        let previousOrder = list.map(\.id)
        let clampedDestination = min(max(destination, 0), list.count)
        let removedBefore = list[..<clampedDestination].count(where: { idSet.contains($0.id) })
        list.removeAll { idSet.contains($0.id) }
        let targetIndex = min(clampedDestination - removedBefore, list.count)
        list.insert(contentsOf: moving, at: targetIndex)
        guard list.map(\.id) != previousOrder else { return }
        _ = persist(list)
    }

    public func delete(id: String) {
        guard case .loaded(var list) = state,
            let index = list.firstIndex(where: { $0.id == id })
        else { return }
        list.remove(at: index)
        guard persist(list) else { return }

        do {
            try store.deleteSubscriptionData(id: id)
        } catch {
            Log.subscriptions.error(
                "deleting subscription data failed: \(String(describing: error), privacy: .private)")
            actionError = SubscriptionsText.problemString(error)
        }

        if activeSubscriptionID == id {
            preferences[.activeSubscriptionID] = list.first?.id ?? ""
            onActiveSubscriptionDidChange?()
        }
    }

    public func update(id: String) async {
        guard case .loaded(let list) = state,
            let subscription = list.first(where: { $0.id == id }),
            !updatingIDs.contains(id)
        else { return }

        updatingIDs.insert(id)
        defer { updatingIDs.remove(id) }

        let updated: Subscription
        do {
            updated = try await updater.update(subscription)
        } catch {
            Log.subscriptions.error("updating subscription failed: \(String(describing: error), privacy: .private)")
            actionError = SubscriptionsText.problemString(error)
            return
        }

        guard !Task.isCancelled else { return }
        guard case .loaded(var currentList) = state else { return }
        guard let index = currentList.firstIndex(where: { $0.id == id }) else {
            cleanupSubscriptionData(id: id)
            return
        }

        var merged = updated
        merged.name = currentList[index].name
        merged.updateInterval = currentList[index].updateInterval
        currentList[index] = merged
        guard persist(currentList) else { return }

        if id == activeSubscriptionID, merged.lastFailure == nil {
            onActiveSubscriptionDidChange?()
        }
    }

    public func updateAll() async {
        guard case .loaded(let list) = state, !list.isEmpty, !isUpdatingAll else { return }
        let targets = list.filter { !updatingIDs.contains($0.id) }
        guard !targets.isEmpty else { return }

        isUpdatingAll = true
        let targetIDs = Set(targets.map(\.id))
        updatingIDs.formUnion(targetIDs)
        defer {
            isUpdatingAll = false
            updatingIDs.subtract(targetIDs)
        }

        let updater = self.updater
        let (resultsByID, firstError) = await withTaskGroup(
            of: (String, Result<Subscription, ProfileStoreError>).self
        ) { group in
            for subscription in targets {
                group.addTask {
                    do throws(ProfileStoreError) {
                        return (subscription.id, .success(try await updater.update(subscription)))
                    } catch {
                        return (subscription.id, .failure(error))
                    }
                }
            }
            var collected: [String: Subscription] = [:]
            var firstStoreError: ProfileStoreError?
            for await (id, result) in group {
                switch result {
                case .success(let updated):
                    collected[id] = updated
                case .failure(let error):
                    if firstStoreError == nil {
                        firstStoreError = error
                    }
                }
            }
            return (collected, firstStoreError)
        }

        if let firstError {
            Log.subscriptions.error(
                "updating subscriptions failed: \(String(describing: firstError), privacy: .private)")
        }

        guard !Task.isCancelled else { return }
        guard case .loaded(var currentList) = state else { return }

        let currentIDs = Set(currentList.map(\.id))
        for id in resultsByID.keys.sorted() where !currentIDs.contains(id) {
            cleanupSubscriptionData(id: id)
        }

        let activeID = activeSubscriptionID
        var activeSucceeded = false
        for index in currentList.indices {
            let id = currentList[index].id
            guard var updated = resultsByID[id] else { continue }
            updated.name = currentList[index].name
            updated.updateInterval = currentList[index].updateInterval
            currentList[index] = updated
            if id == activeID, updated.lastFailure == nil {
                activeSucceeded = true
            }
        }

        let saved = persist(currentList)
        if let firstError, actionError == nil {
            actionError = SubscriptionsText.problemString(firstError)
        }
        if saved, activeSucceeded {
            onActiveSubscriptionDidChange?()
        }
    }

    @discardableResult
    private func persist(_ subscriptions: [Subscription]) -> Bool {
        do {
            try store.saveSubscriptions(subscriptions)
            state = .loaded(subscriptions)
            return true
        } catch {
            Log.subscriptions.error("saving subscriptions failed: \(String(describing: error), privacy: .private)")
            actionError = SubscriptionsText.problemString(error)
            return false
        }
    }

    private func cleanupSubscriptionData(id: String) {
        do {
            try store.deleteSubscriptionData(id: id)
        } catch {
            Log.subscriptions.error(
                "cleaning up subscription data failed: \(String(describing: error), privacy: .private)")
        }
    }
}
