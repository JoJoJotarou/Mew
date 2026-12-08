import Foundation
import Mihomo
import MihomoLive
import Testing
import os

@Suite("LocalDay")
struct LocalDayTests {
    @Test func dateStringFormatsZeroPaddedAndParsesValidDatesOnly() {
        let day = LocalDay(year: 2026, month: 3, day: 5)
        #expect(day.dateString == "2026-03-05")
        #expect(LocalDay(dateString: "2026-03-05") == day)

        // Leap years vs non-leap years and month boundaries.
        #expect(LocalDay(dateString: "2024-02-29") == LocalDay(year: 2024, month: 2, day: 29))
        #expect(LocalDay(dateString: "2000-02-29") == LocalDay(year: 2000, month: 2, day: 29))
        #expect(LocalDay(dateString: "2025-02-29") == nil)
        #expect(LocalDay(dateString: "1900-02-29") == nil)
        #expect(LocalDay(dateString: "2026-02-30") == nil)
        #expect(LocalDay(dateString: "2026-04-31") == nil)
        #expect(LocalDay(dateString: "2026-13-01") == nil)
        #expect(LocalDay(dateString: "2026-00-10") == nil)

        // Malformed format rejections.
        #expect(LocalDay(dateString: "2026-3-5") == nil)
        #expect(LocalDay(dateString: "26-03-05") == nil)
        #expect(LocalDay(dateString: "2026/03/05") == nil)
        #expect(LocalDay(dateString: "2026-03-05-01") == nil)
        #expect(LocalDay(dateString: "") == nil)
    }

    @Test func respectsCalendarTimeZoneAndComparableOrdering() throws {
        let instant = try makeDate(year: 2026, month: 12, day: 8, hour: 20, minute: 30, timeZoneSeconds: 0)

        let utcDay = LocalDay(date: instant, calendar: makeCalendar(timeZoneSeconds: 0))
        let tokyoDay = LocalDay(date: instant, calendar: makeCalendar(timeZoneSeconds: 9 * 3_600))

        #expect(utcDay == LocalDay(year: 2026, month: 12, day: 8))
        #expect(tokyoDay == LocalDay(year: 2026, month: 12, day: 9))
        #expect(utcDay < tokyoDay)
        #expect(LocalDay(year: 2026, month: 12, day: 31) < LocalDay(year: 2027, month: 1, day: 1))
    }

    @Test func codableRoundTripAndValidation() throws {
        let day = LocalDay(year: 2026, month: 12, day: 8)
        let data = try JSONEncoder().encode(day)
        #expect(String(decoding: data, as: UTF8.self) == "\"2026-12-08\"")
        #expect(try JSONDecoder().decode(LocalDay.self, from: data) == day)

        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(LocalDay.self, from: Data("\"2026-02-30\"".utf8))
        }
    }
}

@Suite("DailyTrafficLedger")
struct DailyTrafficLedgerTests {
    @Test func hourlyBucketsAndTotals() {
        let day = LocalDay(year: 2026, month: 12, day: 8)
        let ledger = DailyTrafficLedger(
            day: day,
            hourly: [
                0: TrafficBytes(upload: 100, download: 400),
                14: TrafficBytes(upload: 250, download: 750),
            ],
            byExit: ["Tokyo": TrafficBytes(upload: 350, download: 1_150)]
        )

        #expect(ledger.total == TrafficBytes(upload: 350, download: 1_150))
        #expect(ledger.total.total == 1_500)

        let buckets = ledger.hourlyBuckets
        #expect(buckets.count == 24)
        #expect(buckets.map(\.hour) == Array(0..<24))
        #expect(buckets[0] == HourlyTraffic(hour: 0, bytes: TrafficBytes(upload: 100, download: 400)))
        #expect(buckets[9] == HourlyTraffic(hour: 9, bytes: .zero))
        #expect(buckets[14] == HourlyTraffic(hour: 14, bytes: TrafficBytes(upload: 250, download: 750)))
    }

    @Test func rejectsCorruptHourKeysOnDecode() {
        let badJSON = Data(#"{"day":"2026-12-08","hourly":{"24":{"upload":1,"download":2}},"byExit":{}}"#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(DailyTrafficLedger.self, from: badJSON)
        }
    }
}

