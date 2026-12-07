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

    /// Minimal controllable `MihomoClient` double for unit tests and SwiftUI previews.
    public final class MockMihomoClient: MihomoClient {
        public typealias VersionHandler = @Sendable () async -> Result<CoreVersion, MihomoError>
        public typealias ConfigsHandler = @Sendable () async -> Result<CoreConfigs, MihomoError>

        private struct State: Sendable {
            var version: CoreVersion
            var versionHandler: VersionHandler?
            var configs: CoreConfigs
            var configsHandler: ConfigsHandler?
            var configsCallCount = 0
            var loadedConfigurations: [String] = []
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(
            version: CoreVersion = CoreVersion(version: "v1.19.34", meta: true),
            configs: CoreConfigs = CoreConfigs(
                mixedPort: 7890,
                mode: "rule",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            ),
            configsHandler: ConfigsHandler? = nil,
            versionHandler: VersionHandler? = nil
        ) {
            self.state = OSAllocatedUnfairLock(
                initialState: State(
                    version: version,
                    versionHandler: versionHandler,
                    configs: configs,
                    configsHandler: configsHandler
                ))
        }

        public var configsCallCount: Int {
            state.withLock { $0.configsCallCount }
        }

        public var loadedConfigurations: [String] {
            state.withLock { $0.loadedConfigurations }
        }

        public var versionHandler: VersionHandler? {
            get { state.withLock { $0.versionHandler } }
            set { state.withLock { $0.versionHandler = newValue } }
        }

        public var configsResult: CoreConfigs {
            get { state.withLock { $0.configs } }
            set { state.withLock { $0.configs = newValue } }
        }

        public var configsHandler: ConfigsHandler? {
            get { state.withLock { $0.configsHandler } }
            set { state.withLock { $0.configsHandler = newValue } }
        }

        public func version() async throws(MihomoError) -> CoreVersion {
            if Task.isCancelled { throw .cancelled }
            let (handler, fallback) = state.withLock { ($0.versionHandler, $0.version) }
            if let handler {
                return try await handler().get()
            }
            return fallback
        }

        public func select(_ proxy: String, in group: String) async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
        }

        public func configs() async throws(MihomoError) -> CoreConfigs {
            if Task.isCancelled { throw .cancelled }
            let (handler, fallback) = state.withLock { state in
                state.configsCallCount += 1
                return (state.configsHandler, state.configs)
            }
            if let handler {
                return try await handler().get()
            }
            return fallback
        }

        public func proxies() async throws(MihomoError) -> ProxySnapshot {
            if Task.isCancelled { throw .cancelled }
            return ProxySnapshot(proxies: [:])
        }

        public func proxy(named name: String) async throws(MihomoError) -> ProxyNode {
            if Task.isCancelled { throw .cancelled }
            throw .rejected(status: 404, message: "Resource not found")
        }

        public func rules() async throws(MihomoError) -> RuleList {
            if Task.isCancelled { throw .cancelled }
            return RuleList(rules: [])
        }

        public func connections() async throws(MihomoError) -> ConnectionSnapshot {
            if Task.isCancelled { throw .cancelled }
            return ConnectionSnapshot(downloadTotal: 0, uploadTotal: 0, memory: 0, connections: [])
        }

        public func proxyProviders() async throws(MihomoError) -> ProxyProviderList {
            if Task.isCancelled { throw .cancelled }
            return ProxyProviderList(providers: [:])
        }

        public func ruleProviders() async throws(MihomoError) -> RuleProviderList {
            if Task.isCancelled { throw .cancelled }
            return RuleProviderList(providers: [:])
        }

        public func delay(of proxy: String, url: String, timeout: Duration) async throws(MihomoError) -> ProxyDelay {
            if Task.isCancelled { throw .cancelled }
            return ProxyDelay(delay: 0)
        }

        public func groupDelay(
            of group: String, url: String, timeout: Duration
        ) async throws(MihomoError) -> GroupDelays {
            if Task.isCancelled { throw .cancelled }
            return [:]
        }

        public func loadConfiguration(_ yaml: String, timeout: Duration) async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            state.withLock { $0.loadedConfigurations.append(yaml) }
        }

        public func closeAllConnections() async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
        }
    }
#endif
