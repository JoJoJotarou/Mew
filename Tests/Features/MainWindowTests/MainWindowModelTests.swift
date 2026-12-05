import Platform
import Testing

@testable import MainWindowFeature

@MainActor
struct MainWindowModelTests {
    @Test func connectionsKeepTheirIdentityWhileTrafficUpdatesAndOneIsReplaced() async throws {
        let clock = MockClock()
        let model = MainWindowModel(clock: clock)
        let ids = model.connections.map(\.id)
        let previous = try #require(model.connections.dropFirst().first)
        let stream = Task { await model.run() }
        defer { stream.cancel() }
        await clock.waitForSleepers()

        await advance(clock, inHalfSeconds: 2)
        let updated = try #require(model.connections.first { $0.id == previous.id })
        #expect(model.connections.map(\.id) == ids)
        #expect(updated.durationSeconds == previous.durationSeconds + 1)
        #expect(updated.downloadSpeed != previous.downloadSpeed)
        #expect(updated.downloadTotal > previous.downloadTotal)
        #expect(updated.uploadTotal > previous.uploadTotal)

        await advance(clock, inHalfSeconds: 8)
        #expect(model.connections.count == ids.count)
        #expect(Array(model.connections.dropLast().map(\.id)) == Array(ids.dropFirst()))
        let new = try #require(model.connections.last)
        #expect(!ids.contains(new.id))
        #expect(new.durationSeconds == 0)
    }

    @Test func logStreamAppendsAtItsOwnCadenceAndContinuesAfterClear() async throws {
        let clock = MockClock()
        let model = MainWindowModel(clock: clock)
        let ids = model.logs.map(\.id)
        let stream = Task { await model.run() }
        defer { stream.cancel() }
        await clock.waitForSleepers()

        await advance(clock, inHalfSeconds: 2)
        #expect(model.logs.map(\.id) == ids)

        await advance(clock, inHalfSeconds: 1)
        #expect(model.logs.count == ids.count + 1)
        #expect(model.logs.dropLast().map(\.id) == ids)
        let newest = try #require(model.logs.last)

        model.clearLogs()
        #expect(model.logs.isEmpty)
        await advance(clock, inHalfSeconds: 3)
        #expect(model.logs.map(\.id) == [newest.id + 1])
    }

    @Test func searchesAndLevelFilterNarrowTheVisibleRows() {
        let model = MainWindowModel(clock: MockClock())
        for query in [" openAI ", "SAFARI", "GEOSITE", "节点选择"] {
            model.query = query
            #expect(!model.filteredConnections.isEmpty)
            #expect(model.filteredConnections.count < model.connections.count)
        }
        model.query = "DOMAIN-SUFFIX"
        #expect(!model.filteredRules.isEmpty)
        #expect(model.filteredRules.allSatisfy { $0.type == "DOMAIN-SUFFIX" })

        model.query = "timeout"
        model.logFilter = .error
        #expect(!model.filteredLogs.isEmpty)
        #expect(model.filteredLogs.allSatisfy { $0.level == .error && $0.message.contains("timeout") })
        model.query = "no such log"
        #expect(model.filteredLogs.isEmpty)
    }

    private func advance(_ clock: MockClock, inHalfSeconds count: Int) async {
        for _ in 0..<count {
            clock.advance(by: .milliseconds(500))
            await clock.waitForSleepers()
        }
    }
}
