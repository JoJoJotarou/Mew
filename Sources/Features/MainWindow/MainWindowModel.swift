import Foundation
import OSLog
import Observation

@Observable
public final class MainWindowModel {
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var step = 0
    @ObservationIgnored private var nextConnectionID = PrototypeData.initialConnectionCount
    @ObservationIgnored private var nextLogID = PrototypeData.initialLogCount

    private(set) var connections: [MainWindowConnection]
    private(set) var logs: [MainWindowLog]
    var query = ""
    var logFilter: MainWindowLogFilter = .all

    public init(clock: any Clock<Duration>) {
        self.clock = clock
        let initialConnections = (0..<PrototypeData.initialConnectionCount).map { id in
            PrototypeData.connection(id: id, age: 7 + id * 23 % 890)
        }
        connections = initialConnections
        logs = (0..<PrototypeData.initialLogCount).map { id in
            PrototypeData.log(id: id, connection: initialConnections[id % initialConnections.count])
        }
    }

    var filteredConnections: [MainWindowConnection] {
        let search = searchTerm
        guard !search.isEmpty else { return connections }
        return connections.filter { row in
            [row.host, row.app, row.rule, row.chain].contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var filteredRules: [MainWindowRule] {
        let search = searchTerm
        guard !search.isEmpty else { return PrototypeData.rules }
        return PrototypeData.rules.filter { row in
            [row.type, row.payload, row.target, row.source].contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var filteredLogs: [MainWindowLog] {
        let search = searchTerm
        let level = logFilter.level
        return logs.filter { row in
            (level == nil || level == row.level)
                && (search.isEmpty || row.message.localizedCaseInsensitiveContains(search))
        }
    }

    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func closeAllConnections() {
        Log.mainWindow.notice("prototype: closing all connections needs the mihomo core")
    }

    func addRule() {
        Log.mainWindow.notice("prototype: adding a rule needs the mihomo core")
    }

    func clearLogs() {
        logs.removeAll()
    }

    func run() async {
        while !Task.isCancelled {
            do {
                try await clock.sleep(for: .milliseconds(500))
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch {
                Log.mainWindow.error("prototype clock stopped: \(error.localizedDescription)")
                return
            }
            advance()
        }
    }

    private func advance() {
        step += 1
        if step.isMultiple(of: 2) {
            for index in connections.indices {
                PrototypeData.updateRates(&connections[index], tick: step / 2)
                connections[index].downloadTotal += connections[index].downloadSpeed
                connections[index].uploadTotal += connections[index].uploadSpeed
                connections[index].durationSeconds += 1
            }
        }
        if step.isMultiple(of: 10) {
            connections.removeFirst()
            var connection = PrototypeData.connection(id: nextConnectionID, age: 0)
            PrototypeData.updateRates(&connection, tick: step / 2)
            connections.append(connection)
            nextConnectionID += 1
        }
        if step.isMultiple(of: 3) {
            let connection = connections[nextLogID % connections.count]
            logs.append(PrototypeData.log(id: nextLogID, connection: connection))
            logs.removeFirst(max(0, logs.count - 500))
            nextLogID += 1
        }
    }
}
