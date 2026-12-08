#if DEBUG
    import Foundation
    import os

    /// Thread-safe in-memory `TrafficLedgerStore` double for unit tests and SwiftUI previews.
    public final class MockTrafficLedgerStore: TrafficLedgerStore {
        private struct State: Sendable {
            var ledgers: [LocalDay: DailyTrafficLedger]
            var loadError: TrafficLedgerError?
            var saveError: TrafficLedgerError?
            var saveCallCount = 0
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(
            ledgers: [LocalDay: DailyTrafficLedger] = [:],
            loadError: TrafficLedgerError? = nil,
            saveError: TrafficLedgerError? = nil
        ) {
            self.state = OSAllocatedUnfairLock(
                initialState: State(
                    ledgers: ledgers,
                    loadError: loadError,
                    saveError: saveError
                )
            )
        }

        public var ledgers: [LocalDay: DailyTrafficLedger] {
            get { state.withLock { $0.ledgers } }
            set { state.withLock { $0.ledgers = newValue } }
        }

        public var loadError: TrafficLedgerError? {
            get { state.withLock { $0.loadError } }
            set { state.withLock { $0.loadError = newValue } }
        }

        public var saveError: TrafficLedgerError? {
            get { state.withLock { $0.saveError } }
            set { state.withLock { $0.saveError = newValue } }
        }

        public var saveCallCount: Int {
            state.withLock { $0.saveCallCount }
        }

        public func loadDay(_ day: LocalDay) throws(TrafficLedgerError) -> DailyTrafficLedger? {
            let result: Result<DailyTrafficLedger?, TrafficLedgerError> = state.withLock { state in
                if let error = state.loadError { return .failure(error) }
                return .success(state.ledgers[day])
            }
            return try result.get()
        }

        public func saveDay(_ ledger: DailyTrafficLedger) throws(TrafficLedgerError) {
            let result: Result<Void, TrafficLedgerError> = state.withLock { state in
                if let error = state.saveError { return .failure(error) }
                state.saveCallCount += 1
                state.ledgers[ledger.day] = ledger
                return .success(())
            }
            try result.get()
        }

        public func prune(keepingSince oldestDay: LocalDay) throws(TrafficLedgerError) {
            state.withLock { state in
                state.ledgers = state.ledgers.filter { $0.key >= oldestDay }
            }
        }
    }
#endif
