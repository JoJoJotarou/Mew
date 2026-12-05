import SwiftUI

struct MainWindowConnections: View {
    let rows: [MainWindowConnection]
    @State private var selection: Int?
    @State private var sortOrder: [KeyPathComparator<MainWindowConnection>] = []

    var body: some View {
        Table(rows.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
            TableColumn(Text("Host", bundle: .module), value: \.host)
                .width(min: 100, ideal: 139)
            TableColumn(Text("App", bundle: .module), value: \.app)
                .width(min: 47, ideal: 62)
            TableColumn(Text("Rule", bundle: .module), value: \.rule)
                .width(min: 66, ideal: 102)
            TableColumn(Text("Chain", bundle: .module), value: \.chain) { row in
                route(row)
            }
            .width(min: 73, ideal: 111)
            TableColumn(Text("↓ / ↑ Speed", bundle: .module), value: \.downloadSpeed) { row in
                trafficPair(download: row.downloadSpeed, upload: row.uploadSpeed, isRate: true)
            }
            .width(min: 85, ideal: 102)
            TableColumn(Text("↓ / ↑ Total", bundle: .module), value: \.downloadTotal) { row in
                trafficPair(download: row.downloadTotal, upload: row.uploadTotal)
            }
            .width(min: 82, ideal: 95)
            TableColumn(Text("Duration", bundle: .module), value: \.durationSeconds) { row in
                duration(row)
            }
            .width(min: 51, ideal: 59)
        }
        .alternatingRowBackgrounds()
    }

    private func route(_ row: MainWindowConnection) -> some View {
        Text(verbatim: row.chain)
            .foregroundStyle(routeColor(row.disposition))
            .help(Text(verbatim: row.chain))
    }

    private func duration(_ row: MainWindowConnection) -> some View {
        Text(Duration.seconds(row.durationSeconds), format: .time(pattern: .minuteSecond(padMinuteToLength: 2)))
            .monospacedDigit()
    }

    private func trafficPair(download: Int, upload: Int, isRate: Bool = false) -> some View {
        HStack(spacing: 4) {
            traffic(download, isRate: isRate, color: MainWindowColor.download)
            Text(verbatim: "/").foregroundStyle(.secondary)
            traffic(upload, isRate: isRate, color: MainWindowColor.upload)
        }
        .lineLimit(1)
        .font(.caption)
    }

    private func traffic(_ bytes: Int, isRate: Bool = false, color: Color) -> some View {
        let size = Int64(bytes).formatted(.byteCount(style: .file, spellsOutZero: false))
        let amount = isRate ? String(localized: "\(size)/s", bundle: .module) : size
        return Text(verbatim: amount)
            .monospacedDigit()
            .foregroundStyle(color)
    }
}

func routeColor(_ route: MainWindowRoute) -> Color {
    switch route {
    case .direct: MainWindowColor.good
    case .reject: MainWindowColor.critical
    case .proxy: .primary
    }
}
