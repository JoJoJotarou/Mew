#if DEBUG
    import os

    public final class MockTUNVerifier: TUNVerifying {
        private struct State: Sendable {
            var result: TUNVerificationResult
            var error: (any Error)?
            var requests: [TUNVerificationRequest] = []
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(
            result: TUNVerificationResult = .init(interfaceReady: true, routesReady: true, dnsReady: true)
        ) {
            state = OSAllocatedUnfairLock(initialState: State(result: result))
        }

        public var result: TUNVerificationResult {
            get { state.withLock { $0.result } }
            set { state.withLock { $0.result = newValue } }
        }

        public var error: (any Error)? {
            get { state.withLock { $0.error } }
            set { state.withLock { $0.error = newValue } }
        }

        public var requests: [TUNVerificationRequest] {
            state.withLock { $0.requests }
        }

        public func verify(_ request: TUNVerificationRequest) async throws -> TUNVerificationResult {
            try state.withLock {
                $0.requests.append(request)
                if let error = $0.error { throw error }
                return $0.result
            }
        }
    }
#endif