@Suite("TrafficLedger")
@MainActor
struct TrafficLedgerTests {
    @Test func accumulatesHourlyTrafficAcrossMultipleHours() throws {
        let calendar = makeCalendar(timeZoneSeconds: 8 * 3_600)
        let currentTime = StubNow(
            try makeDate(year: 2026, month: 12, day: 8, hour: 9, minute: 15, timeZoneSeconds: 8 * 3_600))
        let store = MockTrafficLedgerStore()
        let ledger = TrafficLedger(store: store, calendar: calendar, now: { currentTime.value })
        ledger.start()

        // First sample establishes baseline without adding pre-existing cumulative counters.
        ledger.ingest(TrafficSample(up: 100, down: 200, upTotal: 1_000, downTotal: 5_000))
        #expect(ledger.today.total == .zero)
        #expect(ledger.today.hourly.isEmpty)

        // Hour 9 ticks.
        currentTime.value = try makeDate(
            year: 2026, month: 12, day: 8, hour: 9, minute: 45, timeZoneSeconds: 8 * 3_600)
        ledger.ingest(TrafficSample(up: 50, down: 100, upTotal: 1_300, downTotal: 6_200))
        // Idle tick with zero delta should not create empty entries or change totals.
        ledger.ingest(TrafficSample(up: 0, down: 0, upTotal: 1_300, downTotal: 6_200))

        #expect(ledger.today.hourly[9] == TrafficBytes(upload: 300, download: 1_200))

        // Hour 10 ticks.
        currentTime.value = try makeDate(
            year: 2026, month: 12, day: 8, hour: 10, minute: 5, timeZoneSeconds: 8 * 3_600)
        ledger.ingest(TrafficSample(up: 200, down: 800, upTotal: 2_000, downTotal: 10_200))

        #expect(ledger.today.hourly[9] == TrafficBytes(upload: 300, download: 1_200))
        #expect(ledger.today.hourly[10] == TrafficBytes(upload: 700, download: 4_000))
        #expect(ledger.today.total == TrafficBytes(upload: 1_000, download: 5_200))
    }

    @Test func coreRestartPreservesTodayAndCountsPostRestartTraffic() throws {
        let calendar = makeCalendar(timeZoneSeconds: 0)
        let currentTime = StubNow(try makeDate(year: 2026, month: 12, day: 8, hour: 11, minute: 0, timeZoneSeconds: 0))
        let store = MockTrafficLedgerStore()
        let ledger = TrafficLedger(store: store, calendar: calendar, now: { currentTime.value })
        ledger.start()

        // Attach to core, then accumulate 1 MB up / 10 MB down.
        ledger.ingest(TrafficSample(up: 0, down: 0, upTotal: 0, downTotal: 0))
        ledger.ingest(TrafficSample(up: 1_000, down: 2_000, upTotal: 1_000_000, downTotal: 10_000_000))
        #expect(ledger.today.total == TrafficBytes(upload: 1_000_000, download: 10_000_000))

        // Core restarts mid-session: counters drop from (1M, 10M) to (2 KB, 8 KB).
        // Those post-restart bytes genuinely occurred after restart and must be counted.
        currentTime.value = try makeDate(year: 2026, month: 12, day: 8, hour: 11, minute: 5, timeZoneSeconds: 0)
        ledger.ingest(TrafficSample(up: 500, down: 1_500, upTotal: 2_000, downTotal: 8_000))
        #expect(ledger.today.total == TrafficBytes(upload: 1_002_000, download: 10_008_000))

        // Continued traffic after restart counts deltas normally.
        ledger.ingest(TrafficSample(up: 100, down: 200, upTotal: 3_000, downTotal: 12_000))
        #expect(ledger.today.total == TrafficBytes(upload: 1_003_000, download: 10_012_000))

        // If only one counter drops while the other climbs, each direction computes its delta
        // independently so an asymmetric drop never over-counts the opposite counter's lifetime total.
        ledger.ingest(TrafficSample(up: 50, down: 50, upTotal: 5_000, downTotal: 1_000))
        #expect(ledger.today.total == TrafficBytes(upload: 1_005_000, download: 10_013_000))
    }

