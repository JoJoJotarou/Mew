import SubscriptionsFeature
import SwiftUI

/// The main window: a full-height sidebar of pages and the chosen page beside it, the
/// window titled after that page.
struct MainWindow: View {
    let model: AppModel
    let onRegisterOpenMainWindow: ((@escaping @MainActor () -> Void) -> Void)?
    @Environment(\.openWindow) private var openWindow
    @State private var selection: MainWindowPage? = .subscriptions

    var body: some View {
        NavigationSplitView {
            List(MainWindowPage.allCases, selection: $selection) { page in
                Label {
                    page.title
                } icon: {
                    Image(systemName: page.symbol)
                }
                .tag(page)
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 180, max: 240)
        } detail: {
            // Clicking the sidebar's empty space clears the selection; restore it so the
            // highlighted row always matches the visible page.
            let page = selection ?? .subscriptions
            detail(page)
                .navigationTitle(page.title)
        }
        .frame(minWidth: 640, minHeight: 320)
        .onChange(of: selection) { oldValue, newValue in
            if newValue == nil {
                selection = oldValue ?? .subscriptions
            }
        }
        .onAppear {
            onRegisterOpenMainWindow? { openWindow(id: AppScenes.mainWindowID) }
        }
    }

    @ViewBuilder private func detail(_ page: MainWindowPage) -> some View {
        switch page {
        case .subscriptions:
            SubscriptionsView(model: model.subscriptions)
        }
    }
}

/// The sidebar's pages, in order. A new page is a case here and its view in `detail`.
enum MainWindowPage: CaseIterable, Identifiable {
    case subscriptions

    var id: Self { self }

    var title: Text {
        switch self {
        case .subscriptions: SubscriptionsView.title
        }
    }

    var symbol: String {
        switch self {
        case .subscriptions: SubscriptionsView.symbol
        }
    }
}
