#if DEBUG
    import Foundation
    import Mihomo
    import os

    /// Controllable in-memory `CoreProcess` double for unit tests and SwiftUI previews.
    public final class MockCoreProcess: CoreProcess {
        public struct StartCall: Equatable, Sendable {
            public let configuration: String
            public let ports: CorePorts

            public let requiresPrivilegedCore: Bool

            public init(configuration: String, ports: CorePorts, requiresPrivilegedCore: Bool = false) {
                self.requiresPrivilegedCore = requiresPrivilegedCore
                self.configuration = configuration
                self.ports = ports
            }
        }

        public typealias StartHandler =
            @Sendable (_ configuration: String, _ ports: CorePorts) async -> Result<any MihomoClient, CoreProcessError>
        public typealias StopHandler = @Sendable () async -> Void
        public typealias AllocatePortHandler = @Sendable (_ excluding: UInt16) async -> UInt16?

        private struct State: Sendable {
            var startCalls: [StartCall] = []
            var stopCount = 0
            var allocatedPorts: [UInt16] = []
            var nextAutoPort: UInt16 = 9090
            var startHandler: StartHandler?
            var stopHandler: StopHandler?
            var allocatePortHandler: AllocatePortHandler?
            var defaultClient: MockMihomoClient?
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(
            defaultClient: MockMihomoClient? = nil,
            startHandler: StartHandler? = nil,
            stopHandler: StopHandler? = nil,
            allocatePortHandler: AllocatePortHandler? = nil
        ) {
            self.state = OSAllocatedUnfairLock(
                initialState: State(
                    startHandler: startHandler,
                    stopHandler: stopHandler,
                    allocatePortHandler: allocatePortHandler,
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

        public var allocatePortHandler: AllocatePortHandler? {
            get { state.withLock { $0.allocatePortHandler } }
            set { state.withLock { $0.allocatePortHandler = newValue } }
        }

        public var allocatedPorts: [UInt16] {
            state.withLock { $0.allocatedPorts }
        }

        public func start(configuration: String, ports: CorePorts) async throws(CoreProcessError) -> any MihomoClient {
            try await start(configuration: configuration, ports: ports, requiresPrivilegedCore: false)
        }

        public func start(
            configuration: String, ports: CorePorts, requiresPrivilegedCore: Bool
        ) async throws(CoreProcessError) -> any MihomoClient {
            let (handler, fixedClient) = state.withLock { state in
                state.startCalls.append(
                    StartCall(
                        configuration: configuration, ports: ports, requiresPrivilegedCore: requiresPrivilegedCore))
                return (state.startHandler, state.defaultClient)
            }
            if Task.isCancelled { throw .cancelled }
            if let handler {
                return try await handler(configuration, ports).get()
            }
            if let fixedClient {
                return fixedClient
            }
            return MockMihomoClient(configs: Self.configs(for: configuration, ports: ports))
        }

        package static func configs(for configuration: String, ports: CorePorts) -> CoreConfigs {
            let mode = Self.extractMode(from: configuration) ?? "rule"
            let tunEnabled = Self.extractTUNEnabled(from: configuration)
            return CoreConfigs(
                mixedPort: Int(ports.mixed),
                mode: mode,
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: tunEnabled, device: tunEnabled ? "utun7" : "", ipv4Addresses: ["198.18.0.1/30"])
            )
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

        public func allocateAvailablePort(excluding excludedPort: UInt16) async -> UInt16? {
            let customHandler = state.withLock { $0.allocatePortHandler }
            if let customHandler {
                let port = await customHandler(excludedPort)
                if let port {
                    state.withLock { $0.allocatedPorts.append(port) }
                }
                return port
            }
            return state.withLock { state in
                var candidate = state.nextAutoPort
                if candidate == excludedPort || candidate == 0 {
                    candidate = candidate == UInt16.max ? 9090 : candidate + 1
                }
                state.nextAutoPort = candidate == UInt16.max ? 9090 : candidate + 1
                state.allocatedPorts.append(candidate)
                return candidate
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

        private static func extractTUNEnabled(from configuration: String) -> Bool {
            let lines = configuration.split(whereSeparator: \.isNewline)
            var inTUNBlock = false
            for rawLine in lines {
                let line = String(rawLine)
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                let isIndented = line.first?.isWhitespace == true
                if !isIndented {
                    inTUNBlock = false
                    if trimmed.lowercased().hasPrefix("tun:") {
                        let rest = trimmed.dropFirst("tun:".count).trimmingCharacters(in: .whitespaces)
                        if rest.isEmpty {
                            inTUNBlock = true
                        } else if rest.hasPrefix("{") && rest.hasSuffix("}") {
                            let inner = rest.dropFirst().dropLast()
                            for entry in inner.split(separator: ",") {
                                let pair = entry.split(separator: ":", maxSplits: 1)
                                guard pair.count == 2 else { continue }
                                let key = pair[0].trimmingCharacters(in: .whitespaces)
                                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                                    .lowercased()
                                let val = pair[1].trimmingCharacters(in: .whitespaces)
                                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                                    .lowercased()
                                if key == "enable" {
                                    return val == "true"
                                }
                            }
                        }
                    }
                    continue
                }
                if inTUNBlock, trimmed.lowercased().hasPrefix("enable:") {
                    let val = trimmed.dropFirst("enable:".count)
                        .trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                        .lowercased()
                    return val == "true"
                }
            }
            return false
        }
    }
#endif