    @Test func reattachingToRunningCoreEstablishesBaselineWithoutInflatingTotal() throws {
        let calendar = makeCalendar(timeZoneSeconds: 0)
        let currentTime = try makeDate(year: 2026, month: 12, day: 8, hour: 14, minute: 0, timeZoneSeconds: 0)
        let store = MockTrafficLedgerStore()
        let ledger = TrafficLedger(store: store, calendar: calendar, now: { currentTime })
        ledger.start()

        // First attach to a core that already moved 500 MB before Mew started.
        ledger.ingest(TrafficSample(up: 0, down: 0, upTotal: 100_000_000, downTotal: 500_000_000))
        #expect(ledger.today.total == .zero)

        ledger.ingest(TrafficSample(up: 1_000, down: 2_000, upTotal: 100_001_000, downTotal: 500_002_000))
        #expect(ledger.today.total == TrafficBytes(upload: 1_000, download: 2_000))

        // Simulate detach + re-attach to an already-running core with large counters.
        ledger.resetSessionBaseline()
        ledger.ingest(TrafficSample(up: 500, down: 500, upTotal: 250_000_000, downTotal: 900_000_000))
        #expect(ledger.today.total == TrafficBytes(upload: 1_000, download: 2_000))

        ledger.ingest(TrafficSample(up: 500, down: 500, upTotal: 250_000_500, downTotal: 900_003_000))
        #expect(ledger.today.total == TrafficBytes(upload: 1_500, download: 5_000))
    }

    @Test func midnightRolloverFlushesPreviousDayPrunesExpiredAndCountsIntoHourZero() throws {
        let calendar = makeCalendar(timeZoneSeconds: -8 * 3_600)
        let day1 = LocalDay(year: 2026, month: 12, day: 8)
        let day2 = LocalDay(year: 2026, month: 12, day: 9)
        let expiredDay = try #require(day2.adding(days: -32, calendar: calendar))
        let boundaryKeptDay = try #require(day2.adding(days: -31, calendar: calendar))
        let recentDay = try #require(day2.adding(days: -5, calendar: calendar))

        let store = MockTrafficLedgerStore(ledgers: [
            expiredDay: DailyTrafficLedger(day: expiredDay, hourly: [1: TrafficBytes(upload: 10, download: 20)]),
            boundaryKeptDay: DailyTrafficLedger(
                day: boundaryKeptDay, hourly: [2: TrafficBytes(upload: 30, download: 40)]),
            recentDay: DailyTrafficLedger(day: recentDay, hourly: [3: TrafficBytes(upload: 50, download: 60)]),
        ])

        let currentTime = StubNow(
            try makeDate(year: 2026, month: 12, day: 8, hour: 23, minute: 59, timeZoneSeconds: -8 * 3_600))
        let ledger = TrafficLedger(store: store, calendar: calendar, now: { currentTime.value })
        ledger.start()

        ledger.ingest(TrafficSample(up: 0, down: 0, upTotal: 1_000, downTotal: 2_000))
        ledger.ingest(TrafficSample(up: 200, down: 800, upTotal: 1_500, downTotal: 5_000))
        #expect(ledger.today.day == day1)
        #expect(ledger.today.hourly[23] == TrafficBytes(upload: 500, download: 3_000))

        // Cross local midnight into 2026-12-09 00:00:10 with core counters still climbing.
        currentTime.value = try makeDate(
            year: 2026, month: 12, day: 9, hour: 0, minute: 0, timeZoneSeconds: -8 * 3_600)
        ledger.ingest(TrafficSample(up: 100, down: 400, upTotal: 1_700, downTotal: 6_000))

        // Previous day was flushed to store.
        let savedDay1 = try #require(store.ledgers[day1])
        #expect(savedDay1.total == TrafficBytes(upload: 500, download: 3_000))
        #expect(savedDay1.hourly[23] == TrafficBytes(upload: 500, download: 3_000))

        // Expired day (>31 days old) was pruned; 31-day boundary and recent days remain.
        #expect(store.ledgers[expiredDay] == nil)
        #expect(store.ledgers[boundaryKeptDay] != nil)
        #expect(store.ledgers[recentDay] != nil)

        // New day starts at .zero plus only the post-midnight delta in hour 0.
        #expect(ledger.today.day == day2)
        #expect(ledger.today.hourly[0] == TrafficBytes(upload: 200, download: 1_000))
        #expect(ledger.today.total == TrafficBytes(upload: 200, download: 1_000))
    }

