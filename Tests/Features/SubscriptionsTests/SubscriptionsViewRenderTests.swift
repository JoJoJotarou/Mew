import AppKit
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
        try render(
            view(MockSubscriptionStore(subscriptions: SubscriptionSamples.all)), size: Self.size,
            appearance: appearance, function: name("subscriptions", appearance))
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

    private func view(_ store: MockSubscriptionStore) -> SubscriptionsView {
        let model = SubscriptionsModel(store: store)
        // onAppear does not run off-screen.
        model.load()
        return SubscriptionsView(model: model)
    }

    /// One image per appearance: the renderer names the file after the function.
    private func name(_ state: String, _ appearance: NSAppearance.Name) -> String {
        appearance == .darkAqua ? "\(state)Dark" : state
    }
}
