import Foundation
import Observation
import os

/// Pure, deterministic accounting engine that folds mihomo `TrafficSample` and
/// `ConnectionSnapshot` streams into a `DailyTrafficLedger`.
///
/// Counter rules:
/// - **Real bytes only**: counts raw transferred bytes without subscription multipliers.
/// - **Attach vs. core restart**: mihomo's `upTotal`/`downTotal` are cumulative since core
///   start. The first sample after `init` or `resetSessionBaseline()` establishes a baseline
///   without attributing pre-attach traffic to today. During an active session, each counter
///   uses `TrafficMath.byteDelta` independently, so a core restart (both counters reset near 0)
///   counts post-restart bytes in full while an asymmetric counter drop never double-counts
///   the opposite direction.
/// - **Per-exit attribution**: the first `ConnectionSnapshot` after `init` or
///   `resetSessionBaseline()` baselines open connections; later snapshots count new
///   connections and positive deltas (or full bytes if a connection ID is reused with lower
///   counters), keyed by `chains.first` while skipping `REJECT` and `REJECT-DROP`. Duplicate
///   connection IDs within a single snapshot are ignored after the first occurrence.
/// - **Midnight rollover**: crossing into a new local calendar day resets `today` to a
///   fresh ledger while preserving cumulative counter baselines so traffic counts seamlessly
///   into hour `0` of the new day.
struct TrafficLedgerEngine: Sendable {
    private(set) var today: DailyTrafficLedger
    private(set) var isDirty = false
    let calendar: Calendar

    private var previousTotals: (up: Int, down: Int)?
    private var previousConnections: [String: (upload: Int, download: Int)]?

    init(
        day: LocalDay,
        initialLedger: DailyTrafficLedger? = nil,
        calendar: Calendar = .current
    ) {
        self.today = initialLedger ?? DailyTrafficLedger(day: day)
        self.calendar = LocalDay.gregorianCalendar(timeZone: calendar.timeZone)
    }

    /// Clears cumulative stream and connection baselines so the next sample/snapshot
    /// establishes a fresh baseline (e.g. after detaching or re-attaching to a core) without
    /// discarding bytes already recorded in `today`.
    mutating func resetSessionBaseline() {
        previousTotals = nil
        previousConnections = nil
    }

    /// Replaces `today` with `ledger` (preserving counter baselines) and sets `isDirty`.
    mutating func rollOver(to ledger: DailyTrafficLedger, isDirty: Bool = false) {
        if ledger.day == today.day {
            if today != ledger {
                today = ledger
            }
            self.isDirty = isDirty
            return
        }

        today = ledger
        self.isDirty = isDirty
    }

    /// Marks the current day's ledger as persisted.
    mutating func markFlushed() {
        isDirty = false
    }

    /// Ingests a `TrafficSample` at `date`. Returns the previous day's dirty ledger if
    /// `date` crossed into a new local calendar day.
    @discardableResult
    mutating func ingest(_ sample: TrafficSample, at date: Date) -> DailyTrafficLedger? {
        let completedDay = advanceDayIfNeeded(for: date)

        let upTotal = max(sample.upTotal, 0)
        let downTotal = max(sample.downTotal, 0)
        let deltaUp: Int
        let deltaDown: Int
        if let previous = previousTotals {
            deltaUp = TrafficMath.byteDelta(upTotal, since: previous.up)
            deltaDown = TrafficMath.byteDelta(downTotal, since: previous.down)
        } else {
            deltaUp = 0
            deltaDown = 0
        }
        previousTotals = (upTotal, downTotal)

        if deltaUp > 0 || deltaDown > 0 {
            let hour = calendar.component(.hour, from: date)
            today.hourly[hour, default: .zero] += TrafficBytes(upload: deltaUp, download: deltaDown)
            isDirty = true
        }
        return completedDay
    }

    /// Ingests a `ConnectionSnapshot` at `date` for per-exit byte attribution. Returns the
    /// previous day's dirty ledger if `date` crossed into a new local calendar day.
    @discardableResult
    mutating func ingest(_ snapshot: ConnectionSnapshot, at date: Date) -> DailyTrafficLedger? {
        let completedDay = advanceDayIfNeeded(for: date)

        var nextConnections = [String: (upload: Int, download: Int)](minimumCapacity: snapshot.connections.count)
        for connection in snapshot.connections {
            guard nextConnections[connection.id] == nil else { continue }
            let upload = max(connection.upload, 0)
            let download = max(connection.download, 0)
            nextConnections[connection.id] = (upload, download)

            guard let previousConnections,
                let exit = connection.chains.first,
                !ExitTraffic.rejected.contains(exit)
            else { continue }

            let before = previousConnections[connection.id]
            let upDelta = TrafficMath.byteDelta(upload, since: before?.upload)
            let downDelta = TrafficMath.byteDelta(download, since: before?.download)
            if upDelta > 0 || downDelta > 0 {
                today.byExit[exit, default: .zero] += TrafficBytes(upload: upDelta, download: downDelta)
                isDirty = true
            }
        }
        previousConnections = nextConnections
        return completedDay
    }

    private mutating func advanceDayIfNeeded(for date: Date) -> DailyTrafficLedger? {
        let day = LocalDay(date: date, calendar: calendar)
        guard day != today.day else { return nil }
        let completedDay = isDirty ? today : nil
        today = DailyTrafficLedger(day: day)
        isDirty = false
        return completedDay
    }
}

/// Observable coordinator that tracks today's real traffic ledger across core restarts,
/// local midnight rollovers, and persistence via `TrafficLedgerStore`.
@MainActor
@Observable
public final class TrafficLedger {
    public private(set) var today: DailyTrafficLedger

