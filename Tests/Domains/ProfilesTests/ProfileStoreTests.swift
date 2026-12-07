import Foundation
import Profiles
import ProfilesLive
import Testing

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

struct ProfileStoreTests {
    let sandbox = Sandbox()

    @Test func keepsTheUsersOrderAndEveryField() throws {
        var failed = Subscription(
            id: "b", name: "失败", url: URL(string: "https://b.example/sub")!, updateInterval: 3_600)
        failed.lastFailure = SubscriptionFailure(
            date: epoch, reason: .invalidProfile(.duplicateKey(path: ["rules"], line: 3)))
        failed.consecutiveFailures = 2
        var updated = Subscription(id: "a", name: "Updated", url: URL(string: "https://a.example/sub")!)
        updated.lastUpdated = epoch
        updated.serverUpdateInterval = 7_200
        updated.usage = SubscriptionUsage(upload: 1, total: 3, expire: epoch)
        let subscriptions = [
            Subscription(id: "c", name: "New", url: URL(string: "https://c.example/sub")!), failed, updated,
        ]

        try sandbox.store.saveSubscriptions(subscriptions)
        #expect(try sandbox.store.loadSubscriptions() == subscriptions)
    }

    /// A reader that opened the old file keeps reading it whole while a save replaces it.
    @Test func replacesTheFileAtomically() throws {
        let store = sandbox.store
        try store.saveSubscriptions([Subscription(id: "old", name: "Old", url: URL(string: "https://o.example")!)])
        let file = sandbox.root.appending(path: "subscriptions.json")
        let old = try Data(contentsOf: file)
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }

        try store.saveSubscriptions([Subscription(id: "new", name: "New", url: URL(string: "https://n.example")!)])
        #expect(try reader.readToEnd() == old)
        #expect(try store.loadSubscriptions().map(\.id) == ["new"])
    }

    /// An id names a folder: it cannot leave `profiles/`, nor share a folder with another id on
    /// a volume that ignores case.
    @Test func refusesIDsThatEscapeOrShareAFolder() throws {
        #expect(throws: ProfileStoreError.invalidID("../x")) { try sandbox.store.subscriptionText(id: "../x") }
        let url = URL(string: "https://a.example/sub")!
        #expect(throws: ProfileStoreError.duplicateID("ABC")) {
            try sandbox.store.saveSubscriptions([
                Subscription(id: "abc", name: "One", url: url), Subscription(id: "ABC", name: "Two", url: url),
            ])
        }
        #expect(try sandbox.store.loadSubscriptions().isEmpty)
    }

    @Test func throwsOnACorruptFileButStartsEmptyWithoutOne() throws {
        #expect(try sandbox.store.loadSubscriptions().isEmpty)
        try FileManager.default.createDirectory(at: sandbox.root, withIntermediateDirectories: true)
        try Data("[{\"id\":".utf8).write(to: sandbox.root.appending(path: "subscriptions.json"))
        #expect {
            try sandbox.store.loadSubscriptions()
        } throws: { error in
            if case .corrupt = error as? ProfileStoreError { true } else { false }
        }
    }

    @Test func deleteSubscriptionDataRemovesFolderIgnoresMissingAndRejectsUnsafeID() async throws {
        let profile = Data("proxies: []\nrules:\n  - MATCH,DIRECT\n".utf8)
        sandbox.server.reply("/sub", .response(status: 200, headers: [:], body: profile))
        let subscription = try await sandbox.updater().update(sandbox.subscription())
        let folder = sandbox.root.appending(path: "profiles/\(subscription.id)")
        #expect(FileManager.default.fileExists(atPath: folder.path))

        try sandbox.store.deleteSubscriptionData(id: subscription.id)
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        // Deleting a missing folder succeeds without error.
        try sandbox.store.deleteSubscriptionData(id: subscription.id)
        try sandbox.store.deleteSubscriptionData(id: "does-not-exist")

        // Unsafe IDs are rejected.
        #expect(throws: ProfileStoreError.invalidID("../escape")) {
            try sandbox.store.deleteSubscriptionData(id: "../escape")
        }
        #expect(throws: ProfileStoreError.invalidID("")) {
            try sandbox.store.deleteSubscriptionData(id: "")
        }
    }
}