    @Test func startRestoresPersistedTodayAndFlushesIncrementalUpdates() throws {
        let calendar = makeCalendar(timeZoneSeconds: 0)
        let day = LocalDay(year: 2026, month: 12, day: 8)
        let persisted = DailyTrafficLedger(
            day: day,
            hourly: [8: TrafficBytes(upload: 400, download: 1_600)],
            byExit: ["Tokyo": TrafficBytes(upload: 400, download: 1_600)]
        )
        let store = MockTrafficLedgerStore(ledgers: [day: persisted])
        let currentTime = try makeDate(year: 2026, month: 12, day: 8, hour: 9, minute: 0, timeZoneSeconds: 0)

        let ledger = TrafficLedger(store: store, calendar: calendar, now: { currentTime })
        ledger.start()

        #expect(ledger.today == persisted)
        // Clean state should not trigger redundant disk writes.
        ledger.flushIfNeeded()
        #expect(store.saveCallCount == 0)

        ledger.ingest(TrafficSample(up: 0, down: 0, upTotal: 5_000, downTotal: 20_000))
        ledger.ingest(TrafficSample(up: 100, down: 500, upTotal: 5_100, downTotal: 20_500))
        ledger.flushIfNeeded()

        #expect(store.saveCallCount == 1)
        #expect(store.ledgers[day]?.hourly[8] == TrafficBytes(upload: 400, download: 1_600))
        #expect(store.ledgers[day]?.hourly[9] == TrafficBytes(upload: 100, download: 500))
        #expect(store.ledgers[day]?.total == TrafficBytes(upload: 500, download: 2_100))

        // Dirty flag is cleared after flush.
        ledger.flushIfNeeded()
        #expect(store.saveCallCount == 1)
    }

    @Test func nonGregorianSystemCalendarProducesValidGregorianLocalDay() throws {
        var hebrew = Calendar(identifier: .hebrew)
        hebrew.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        var japanese = Calendar(identifier: .japanese)
        japanese.timeZone = try #require(TimeZone(secondsFromGMT: 9 * 3_600))

        // 2027-03-10 falls in Hebrew leap month Adar II (month 13 in Hebrew calendar).
        let adarDate = try makeDate(year: 2027, month: 3, day: 10, hour: 12, minute: 0, timeZoneSeconds: 0)
        let hebrewDay = LocalDay(date: adarDate, calendar: hebrew)
        #expect(hebrewDay == LocalDay(year: 2027, month: 3, day: 10))
        #expect(LocalDay(dateString: hebrewDay.dateString) == hebrewDay)

        let jpDate = try makeDate(year: 2026, month: 12, day: 8, hour: 10, minute: 0, timeZoneSeconds: 9 * 3_600)
        let jpDay = LocalDay(date: jpDate, calendar: japanese)
        #expect(jpDay == LocalDay(year: 2026, month: 12, day: 8))
        #expect(LocalDay(dateString: jpDay.dateString) == jpDay)

        let store = MockTrafficLedgerStore()
        let ledger = TrafficLedger(store: store, calendar: hebrew, now: { adarDate })
        ledger.start()
        ledger.ingest(TrafficSample(up: 0, down: 0, upTotal: 100, downTotal: 200))
        ledger.ingest(TrafficSample(up: 10, down: 20, upTotal: 150, downTotal: 300))
        ledger.flushIfNeeded()
        #expect(store.ledgers[hebrewDay]?.total == TrafficBytes(upload: 50, download: 100))
    }

    @Test func ingestBeforeStartLoadsPersistedTodayWithoutDataLoss() throws {
        let calendar = makeCalendar(timeZoneSeconds: 0)
        let day = LocalDay(year: 2026, month: 12, day: 8)
        let persisted = DailyTrafficLedger(
            day: day,
            hourly: [7: TrafficBytes(upload: 300, download: 700)],
            byExit: ["Tokyo": TrafficBytes(upload: 300, download: 700)]
        )
        let store = MockTrafficLedgerStore(ledgers: [day: persisted])
        let currentTime = try makeDate(year: 2026, month: 12, day: 8, hour: 10, minute: 0, timeZoneSeconds: 0)

        let ledger = TrafficLedger(store: store, calendar: calendar, now: { currentTime })
        // Caller forgets to call start() before ingesting.
        ledger.ingest(TrafficSample(up: 0, down: 0, upTotal: 1_000, downTotal: 2_000))
        ledger.ingest(TrafficSample(up: 50, down: 100, upTotal: 1_050, downTotal: 2_100))
        ledger.flushIfNeeded()

        #expect(ledger.today.hourly[7] == TrafficBytes(upload: 300, download: 700))
        #expect(ledger.today.hourly[10] == TrafficBytes(upload: 50, download: 100))
        #expect(store.ledgers[day]?.total == TrafficBytes(upload: 350, download: 800))

        // Subsequent start() must not clobber live state.
        ledger.start()
        #expect(ledger.today.total == TrafficBytes(upload: 350, download: 800))
    }