    @ObservationIgnored public let retentionDays: Int
    @ObservationIgnored private let store: any TrafficLedgerStore
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var engine: TrafficLedgerEngine
    @ObservationIgnored private var pendingDirtyLedgers: [LocalDay: DailyTrafficLedger] = [:]
    @ObservationIgnored private var hasStarted = false

    public init(
        store: any TrafficLedgerStore,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date,
        retentionDays: Int = 31
    ) {
        precondition(retentionDays > 0, "TrafficLedger retentionDays must be positive")
        let normalizedCalendar = LocalDay.gregorianCalendar(timeZone: calendar.timeZone)
        self.store = store
        self.calendar = normalizedCalendar
        self.now = now
        self.retentionDays = retentionDays

        let initialDay = LocalDay(date: now(), calendar: normalizedCalendar)
        self.engine = TrafficLedgerEngine(day: initialDay, calendar: normalizedCalendar)
        self.today = self.engine.today
    }

    /// Loads persisted data for the current local day, flushes pending days, and prunes expired files.
    public func start() {
        let currentDay = LocalDay(date: now(), calendar: calendar)
        hasStarted = true
        if currentDay != engine.today.day {
            prepareForDay(currentDay)
        } else {
            if !engine.isDirty, let loaded = loadLedger(for: currentDay) {
                engine.rollOver(to: loaded, isDirty: false)
                syncToday()
            }
            flushPendingLedgers()
            pruneOldDays(relativeTo: currentDay)
        }
    }

    /// Clears session baselines when detaching or re-attaching to a core while preserving today's totals.
    public func resetSessionBaseline() {
        engine.resetSessionBaseline()
    }

    /// Records incremental upload/download bytes from a `TrafficSample`.
    /// Automatically loads today's persisted ledger first if `start()` has not yet been called.
    public func ingest(_ sample: TrafficSample) {
        let date = now()
        let currentDay = LocalDay(date: date, calendar: calendar)
        ensureStarted(for: currentDay)
        prepareForDay(currentDay)
        if let completed = engine.ingest(sample, at: date) {
            persistOrQueue(completed)
        }
        syncToday()
    }

    /// Records incremental per-exit upload/download bytes from a `ConnectionSnapshot`.
    /// Automatically loads today's persisted ledger first if `start()` has not yet been called.
    public func ingest(_ snapshot: ConnectionSnapshot) {
        let date = now()
        let currentDay = LocalDay(date: date, calendar: calendar)
        ensureStarted(for: currentDay)
        prepareForDay(currentDay)
        if let completed = engine.ingest(snapshot, at: date) {
            persistOrQueue(completed)
        }
        syncToday()
    }

    /// Writes any dirty day ledger(s) to `store` and clears their dirty state on success.
    public func flushIfNeeded() {
        let currentDay = LocalDay(date: now(), calendar: calendar)
        ensureStarted(for: currentDay)
        prepareForDay(currentDay)
        flushPendingLedgers()

        if engine.isDirty, saveLedger(engine.today) {
            engine.markFlushed()
        }
    }

    private func ensureStarted(for currentDay: LocalDay) {
        guard !hasStarted else { return }
        hasStarted = true
        if currentDay == engine.today.day, !engine.isDirty, let loaded = loadLedger(for: currentDay) {
            engine.rollOver(to: loaded, isDirty: false)
            syncToday()
        }
        pruneOldDays(relativeTo: currentDay)
    }

    private func prepareForDay(_ incomingDay: LocalDay) {
        guard incomingDay != engine.today.day else { return }

        if engine.isDirty {
            persistOrQueue(engine.today)
        }
        pruneOldDays(relativeTo: incomingDay)
        flushPendingLedgers()

        if let pending = pendingDirtyLedgers.removeValue(forKey: incomingDay) {
            engine.rollOver(to: pending, isDirty: true)
        } else {
            let nextLedger = loadLedger(for: incomingDay) ?? DailyTrafficLedger(day: incomingDay)
            engine.rollOver(to: nextLedger, isDirty: false)
        }
        syncToday()
    }

    private func flushPendingLedgers() {
        for day in pendingDirtyLedgers.keys.sorted() {
            guard let ledger = pendingDirtyLedgers[day] else { continue }
            if saveLedger(ledger) {
                pendingDirtyLedgers.removeValue(forKey: day)
            }
        }
    }

    private func persistOrQueue(_ ledger: DailyTrafficLedger) {
        if !saveLedger(ledger) {
            pendingDirtyLedgers[ledger.day] = ledger
        }
    }

    private func loadLedger(for day: LocalDay) -> DailyTrafficLedger? {
        do throws(TrafficLedgerError) {
            return try store.loadDay(day)
        } catch {
            Log.mihomo.error("loading traffic ledger failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    private func saveLedger(_ ledger: DailyTrafficLedger) -> Bool {
        do throws(TrafficLedgerError) {
            try store.saveDay(ledger)
            return true
        } catch {
            Log.mihomo.error("saving traffic ledger failed: \(String(describing: error), privacy: .private)")
            return false
        }
    }

    private func pruneOldDays(relativeTo day: LocalDay) {
        guard let oldestDay = day.adding(days: -retentionDays, calendar: calendar) else { return }
        pendingDirtyLedgers = pendingDirtyLedgers.filter { $0.key >= oldestDay }
        do throws(TrafficLedgerError) {
            try store.prune(keepingSince: oldestDay)
        } catch {
            Log.mihomo.error("pruning traffic ledgers failed: \(String(describing: error), privacy: .private)")
        }
    }

    private func syncToday() {
        if today != engine.today {
            today = engine.today
        }
    }
}
