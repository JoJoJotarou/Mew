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
        public typealias ProxyProvidersHandler = @Sendable () async -> Result<ProxyProviderList, MihomoError>
        public typealias RuleProvidersHandler = @Sendable () async -> Result<RuleProviderList, MihomoError>
        public typealias ActionHandler = @Sendable () async -> Result<Void, MihomoError>
        public typealias NamedActionHandler = @Sendable (_ name: String) async -> Result<Void, MihomoError>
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
            var tunHandler: (@Sendable (Bool) -> Result<Void, MihomoError>)?
            var setModeHandler: SetModeHandler?
            var setModeCalls: [String] = []
            var proxies: ProxySnapshot
            var proxiesHandler: ProxiesHandler?
            var proxiesCallCount = 0
            var proxyProviders: ProxyProviderList
            var proxyProvidersHandler: ProxyProvidersHandler?
            var proxyProvidersCallCount = 0
            var ruleProviders: RuleProviderList
            var ruleProvidersHandler: RuleProvidersHandler?
            var ruleProvidersCallCount = 0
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
            var closeAllConnectionsHandler: ActionHandler?
            var updateGeoDataCallCount = 0
            var updateGeoDataHandler: ActionHandler?
            var updateRuleProviderCalls: [String] = []
            var updateRuleProviderHandler: NamedActionHandler?
            var updateProxyProviderCalls: [String] = []
            var updateProxyProviderHandler: NamedActionHandler?
            var flushDNSCacheCallCount = 0
            var flushDNSCacheHandler: ActionHandler?
            var flushFakeIPCacheCallCount = 0
            var flushFakeIPCacheHandler: ActionHandler?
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
            proxyProviders: ProxyProviderList = ProxyProviderList(providers: [:]),
            ruleProviders: RuleProviderList = RuleProviderList(providers: [:]),
            delayResult: ProxyDelay = ProxyDelay(delay: 0),
            groupDelayResult: GroupDelays = [:],
            configsHandler: ConfigsHandler? = nil,
            setModeHandler: SetModeHandler? = nil,
            versionHandler: VersionHandler? = nil,
            proxiesHandler: ProxiesHandler? = nil,
            proxyProvidersHandler: ProxyProvidersHandler? = nil,
            ruleProvidersHandler: RuleProvidersHandler? = nil,
            selectHandler: SelectHandler? = nil,
            unpinHandler: UnpinHandler? = nil,
            delayHandler: DelayHandler? = nil,
            groupDelayHandler: GroupDelayHandler? = nil,
            closeAllConnectionsHandler: ActionHandler? = nil,
            updateGeoDataHandler: ActionHandler? = nil,
            updateRuleProviderHandler: NamedActionHandler? = nil,
            updateProxyProviderHandler: NamedActionHandler? = nil,
            flushDNSCacheHandler: ActionHandler? = nil,
            flushFakeIPCacheHandler: ActionHandler? = nil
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
                    proxyProviders: proxyProviders,
                    proxyProvidersHandler: proxyProvidersHandler,
                    ruleProviders: ruleProviders,
                    ruleProvidersHandler: ruleProvidersHandler,
                    selectHandler: selectHandler,
                    unpinHandler: unpinHandler,
                    delayResult: delayResult,
                    delayHandler: delayHandler,
                    groupDelayResult: groupDelayResult,
                    groupDelayHandler: groupDelayHandler,
                    closeAllConnectionsHandler: closeAllConnectionsHandler,
                    updateGeoDataHandler: updateGeoDataHandler,
                    updateRuleProviderHandler: updateRuleProviderHandler,
                    updateProxyProviderHandler: updateProxyProviderHandler,
                    flushDNSCacheHandler: flushDNSCacheHandler,
                    flushFakeIPCacheHandler: flushFakeIPCacheHandler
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

        public var proxyProvidersCallCount: Int {
            state.withLock { $0.proxyProvidersCallCount }
        }

        public var ruleProvidersCallCount: Int {
            state.withLock { $0.ruleProvidersCallCount }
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

        public var updateGeoDataCallCount: Int {
            state.withLock { $0.updateGeoDataCallCount }
        }

        public var updateRuleProviderCalls: [String] {
            state.withLock { $0.updateRuleProviderCalls }
        }

        public var updateProxyProviderCalls: [String] {
            state.withLock { $0.updateProxyProviderCalls }
        }

        public var flushDNSCacheCallCount: Int {
            state.withLock { $0.flushDNSCacheCallCount }
        }

        public var flushFakeIPCacheCallCount: Int {
            state.withLock { $0.flushFakeIPCacheCallCount }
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

        public var proxyProvidersHandler: ProxyProvidersHandler? {
            get { state.withLock { $0.proxyProvidersHandler } }
            set { state.withLock { $0.proxyProvidersHandler = newValue } }
        }

        public var ruleProvidersHandler: RuleProvidersHandler? {
            get { state.withLock { $0.ruleProvidersHandler } }
            set { state.withLock { $0.ruleProvidersHandler = newValue } }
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

        public var closeAllConnectionsHandler: ActionHandler? {
            get { state.withLock { $0.closeAllConnectionsHandler } }
            set { state.withLock { $0.closeAllConnectionsHandler = newValue } }
        }

        public var updateGeoDataHandler: ActionHandler? {
            get { state.withLock { $0.updateGeoDataHandler } }
            set { state.withLock { $0.updateGeoDataHandler = newValue } }
        }

        public var updateRuleProviderHandler: NamedActionHandler? {
            get { state.withLock { $0.updateRuleProviderHandler } }
            set { state.withLock { $0.updateRuleProviderHandler = newValue } }
        }

        public var updateProxyProviderHandler: NamedActionHandler? {
            get { state.withLock { $0.updateProxyProviderHandler } }
            set { state.withLock { $0.updateProxyProviderHandler = newValue } }
        }

        public var flushDNSCacheHandler: ActionHandler? {
            get { state.withLock { $0.flushDNSCacheHandler } }
            set { state.withLock { $0.flushDNSCacheHandler = newValue } }
        }

        public var flushFakeIPCacheHandler: ActionHandler? {
            get { state.withLock { $0.flushFakeIPCacheHandler } }
            set { state.withLock { $0.flushFakeIPCacheHandler = newValue } }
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

        public var tunHandler: (@Sendable (Bool) -> Result<Void, MihomoError>)? {
            get { state.withLock { $0.tunHandler } }
            set { state.withLock { $0.tunHandler = newValue } }
        }

        public func setTUNEnabled(_ enabled: Bool) async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            if let handler = tunHandler { try handler(enabled).get() }
            state.withLock { state in
                let configs = state.configs
                state.configs = CoreConfigs(
                    mixedPort: configs.mixedPort, mode: configs.mode, logLevel: configs.logLevel,
                    allowLan: configs.allowLan, bindAddress: configs.bindAddress,
                    tun: .init(enable: enabled, device: enabled ? "utun7" : "", ipv4Addresses: ["198.18.0.1/30"])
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
            let (handler, fallback) = state.withLock { state in
                state.proxyProvidersCallCount += 1
                return (state.proxyProvidersHandler, state.proxyProviders)
            }
            if let handler {
                return try await handler().get()
            }
            return fallback
        }

        public func ruleProviders() async throws(MihomoError) -> RuleProviderList {
            if Task.isCancelled { throw .cancelled }
            let (handler, fallback) = state.withLock { state in
                state.ruleProvidersCallCount += 1
                return (state.ruleProvidersHandler, state.ruleProviders)
            }
            if let handler {
                return try await handler().get()
            }
            return fallback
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
            let handler = state.withLock { state in
                state.closeAllConnectionsCallCount += 1
                return state.closeAllConnectionsHandler
            }
            if let handler {
                try await handler().get()
            }
        }

        public func updateGeoData() async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            let handler = state.withLock { state in
                state.updateGeoDataCallCount += 1
                return state.updateGeoDataHandler
            }
            if let handler {
                try await handler().get()
            }
        }

        public func updateRuleProvider(named name: String) async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            let handler = state.withLock { state in
                state.updateRuleProviderCalls.append(name)
                return state.updateRuleProviderHandler
            }
            if let handler {
                try await handler(name).get()
            }
        }

        public func updateProxyProvider(named name: String) async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            let handler = state.withLock { state in
                state.updateProxyProviderCalls.append(name)
                return state.updateProxyProviderHandler
            }
            if let handler {
                try await handler(name).get()
            }
        }

        public func flushDNSCache() async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            let handler = state.withLock { state in
                state.flushDNSCacheCallCount += 1
                return state.flushDNSCacheHandler
            }
            if let handler {
                try await handler().get()
            }
        }

        public func flushFakeIPCache() async throws(MihomoError) {
            if Task.isCancelled { throw .cancelled }
            let handler = state.withLock { state in
                state.flushFakeIPCacheCallCount += 1
                return state.flushFakeIPCacheHandler
            }
            if let handler {
                try await handler().get()
            }
        }
    }
#endif