    @Test func duplicateConnectionIDsInSingleSnapshotDoNotDoubleCount() throws {
        let calendar = makeCalendar(timeZoneSeconds: 0)
        let currentTime = try makeDate(year: 2026, month: 12, day: 8, hour: 16, minute: 0, timeZoneSeconds: 0)
        let store = MockTrafficLedgerStore()
        let ledger = TrafficLedger(store: store, calendar: calendar, now: { currentTime })
        ledger.start()

        ledger.ingest(
            ConnectionSnapshot(
                downloadTotal: 100,
                uploadTotal: 100,
                memory: 1_024,
                connections: [makeConnection(id: "dup", chains: ["Tokyo"], upload: 100, download: 100)]
            ))
        ledger.ingest(
            ConnectionSnapshot(
                downloadTotal: 500,
                uploadTotal: 500,
                memory: 1_024,
                connections: [
                    makeConnection(id: "dup", chains: ["Tokyo"], upload: 500, download: 500),
                    makeConnection(id: "dup", chains: ["Tokyo"], upload: 500, download: 500),
                ]
            ))

        #expect(ledger.today.byExit["Tokyo"] == TrafficBytes(upload: 400, download: 400))
    }

    @Test func attributesPerExitBytesExcludesRejectAndHandlesReusedIDs() throws {
        let calendar = makeCalendar(timeZoneSeconds: 0)
        let currentTime = try makeDate(year: 2026, month: 12, day: 8, hour: 15, minute: 0, timeZoneSeconds: 0)
        let store = MockTrafficLedgerStore()
        let ledger = TrafficLedger(store: store, calendar: calendar, now: { currentTime })
        ledger.start()

        // First snapshot establishes baseline for open connections without attributing pre-attach bytes.
        ledger.ingest(
            ConnectionSnapshot(
                downloadTotal: 10_000,
                uploadTotal: 2_000,
                memory: 1_000,
                connections: [
                    makeConnection(id: "c-tokyo", chains: ["Tokyo", "Proxy"], upload: 1_000, download: 5_000),
                    makeConnection(id: "c-direct", chains: ["DIRECT"], upload: 500, download: 2_500),
                    makeConnection(id: "c-reject", chains: ["REJECT"], upload: 100, download: 200),
                ]
            ))
        #expect(ledger.today.byExit.isEmpty)

        // Second snapshot:
        // - c-tokyo: +300 up, +1_200 down
        // - c-direct: +200 up, +500 down
        // - c-reject & c-drop: excluded
        // - c-new: newly opened connection on Singapore (+400 up, +1_600 down)
        // - c-empty: empty chains ignored
        ledger.ingest(
            ConnectionSnapshot(
                downloadTotal: 14_000,
                uploadTotal: 3_000,
                memory: 1_200,
                connections: [
                    makeConnection(id: "c-tokyo", chains: ["Tokyo", "Proxy"], upload: 1_300, download: 6_200),
                    makeConnection(id: "c-direct", chains: ["DIRECT"], upload: 700, download: 3_000),
                    makeConnection(id: "c-reject", chains: ["REJECT"], upload: 9_999, download: 9_999),
                    makeConnection(id: "c-drop", chains: ["REJECT-DROP"], upload: 8_888, download: 8_888),
                    makeConnection(id: "c-new", chains: ["Singapore", "Auto"], upload: 400, download: 1_600),
                    makeConnection(id: "c-empty", chains: [], upload: 50, download: 50),
                ]
            ))

        #expect(
            ledger.today.byExit == [
                "Tokyo": TrafficBytes(upload: 300, download: 1_200),
                "DIRECT": TrafficBytes(upload: 200, download: 500),
                "Singapore": TrafficBytes(upload: 400, download: 1_600),
            ])

