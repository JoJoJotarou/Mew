import Foundation
import Profiles
import ProfilesLive
import Testing

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
private let limit = SubscriptionUpdater.sizeLimit
/// Comments and odd spacing, which a rewrite would lose.
private let profile = Data("# from the server\nproxies: []\nrules:\n  -   MATCH,DIRECT   # last\n".utf8)

/// A download that must fail: where it starts, what the stub answers, and the reason recorded.
struct FailureCase: CustomTestStringConvertible, Sendable {
    let testDescription: String
    let scheme: String
    let replies: [String: StubReply]
    let reason: SubscriptionError

    init(_ name: String, scheme: String = "https", _ replies: [String: StubReply], _ reason: SubscriptionError) {
        testDescription = name
        self.scheme = scheme
        self.replies = replies
        self.reason = reason
    }
}

private let failureCases: [FailureCase] = [
    FailureCase(
        "an http URL", scheme: "http", ["/sub": .response(status: 200, headers: [:], body: profile)], .notHTTPS),
    FailureCase(
        "a redirect to http",
        [
            "/sub": .redirect(scheme: "http", path: "/plain"),
            "/plain": .response(status: 200, headers: [:], body: profile),
        ],
        .redirectedToNonHTTPS),
    FailureCase(
        "Content-Length over the limit",
        ["/sub": .response(status: 200, headers: ["Content-Length": "\(limit + 1)"], body: profile)],
        .tooLarge(limit: limit)),
    FailureCase(
        "a body over the limit without Content-Length",
        ["/sub": .response(status: 200, headers: [:], body: Data(count: limit + 1))],
        .tooLarge(limit: limit)),
    FailureCase("a 404", ["/sub": .response(status: 404, headers: [:], body: Data())], .httpStatus(404)),
    FailureCase("a timeout", ["/sub": .failure(.timedOut)], .timedOut),
]

/// A temporary store and a stub server, removed with the test.
final class Sandbox {
    let root = FileManager.default.temporaryDirectory.appending(path: "mew-profiles-\(UUID().uuidString)")
    let server = StubServer()
    var store: ProfileStore { ProfileStore(root: root) }

    func updater(at date: Date = epoch) -> SubscriptionUpdater {
        SubscriptionUpdater(
            store: store, userAgent: "clash.meta/test", now: { date }, configuration: server.configuration)
    }

    func subscription(_ path: String = "/sub", scheme: String = "https") -> Subscription {
        Subscription(name: "Sub", url: server.url(path, scheme: scheme))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }
}

struct SubscriptionUpdaterTests {
    let sandbox = Sandbox()

