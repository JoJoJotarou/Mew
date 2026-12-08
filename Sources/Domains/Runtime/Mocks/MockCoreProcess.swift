#if DEBUG
    import Foundation
    import Mihomo
    import os

    /// Controllable in-memory `CoreProcess` double for unit tests and SwiftUI previews.
    public final class MockCoreProcess: CoreProcess {
        public struct StartCall: Equatable, Sendable {
            public let configuration: String
            public let ports: CorePorts

            public init(configuration: String, ports: CorePorts) {
                self.configuration = configuration
                self.ports = ports
            }
        }

        public typealias StartHandler =
            @Sendable (_ configuration: String, _ ports: CorePorts) async -> Result<any MihomoClient, CoreProcessError>
        public typealias StopHandler = @Sendable () async -> Void

        private struct State: Sendable {
            var startCalls: [StartCall] = []
            var stopCount = 0
            var startHandler: StartHandler?
            var stopHandler: StopHandler?
            var defaultClient: MockMihomoClient?
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(
            defaultClient: MockMihomoClient? = nil,
            startHandler: StartHandler? = nil,
            stopHandler: StopHandler? = nil
        ) {
            self.state = OSAllocatedUnfairLock(
                initialState: State(
                    startHandler: startHandler,
                    stopHandler: stopHandler,
                    defaultClient: defaultClient
                ))
        }

        public var startCalls: [StartCall] {
            state.withLock { $0.startCalls }
        }

        public var stopCount: Int {
            state.withLock { $0.stopCount }
        }

        public var startHandler: StartHandler? {
            get { state.withLock { $0.startHandler } }
            set { state.withLock { $0.startHandler = newValue } }
        }

        public var stopHandler: StopHandler? {
            get { state.withLock { $0.stopHandler } }
            set { state.withLock { $0.stopHandler = newValue } }
        }

        public func start(configuration: String, ports: CorePorts) async throws(CoreProcessError) -> any MihomoClient {
            let (handler, fixedClient) = state.withLock { state in
                state.startCalls.append(StartCall(configuration: configuration, ports: ports))
                return (state.startHandler, state.defaultClient)
            }
            if Task.isCancelled { throw .cancelled }
            if let handler {
                return try await handler(configuration, ports).get()
            }
            if let fixedClient {
                return fixedClient
            }
            let mode = Self.extractMode(from: configuration) ?? "rule"
            return MockMihomoClient(
                configs: CoreConfigs(
                    mixedPort: Int(ports.mixed),
                    mode: mode,
                    logLevel: "warning",
                    allowLan: false,
                    bindAddress: "127.0.0.1",
                    tun: .init(enable: false)
                ))
        }

        public func stop() async {
            let handler = state.withLock { state in
                state.stopCount += 1
                return state.stopHandler
            }
            if let handler {
                await handler()
            }
        }

        private static func extractMode(from configuration: String) -> String? {
            for line in configuration.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("mode:") {
                    let value = trimmed.dropFirst("mode:".count)
                        .trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    if !value.isEmpty { return value }
                }
            }
            return nil
        }
    }
#endif
