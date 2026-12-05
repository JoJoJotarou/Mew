import SwiftUI

struct MainWindowRules: View {
    let rows: [MainWindowRule]
    @State private var selection: Int?
    @State private var sortOrder: [KeyPathComparator<MainWindowRule>] = []

    var body: some View {
        Table(rows.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
            TableColumn(Text("Type", bundle: .module), value: \.type)
                .width(min: 82, ideal: 128)
            TableColumn(Text("Payload", bundle: .module), value: \.payload)
                .width(min: 88, ideal: 158)
            TableColumn(Text("Target", bundle: .module), value: \.target) { row in
                route(row)
            }
            .width(min: 66, ideal: 124)
            TableColumn(Text("Hits", bundle: .module), value: \.hitCount) { row in
                hits(row)
            }
            .width(min: 44, ideal: 68)
            TableColumn(Text("Rule Set", bundle: .module), value: \.ruleSetName)
                .width(min: 62, ideal: 94)
            TableColumn(Text("Source", bundle: .module), value: \.source)
                .width(min: 78, ideal: 123)
        }
        .alternatingRowBackgrounds()
    }

    private func route(_ row: MainWindowRule) -> some View {
        Text(verbatim: row.target)
            .foregroundStyle(routeColor(row.disposition))
    }

    private func hits(_ row: MainWindowRule) -> some View {
        Text(row.hitCount, format: .number)
            .monospacedDigit()
    }
}

extension MainWindowRule {
    fileprivate var ruleSetName: String { ruleSet ?? "" }
}