    @Test func storesTheTextAsSentWithTheServersHeaders() async throws {
        sandbox.server.reply(
            "/sub",
            .response(
                status: 200,
                headers: [
                    "subscription-userinfo": "upload=1; download=2; total=3; expire=1900000000",
                    "profile-update-interval": "12",
                ],
                body: profile))
        let updated = try await sandbox.updater().update(sandbox.subscription())

        #expect(try sandbox.store.subscriptionText(id: updated.id) == profile)
        #expect(updated.lastUpdated == epoch)
        #expect(
            updated.usage
                == SubscriptionUsage(
                    upload: 1, download: 2, total: 3, expire: Date(timeIntervalSince1970: 1_900_000_000)))
        #expect(updated.serverUpdateInterval == TimeInterval(12 * 3_600))
        #expect(updated.lastFailure == nil)
        #expect(sandbox.server.lastRequest("/sub")?.value(forHTTPHeaderField: "User-Agent") == "clash.meta/test")
        #expect(sandbox.server.timeouts == [[20, 60]])
    }

    @Test func followsARedirectToHTTPS() async throws {
        sandbox.server.reply("/sub", .redirect(scheme: "https", path: "/moved"))
        sandbox.server.reply("/moved", .response(status: 200, headers: [:], body: profile))
        let updated = try await sandbox.updater().update(sandbox.subscription())

        #expect(updated.lastFailure == nil)
        #expect(try sandbox.store.subscriptionText(id: updated.id) == profile)
    }

    @Test(arguments: failureCases)
    func recordsAFailedDownload(_ example: FailureCase) async throws {
        for (path, reply) in example.replies { sandbox.server.reply(path, reply) }
        let subscription = sandbox.subscription(scheme: example.scheme)
        let updated = try await sandbox.updater().update(subscription)

        #expect(updated.lastFailure == SubscriptionFailure(date: epoch, reason: example.reason))
        #expect(updated.consecutiveFailures == 1)
        #expect(updated.lastUpdated == nil)
        #expect(throws: ProfileStoreError.self) { try sandbox.store.subscriptionText(id: subscription.id) }
    }

    /// A subscription already updated once from `/good`, now pointing at `path`.
    private func storedSubscription(movedTo path: String) async throws -> Subscription {
        sandbox.server.reply("/good", .response(status: 200, headers: [:], body: profile))
        var stored = try await sandbox.updater().update(sandbox.subscription("/good"))
        try #require(stored.lastFailure == nil)
        stored.url = sandbox.server.url(path)
        return stored
    }

    @Test func recordsAnUnreachableServer() async throws {
        let stored = try await storedSubscription(movedTo: "/down")
        sandbox.server.reply("/down", .failure(.cannotConnectToHost))
        let failed = try await sandbox.updater().update(stored)

        let reason = try #require(failed.lastFailure?.reason)
        guard case .unreachable(let code, _) = reason else {
            Issue.record("expected an unreachable server, got \(reason)")
            return
        }
        #expect(code == URLError.cannotConnectToHost.rawValue)
        #expect(failed.consecutiveFailures == stored.consecutiveFailures + 1)
        #expect(try sandbox.store.subscriptionText(id: stored.id) == profile)
    }

    /// Cancelling the caller stops the download and counts as no attempt at all.
    @Test(.timeLimit(.minutes(1)))
    func aCancelledUpdateLeavesEverythingAsItWas() async throws {
        let stored = try await storedSubscription(movedTo: "/slow")
        let events = sandbox.server.events("/slow")
        sandbox.server.reply("/slow", .hang(headers: ["Content-Length": "1000"], body: Data("rules:\n".utf8)))
        let updater = sandbox.updater()
        let update = Task { try await updater.update(stored) }

        var seen = events.makeAsyncIterator()
        #expect(await seen.next() == .hung)
        update.cancel()
        #expect(try await update.value == stored)
        #expect(await seen.next() == .stopped)
        #expect(try sandbox.store.subscriptionText(id: stored.id) == profile)
    }

    /// A text the composer rejects is a failed update: the last good text stays, and the next
    /// good one clears the failure.
    @Test func keepsTheLastGoodTextWhenTheNewOneIsUnusable() async throws {
        let good = Date(timeIntervalSince1970: 1_700_000_000)
        sandbox.server.reply(
            "/sub",
            .response(status: 200, headers: ["subscription-userinfo": "total=10"], body: profile))
        let first = try await sandbox.updater(at: good).update(sandbox.subscription())

        sandbox.server.reply(
            "/sub",
            .response(status: 200, headers: ["subscription-userinfo": "total=99"], body: Data("rules: [".utf8)))
        let failed = try await sandbox.updater().update(first)
        let reason = try #require(failed.lastFailure?.reason)
        guard case .invalidProfile = reason else {
            Issue.record("expected an invalid profile, got \(reason)")
            return
        }
        #expect(failed.consecutiveFailures == 1)
        #expect(failed.lastUpdated == good)
        #expect(failed.usage == SubscriptionUsage(total: 10))
        #expect(try sandbox.store.subscriptionText(id: first.id) == profile)

        sandbox.server.reply("/sub", .response(status: 200, headers: [:], body: profile))
        let recovered = try await sandbox.updater().update(failed)
        #expect(recovered.lastFailure == nil)
        #expect(recovered.consecutiveFailures == 0)
        #expect(recovered.lastUpdated == epoch)
    }
}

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
}
