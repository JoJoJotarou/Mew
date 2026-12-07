import Foundation
import Profiles

/// Keeps the subscriptions under `root`: `subscriptions.json` holds every record in the
/// user's order, `profiles/<id>/subscription.yaml` each subscription's text as downloaded.
/// Every write replaces its file atomically.
public struct ProfileStore: SubscriptionStore {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// An empty list only when the file does not exist yet; any other failure throws.
    public func loadSubscriptions() throws(ProfileStoreError) -> [Subscription] {
        let file = root.appending(path: "subscriptions.json")
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            throw .unreadable(path: file.path, problem: error.localizedDescription)
        }
        do {
            return try JSONDecoder().decode([Subscription].self, from: data)
        } catch {
            throw .corrupt(path: file.path, problem: String(describing: error))
        }
    }

    /// Ids name folders, and the default APFS volume ignores case, so two ids that differ
    /// only in case would share one.
    public func saveSubscriptions(_ subscriptions: [Subscription]) throws(ProfileStoreError) {
        var folders = Set<String>()
        for subscription in subscriptions where !folders.insert(subscription.id.lowercased()).inserted {
            throw .duplicateID(subscription.id)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data: Data
        do {
            data = try encoder.encode(subscriptions)
        } catch {
            throw .unwritable(path: root.path, problem: String(describing: error))
        }
        try write(data, to: root.appending(path: "subscriptions.json"))
    }

    /// The subscription's text exactly as last downloaded.
    public func subscriptionText(id: String) throws(ProfileStoreError) -> Data {
        let file = try textFile(id: id)
        do {
            return try Data(contentsOf: file)
        } catch {
            throw .unreadable(path: file.path, problem: error.localizedDescription)
        }
    }

    /// Removes the subscription's folder under `profiles/<id>`, ignoring a missing folder.
    public func deleteSubscriptionData(id: String) throws(ProfileStoreError) {
        let folder = try profileDirectory(id: id)
        do {
            try FileManager.default.removeItem(at: folder)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            throw .unwritable(path: folder.path, problem: error.localizedDescription)
        }
    }

    func saveSubscriptionText(_ text: Data, id: String) throws(ProfileStoreError) {
        try write(text, to: try textFile(id: id))
    }

    private func profileDirectory(id: String) throws(ProfileStoreError) -> URL {
        guard ProfileComposer.isSafeProfileID(id) else { throw .invalidID(id) }
        return root.appending(path: "profiles/\(id)", directoryHint: .isDirectory)
    }

    private func textFile(id: String) throws(ProfileStoreError) -> URL {
        try profileDirectory(id: id).appending(path: "subscription.yaml")
    }

    private func write(_ data: Data, to file: URL) throws(ProfileStoreError) {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            throw .unwritable(path: file.path, problem: error.localizedDescription)
        }
    }
}