        // Reused connection ID ("c-tokyo" drops from 1_300/6_200 down to 100/400 -> full 100/400 counted).
        ledger.ingest(
            ConnectionSnapshot(
                downloadTotal: 15_000,
                uploadTotal: 3_200,
                memory: 1_200,
                connections: [
                    makeConnection(id: "c-tokyo", chains: ["Tokyo", "Proxy"], upload: 100, download: 400)
                ]
            ))

        #expect(ledger.today.byExit["Tokyo"] == TrafficBytes(upload: 400, download: 1_600))

        // Re-attaching resets connection baseline without losing accumulated byExit totals.
        ledger.resetSessionBaseline()
        ledger.ingest(
            ConnectionSnapshot(
                downloadTotal: 99_000,
                uploadTotal: 9_900,
                memory: 1_200,
                connections: [
                    makeConnection(id: "c-post", chains: ["Tokyo"], upload: 9_900, download: 99_000)
                ]
            ))
        #expect(ledger.today.byExit["Tokyo"] == TrafficBytes(upload: 400, download: 1_600))
    }

    @Test func storeErrorsAreHandledGracefullyAndRetriedOnLaterFlush() throws {
        let calendar = makeCalendar(timeZoneSeconds: 0)
        let currentTime = try makeDate(year: 2026, month: 12, day: 8, hour: 12, minute: 0, timeZoneSeconds: 0)
        let store = MockTrafficLedgerStore(
            loadError: .corrupt(path: "/tmp/corrupt.json", problem: "bad json"),
            saveError: .unwritable(path: "/tmp/day.json", problem: "disk full")
        )
        let ledger = TrafficLedger(store: store, calendar: calendar, now: { currentTime })

        // Load error does not crash; ledger starts clean for today.
        ledger.start()
        #expect(ledger.today.total == .zero)

        ledger.ingest(TrafficSample(up: 0, down: 0, upTotal: 100, downTotal: 200))
        ledger.ingest(TrafficSample(up: 50, down: 100, upTotal: 150, downTotal: 300))

        // Save error logs without crashing and preserves dirty state for retry.
        ledger.flushIfNeeded()
        #expect(store.saveCallCount == 0)

        store.saveError = nil
        ledger.flushIfNeeded()
        #expect(store.saveCallCount == 1)
        #expect(
            store.ledgers[LocalDay(year: 2026, month: 12, day: 8)]?.total == TrafficBytes(upload: 50, download: 100))
    }
}

@Suite("LiveTrafficLedgerStore")
struct LiveTrafficLedgerStoreTests {
    @Test func roundTripAtomicOverwriteAndMissingDay() throws {
        let sandbox = LedgerSandbox()
        let day = LocalDay(year: 2026, month: 12, day: 8)

        #expect(try sandbox.store.loadDay(day) == nil)

        let initial = DailyTrafficLedger(
            day: day,
            hourly: [
                0: TrafficBytes(upload: 10, download: 20),
                9: TrafficBytes(upload: 300, download: 4_000),
            ],
            byExit: [
                "DIRECT": TrafficBytes(upload: 10, download: 20),
                "Tokyo": TrafficBytes(upload: 300, download: 4_000),
            ]
        )
        try sandbox.store.saveDay(initial)

        let file = sandbox.ledgerDirectory.appending(path: "2026-12-08.json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try sandbox.store.loadDay(day) == initial)

        // An open reader continues reading the old file intact while saveDay replaces it atomically.
        let oldData = try Data(contentsOf: file)
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }

        let updated = DailyTrafficLedger(
            day: day,
            hourly: [9: TrafficBytes(upload: 999, download: 8_888)],
            byExit: ["Tokyo": TrafficBytes(upload: 999, download: 8_888)]
        )
        try sandbox.store.saveDay(updated)

        #expect(try reader.readToEnd() == oldData)
        #expect(try sandbox.store.loadDay(day) == updated)
    }

    @Test func rejectsCorruptJSONAndMismatchedDay() throws {
        let sandbox = LedgerSandbox()
        try FileManager.default.createDirectory(at: sandbox.ledgerDirectory, withIntermediateDirectories: true)

        let day = LocalDay(year: 2026, month: 12, day: 8)
        let file = sandbox.ledgerDirectory.appending(path: "2026-12-08.json")
        try Data("{not valid json".utf8).write(to: file)

        #expect {
            try sandbox.store.loadDay(day)
        } throws: { error in
            if case .corrupt = error as? TrafficLedgerError { true } else { false }
        }

