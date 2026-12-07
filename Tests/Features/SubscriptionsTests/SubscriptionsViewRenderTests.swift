import AppKit
import Platform
import Profiles
import RenderSupport
import Testing

@testable import SubscriptionsFeature

@MainActor
struct SubscriptionsViewRenderTests {
    private static let size = CGSize(width: 720, height: 240)

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func empty(_ appearance: NSAppearance.Name) throws {
        try render(
            view(MockSubscriptionStore()), size: Self.size, appearance: appearance, function: name("empty", appearance))
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func subscriptions(_ appearance: NSAppearance.Name) throws {
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "a"])
        try render(
            view(MockSubscriptionStore(subscriptions: Self.sampleSubscriptions), preferences: preferences),
            size: Self.size,
            appearance: appearance,
            function: name("subscriptions", appearance)
        )
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func updating(_ appearance: NSAppearance.Name) async throws {
        let gate = UpdateGate()
        let updater = MockSubscriptionUpdater { sub in
            await gate.wait()
            return .success(sub)
        }
        let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "a"])
        let model = SubscriptionsModel(
            store: MockSubscriptionStore(subscriptions: Self.sampleSubscriptions),
            updater: updater,
            preferences: preferences
        )
        model.load()

        let task = Task { await model.update(id: "b") }
        defer {
            gate.release()
            task.cancel()
        }
        await Task.yield()
        #expect(model.updatingIDs == ["b"])

        try render(
            SubscriptionsView(model: model),
            size: Self.size,
            appearance: appearance,
            function: name("updating", appearance)
        )
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func readFailure(_ appearance: NSAppearance.Name) throws {
        let error = ProfileStoreError.corrupt(
            path: "/Users/me/Library/Application Support/io.github.jojojotarou.mew/subscriptions.json",
            problem: "The data isn’t in the correct format.")
        try render(
            view(MockSubscriptionStore(error: error)), size: Self.size, appearance: appearance,
            function: name("readFailure", appearance))
    }

    private func view(
        _ store: MockSubscriptionStore,
        preferences: MockPreferencesStore = MockPreferencesStore()
    ) -> SubscriptionsView {
        let model = SubscriptionsModel(
            store: store,
            updater: MockSubscriptionUpdater(),
            preferences: preferences
        )
        // onAppear does not run off-screen.
        model.load()
        return SubscriptionsView(model: model)
    }

    private static var sampleSubscriptions: [Subscription] {
        var list = SubscriptionSamples.all
        list[1].updateInterval = 6 * 3_600
        list[2].updateInterval = 7 * 24 * 3_600
        return list
    }

    /// One image per appearance: the renderer names the file after the function.
    private func name(_ state: String, _ appearance: NSAppearance.Name) -> String {
        appearance == .darkAqua ? "\(state)Dark" : state
    }
}
