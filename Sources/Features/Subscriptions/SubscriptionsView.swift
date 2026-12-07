import Profiles
import SwiftUI

/// The main window's Subscriptions page: every subscription in the user's order, or why
/// there is none to show.
public struct SubscriptionsView: View {
    /// The page's name in the sidebar and the window's title.
    public static var title: Text { Text("Subscriptions", bundle: .module) }
    /// The page's sidebar symbol, the one the panel's subscription row uses.
    public static let symbol = "link"

    private let model: SubscriptionsModel

    public init(model: SubscriptionsModel) {
        self.model = model
    }

    public var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { model.load() }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle:
            Color.clear
        case .loaded(let subscriptions) where subscriptions.isEmpty:
            ContentUnavailableView {
                Label {
                    Text("No Subscriptions", bundle: .module)
                } icon: {
                    Image(systemName: Self.symbol)
                }
            }
        case .loaded(let subscriptions):
            SubscriptionsTable(subscriptions: subscriptions)
        case .failed(let error):
            ContentUnavailableView {
                Label {
                    Text("Can’t Read Subscriptions", bundle: .module)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
            } description: {
                SubscriptionsText.problem(error)
                    .textSelection(.enabled)
            }
        }
    }
}

#if DEBUG
    #Preview {
        SubscriptionsView(model: SubscriptionsModel(store: MockSubscriptionStore()))
    }
#endif
