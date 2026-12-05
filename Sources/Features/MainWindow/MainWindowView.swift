import SwiftUI

public struct MainWindowView: View {
    public static var windowTitle: Text { Text("Mew", bundle: .module) }

    private let model: MainWindowModel
    private let runsPrototype: Bool
    @State private var page: MainWindowPage?

    public init(model: MainWindowModel) {
        self.init(model: model, page: .connections, runsPrototype: true)
    }

    init(model: MainWindowModel, page: MainWindowPage, runsPrototype: Bool) {
        self.model = model
        self.runsPrototype = runsPrototype
        _page = State(initialValue: page)
    }

    private var selectedPage: MainWindowPage { page ?? .connections }

    public var body: some View {
        @Bindable var model = model
        return NavigationSplitView {
            List(MainWindowPage.allCases, selection: $page) { item in
                Label {
                    item.title
                } icon: {
                    Image(systemName: item.symbol)
                }
                .badge(item == .connections ? Text(model.connections.count, format: .number) : nil)
                .tag(item)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 154, ideal: 178, max: 230)
        } detail: {
            detail
                .navigationTitle(selectedPage.titleString)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        pageActions
                    }
                }
                .searchable(text: $model.query, placement: .toolbar, prompt: Text("Search", bundle: .module))
        }
        .onChange(of: page) { model.query = "" }
        .task {
            if runsPrototype { await model.run() }
        }
    }

    @ViewBuilder private var detail: some View {
        switch selectedPage {
        case .connections:
            MainWindowConnections(rows: model.filteredConnections)
        case .rules:
            MainWindowRules(rows: model.filteredRules)
        case .logs:
            MainWindowLogs(rows: model.filteredLogs)
        }
    }

    @ViewBuilder private var pageActions: some View {
        @Bindable var model = model
        switch selectedPage {
        case .connections:
            Button(action: model.closeAllConnections) {
                Text("Close All Connections", bundle: .module)
            }
        case .rules:
            Button(action: model.addRule) {
                Text("Add Rule…", bundle: .module)
            }
        case .logs:
            Picker(selection: $model.logFilter) {
                ForEach(MainWindowLogFilter.allCases, id: \.self) { level in
                    Text(verbatim: level.title).tag(level)
                }
            } label: {
                Text("Level", bundle: .module)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            Button(action: model.clearLogs) {
                Text("Clear", bundle: .module)
            }
        }
    }
}

enum MainWindowPage: String, CaseIterable, Identifiable {
    case connections
    case rules
    case logs

    var id: Self { self }

    var titleString: String {
        switch self {
        case .connections: String(localized: "Connections", bundle: .module)
        case .rules: String(localized: "Rules", bundle: .module)
        case .logs: String(localized: "Logs", bundle: .module)
        }
    }

    var title: Text { Text(verbatim: titleString) }

    var symbol: String {
        switch self {
        case .connections: "network"
        case .rules: "list.bullet.rectangle"
        case .logs: "text.alignleft"
        }
    }
}
