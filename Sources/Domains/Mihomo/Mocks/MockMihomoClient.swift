#if DEBUG
    import Foundation
    import os

    /// Controllable in-memory `MihomoClient` double for unit tests and SwiftUI previews.
    public final class MockMihomoClient: MihomoClient {
        public struct SelectCall: Equatable, Sendable {
            public let proxy: String
            public let group: String

            public init(proxy: String, group: String) {
                self.proxy = proxy
                self.group = group
            }
        }

        public struct DelayCall: Equatable, Sendable {
            public let proxy: String
            public let url: String
            public let timeout: Duration

            public init(proxy: String, url: String, timeout: Duration) {
                self.proxy = proxy
                self.url = url
                self.timeout = timeout
            }
        }

        public struct GroupDelayCall: Equatable, Sendable {
            public let group: String
            public let url: String
            public let timeout: Duration

            public init(group: String, url: String, timeout: Duration) {
                self.group = group
                self.url = url
                self.timeout = timeout
            }
        }

        public typealias VersionHandler = @Sendable () async -> Result<CoreVersion, MihomoError>
        public typealias ConfigsHandler = @Sendable () async -> Result<CoreConfigs, MihomoError>
        public typealias SetModeHandler = @Sendable (_ mode: String) async -> Result<Void, MihomoError>
        public typealias ProxiesHandler = @Sendable () async -> Result<ProxySnapshot, MihomoError>
        public typealias SelectHandler =
            @Sendable (_ proxy: String, _ group: String) async -> Result<Void, MihomoError>
        public typealias UnpinHandler =
            @Sendable (_ group: String) async -> Result<Void, MihomoError>
        public typealias DelayHandler =
            @Sendable (_ proxy: String, _ url: String, _ timeout: Duration) async -> Result<ProxyDelay, MihomoError>
        public typealias GroupDelayHandler =
            @Sendable (_ group: String, _ url: String, _ timeout: Duration) async -> Result<GroupDelays, MihomoError>

        private struct State: Sendable {
            var version: CoreVersion
            var versionHandler: VersionHandler?
            var configs: CoreConfigs
            var configsHandler: ConfigsHandler?
            var configsCallCount = 0
            var setModeHandler: SetModeHandler?
            var setModeCalls: [String] = []
            var proxies: ProxySnapshot
            var proxiesHandler: ProxiesHandler?
            var proxiesCallCount = 0
            var selectHandler: SelectHandler?
            var selectCalls: [SelectCall] = []
            var unpinHandler: UnpinHandler?
            var unpinCalls: [String] = []
            var delayResult: ProxyDelay
            var delayHandler: DelayHandler?
            var delayCalls: [DelayCall] = []
            var groupDelayResult: GroupDelays
            var groupDelayHandler: GroupDelayHandler?
            var groupDelayCalls: [GroupDelayCall] = []
            var loadedConfigurations: [String] = []
            var closeAllConnectionsCallCount = 0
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
            proxies: ProxySnapshot = ProxySnapshot(proxies: [:]),
            delayResult: ProxyDelay = ProxyDelay(delay: 0),
            groupDelayResult: GroupDelays = [:],
            configsHandler: ConfigsHandler? = nil,
            setModeHandler: SetModeHandler? = nil,
            versionHandler: VersionHandler? = nil,
            proxiesHandler: ProxiesHandler? = nil,
            selectHandler: SelectHandler? = nil,
            unpinHandler: UnpinHandler? = nil,
            delayHandler: DelayHandler? = nil,
            groupDelayHandler: GroupDelayHandler? = nil
        ) {
            self.state = OSAllocatedUnfairLock(
                initialState: State(
                    version: version,
                    versionHandler: versionHandler,
                    configs: configs,
                    configsHandler: configsHandler,
                    setModeHandler: setModeHandler,
                    proxies: proxies,
                    proxiesHandler: proxiesHandler,
                    selectHandler: selectHandler,
                    unpinHandler: unpinHandler,
                    delayResult: delayResult,
                    delayHandler: delayHandler,
                    groupDelayResult: groupDelayResult,
                    groupDelayHandler: groupDelayHandler
                ))
        }

        public var configsCallCount: Int {
            state.withLock { $0.configsCallCount }
        }

        public var setModeCalls: [String] {
            state.withLock { $0.setModeCalls }
        }

        public var proxiesCallCount: Int {
            state.withLock { $0.proxiesCallCount }
        }

        public var selectCalls: [SelectCall] {
            state.withLock { $0.selectCalls }
        }

        public var unpinCalls: [String] {
            state.withLock { $0.unpinCalls }
        }

        public var delayCalls: [DelayCall] {
            state.withLock { $0.delayCalls }
        }

        public var groupDelayCalls: [GroupDelayCall] {
            state.withLock { $0.groupDelayCalls }
        }

        public var loadedConfigurations: [String] {
            state.withLock { $0.loadedConfigurations }
        }

        public var closeAllConnectionsCallCount: Int {
            state.withLock { $0.closeAllConnectionsCallCount }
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

        public var setModeHandler: SetModeHandler? {
            get { state.withLock { $0.setModeHandler } }
            set { state.withLock { $0.setModeHandler = newValue } }
        }

        public var proxiesResult: ProxySnapshot {
            get { state.withLock { $0.proxies } }
            set { state.withLock { $0.proxies = newValue } }
        }

        public var proxiesHandler: ProxiesHandler? {
            get { state.withLock { $0.proxiesHandler } }
            set { state.withLock { $0.proxiesHandler = newValue } }
        }

        public var selectHandler: SelectHandler? {
            get { state.withLock { $0.selectHandler } }
            set { state.withLock { $0.selectHandler = newValue } }
        }

        public var unpinHandler: UnpinHandler? {
            get { state.withLock { $0.unpinHandler } }
            set { state.withLock { $0.unpinHandler = newValue } }
        }

        public var delayResult: ProxyDelay {
            get { state.withLock { $0.delayResult } }
            set { state.withLock { $0.delayResult = newValue } }
        }

        public var delayHandler: DelayHandler? {
            get { state.withLock { $0.delayHandler } }
            set { state.withLock { $0.delayHandler = newValue } }
        }

        public var groupDelayResult: GroupDelays {
            get { state.withLock { $0.groupDelayResult } }
            set { state.withLock { $0.groupDelayResult = newValue } }
        }

        public var groupDelayHandler: GroupDelayHandler? {
            get { state.withLock { $0.groupDelayHandler } }
            set { state.withLock { $0.groupDelayHandler = newValue } }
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
            let handler = state.withLock { state in
                state.selectCalls.append(SelectCall(proxy: proxy, group: group))
                return state.selectHandler
            }
            if let handler {
                try await handler(proxy, group).get()
            }
        }

        public func unpin(group: String) async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            let handler = state.withLock { state in
                state.unpinCalls.append(group)
                return state.unpinHandler
            }
            if let handler {
                try await handler(group).get()
            }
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

        public func setMode(_ mode: String) async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            let handler = state.withLock { state in
                state.setModeCalls.append(mode)
                return state.setModeHandler
            }
            if let handler {
                try await handler(mode).get()
            }
            state.withLock { state in
                state.configs = CoreConfigs(
                    mixedPort: state.configs.mixedPort,
                    mode: mode,
                    logLevel: state.configs.logLevel,
                    allowLan: state.configs.allowLan,
                    bindAddress: state.configs.bindAddress,
                    tun: state.configs.tun
                )
            }
        }

        public func proxies() async throws(MihomoError) -> ProxySnapshot {
            if Task.isCancelled { throw .cancelled }
            let (handler, fallback) = state.withLock { state in
                state.proxiesCallCount += 1
                return (state.proxiesHandler, state.proxies)
            }
            if let handler {
                return try await handler().get()
            }
            return fallback
        }

        public func proxy(named name: String) async throws(MihomoError) -> ProxyNode {
            if Task.isCancelled { throw .cancelled }
            if let node = state.withLock({ $0.proxies.proxies[name] }) {
                return node
            }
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
            let (handler, fallback) = state.withLock { state in
                state.delayCalls.append(DelayCall(proxy: proxy, url: url, timeout: timeout))
                return (state.delayHandler, state.delayResult)
            }
            if let handler {
                return try await handler(proxy, url, timeout).get()
            }
            return fallback
        }

        public func groupDelay(
            of group: String, url: String, timeout: Duration
        ) async throws(MihomoError) -> GroupDelays {
            if Task.isCancelled { throw .cancelled }
            let (handler, fallback) = state.withLock { state in
                state.groupDelayCalls.append(GroupDelayCall(group: group, url: url, timeout: timeout))
                return (state.groupDelayHandler, state.groupDelayResult)
            }
            if let handler {
                return try await handler(group, url, timeout).get()
            }
            return fallback
        }

        public func loadConfiguration(_ yaml: String, timeout: Duration) async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            state.withLock { $0.loadedConfigurations.append(yaml) }
        }

        public func closeAllConnections() async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            state.withLock { $0.closeAllConnectionsCallCount += 1 }
        }
    }
#endif
