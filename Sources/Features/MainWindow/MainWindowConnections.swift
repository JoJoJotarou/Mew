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
            TableColumn(Text("Speed", bundle: .module), value: \.downloadSpeed) { row in
                trafficPair(download: row.downloadSpeed, upload: row.uploadSpeed, isRate: true)
            }
            .width(min: 85, ideal: 102)
            TableColumn(Text("Total", bundle: .module), value: \.downloadTotal) { row in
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
        HStack(spacing: 8) {
            traffic(upload, "arrow.up", MainWindowColor.upload, isRate: isRate)
            traffic(download, "arrow.down", MainWindowColor.download, isRate: isRate)
        }
        .lineLimit(1)
        .font(.caption)
    }

    private func traffic(_ bytes: Int, _ symbol: String, _ color: Color, isRate: Bool) -> some View {
        let size = Self.byteCount(bytes)
        let amount = isRate ? "\(size)/s" : size
        return HStack(spacing: 2) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(color)
            Text(verbatim: amount)
                .monospacedDigit()
        }
    }

    private static let byteUnits = ["B", "KB", "MB", "GB", "TB"]

    /// "0 B", "13 KB", "1.2 MB": decimal units, one decimal below 10, like the hero's
    /// speeds. Units stay English in every language; the system formatter would print 字节.
    private static func byteCount(_ bytes: Int) -> String {
        var value = Double(max(bytes, 0))
        var unit = 0
        while value.rounded() >= 1000, unit < byteUnits.count - 1 {
            value /= 1000
            unit += 1
        }
        let hasDecimal = unit > 0 && (value * 10).rounded() < 100
        return "\(String(format: hasDecimal ? "%.1f" : "%.0f", value)) \(byteUnits[unit])"
    }
}

func routeColor(_ route: MainWindowRoute) -> Color {
    switch route {
    case .direct: MainWindowColor.good
    case .reject: MainWindowColor.critical
    case .proxy: .primary
    }
}