        // Valid JSON whose internal day does not match the filename is also treated as corrupt.
        let wrongDay = DailyTrafficLedger(day: LocalDay(year: 2026, month: 12, day: 7))
        let wrongDayData = try JSONEncoder().encode(wrongDay)
        try wrongDayData.write(to: file)

        #expect {
            try sandbox.store.loadDay(day)
        } throws: { error in
            if case .corrupt = error as? TrafficLedgerError { true } else { false }
        }
    }

    @Test func pruneDeletesStrictlyOlderDaysAndIgnoresUnrelatedFiles() throws {
        let sandbox = LedgerSandbox()
        let cutoff = LocalDay(year: 2026, month: 11, day: 8)

        // Pruning before the Ledger directory exists succeeds without error.
        try sandbox.store.prune(keepingSince: cutoff)

        let olderDay = LocalDay(year: 2026, month: 11, day: 7)
        let exactCutoff = cutoff
        let newerDay = LocalDay(year: 2026, month: 12, day: 8)

        try sandbox.store.saveDay(DailyTrafficLedger(day: olderDay))
        try sandbox.store.saveDay(DailyTrafficLedger(day: exactCutoff))
        try sandbox.store.saveDay(DailyTrafficLedger(day: newerDay))

        // Unrelated files and directories must survive prune.
        let notesFile = sandbox.ledgerDirectory.appending(path: "notes.txt")
        let invalidDateFile = sandbox.ledgerDirectory.appending(path: "2020-02-30.json")
        let nonDateJSON = sandbox.ledgerDirectory.appending(path: "summary.json")
        let nestedDir = sandbox.ledgerDirectory.appending(path: "2020-01-01.json", directoryHint: .isDirectory)
        try Data("keep".utf8).write(to: notesFile)
        try Data("{}".utf8).write(to: invalidDateFile)
        try Data("{}".utf8).write(to: nonDateJSON)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        try sandbox.store.prune(keepingSince: cutoff)

        #expect(try sandbox.store.loadDay(olderDay) == nil)
        #expect(try sandbox.store.loadDay(exactCutoff) != nil)
        #expect(try sandbox.store.loadDay(newerDay) != nil)
        #expect(FileManager.default.fileExists(atPath: notesFile.path))
        #expect(FileManager.default.fileExists(atPath: invalidDateFile.path))
        #expect(FileManager.default.fileExists(atPath: nonDateJSON.path))
        #expect(FileManager.default.fileExists(atPath: nestedDir.path))
    }
}

private final class StubNow: Sendable {
    private let current: OSAllocatedUnfairLock<Date>

    init(_ initial: Date) {
        self.current = OSAllocatedUnfairLock(initialState: initial)
    }

    var value: Date {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }
}

private final class LedgerSandbox {
    let root = FileManager.default.temporaryDirectory.appending(path: "mew-ledger-\(UUID().uuidString)")
    var ledgerDirectory: URL { root.appending(path: "Ledger", directoryHint: .isDirectory) }
    var store: LiveTrafficLedgerStore { LiveTrafficLedgerStore(root: root) }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }
}

private func makeCalendar(timeZoneSeconds: Int) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: timeZoneSeconds)!
    return calendar
}

private func makeDate(
    year: Int, month: Int, day: Int, hour: Int, minute: Int, timeZoneSeconds: Int
) throws -> Date {
    let calendar = makeCalendar(timeZoneSeconds: timeZoneSeconds)
    return try #require(
        calendar.date(
            from: DateComponents(
                year: year, month: month, day: day, hour: hour, minute: minute, second: 0
            )))
}

private func makeConnection(id: String, chains: [String], upload: Int, download: Int) -> Connection {
    Connection(
        id: id,
        upload: upload,
        download: download,
        start: "2026-12-08T11:23:39.302054-08:00",
        chains: chains,
        rule: "MATCH",
        rulePayload: "",
        metadata: ConnectionMetadata(
            network: "tcp",
            type: "HTTPS",
            sourceIP: "127.0.0.1",
            sourcePort: "50000",
            destinationIP: "1.1.1.1",
            destinationPort: "443",
            host: "example.com",
            process: "curl",
            processPath: "/usr/bin/curl"
        )
    )
}
