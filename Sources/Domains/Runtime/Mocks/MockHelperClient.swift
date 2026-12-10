#if DEBUG
    import Foundation
    import os

    /// Controllable in-memory `HelperClient` double for unit tests and SwiftUI previews.
    public final class MockHelperClient: HelperClient {
        public struct StartCoreCall: Equatable, Sendable {
            public let binaryPath: String
            public let binarySHA256: String
            public let configData: Data
            public let ports: CorePorts
            public let secret: String

            public init(
                binaryPath: String,
                binarySHA256: String,
                configData: Data,
                ports: CorePorts,
                secret: String
            ) {
                self.binaryPath = binaryPath
                self.binarySHA256 = binarySHA256
                self.configData = configData
                self.ports = ports
                self.secret = secret
            }
        }

        public struct SetSystemProxyCall: Equatable, Sendable {
            public let host: String
            public let mixedPort: UInt16
            public let bypassDomains: [String]

            public init(host: String, mixedPort: UInt16, bypassDomains: [String]) {
                self.host = host
                self.mixedPort = mixedPort
                self.bypassDomains = bypassDomains
            }
        }

        public typealias RegisterHandler = @Sendable () async -> Result<Void, HelperClientError>
        public typealias UnregisterHandler = @Sendable () async -> Result<Void, HelperClientError>
        public typealias PingHandler = @Sendable () async -> Result<HelperPingInfo, HelperClientError>
        public typealias StartCoreHandler =
            @Sendable (
                _ binaryPath: String,
                _ binarySHA256: String,
                _ configData: Data,
                _ ports: CorePorts,
                _ secret: String
            ) async -> Result<HelperStartCoreInfo, HelperClientError>
        public typealias StopCoreHandler = @Sendable () async -> Result<Void, HelperClientError>
        public typealias SetSystemProxyHandler =
            @Sendable (
                _ host: String,
                _ mixedPort: UInt16,
                _ bypassDomains: [String]
            ) async -> Result<Void, HelperClientError>
        public typealias RestoreSystemProxyHandler = @Sendable () async -> Result<Void, HelperClientError>
        public typealias PublishDNSHandler =
            @Sendable (_ serverAddresses: [String]) async -> Result<Void, HelperClientError>
        public typealias ClearDNSHandler = @Sendable () async -> Result<Void, HelperClientError>
        public typealias OpenLoginItemsSettingsHandler = @Sendable () async -> Void

        private struct State: Sendable {
            var status: HelperRegistrationStatus
            var registerCount = 0
            var unregisterCount = 0
            var pingCount = 0
            var startCoreCalls: [StartCoreCall] = []
            var stopCoreCount = 0
            var setSystemProxyCalls: [SetSystemProxyCall] = []
            var restoreSystemProxyCount = 0
            var publishDNSCalls: [[String]] = []
            var clearDNSCount = 0
            var openLoginItemsSettingsCount = 0
            var registerHandler: RegisterHandler?
            var unregisterHandler: UnregisterHandler?
            var pingHandler: PingHandler?
            var startCoreHandler: StartCoreHandler?
            var stopCoreHandler: StopCoreHandler?
            var setSystemProxyHandler: SetSystemProxyHandler?
            var restoreSystemProxyHandler: RestoreSystemProxyHandler?
            var publishDNSHandler: PublishDNSHandler?
            var clearDNSHandler: ClearDNSHandler?
            var openLoginItemsSettingsHandler: OpenLoginItemsSettingsHandler?
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(
            status: HelperRegistrationStatus = .enabled,
            registerHandler: RegisterHandler? = nil,
            unregisterHandler: UnregisterHandler? = nil,
            pingHandler: PingHandler? = nil,
            startCoreHandler: StartCoreHandler? = nil,
            stopCoreHandler: StopCoreHandler? = nil,
            setSystemProxyHandler: SetSystemProxyHandler? = nil,
            restoreSystemProxyHandler: RestoreSystemProxyHandler? = nil,
            publishDNSHandler: PublishDNSHandler? = nil,
            clearDNSHandler: ClearDNSHandler? = nil,
            openLoginItemsSettingsHandler: OpenLoginItemsSettingsHandler? = nil
        ) {
            self.state = OSAllocatedUnfairLock(
                initialState: State(
                    status: status,
                    registerHandler: registerHandler,
                    unregisterHandler: unregisterHandler,
                    pingHandler: pingHandler,
                    startCoreHandler: startCoreHandler,
                    stopCoreHandler: stopCoreHandler,
                    setSystemProxyHandler: setSystemProxyHandler,
                    restoreSystemProxyHandler: restoreSystemProxyHandler,
                    publishDNSHandler: publishDNSHandler,
                    clearDNSHandler: clearDNSHandler,
                    openLoginItemsSettingsHandler: openLoginItemsSettingsHandler
                )
            )
        }

        public var status: HelperRegistrationStatus {
            get { state.withLock { $0.status } }
            set { state.withLock { $0.status = newValue } }
        }

        public var registerCount: Int {
            state.withLock { $0.registerCount }
        }

        public var unregisterCount: Int {
            state.withLock { $0.unregisterCount }
        }

        public var pingCount: Int {
            state.withLock { $0.pingCount }
        }

        public var startCoreCalls: [StartCoreCall] {
            state.withLock { $0.startCoreCalls }
        }

        public var stopCoreCount: Int {
            state.withLock { $0.stopCoreCount }
        }

        public var setSystemProxyCalls: [SetSystemProxyCall] {
            state.withLock { $0.setSystemProxyCalls }
        }

        public var restoreSystemProxyCount: Int {
            state.withLock { $0.restoreSystemProxyCount }
        }

        public var publishDNSCalls: [[String]] {
            state.withLock { $0.publishDNSCalls }
        }

        public var clearDNSCount: Int {
            state.withLock { $0.clearDNSCount }
        }

        public var openLoginItemsSettingsCount: Int {
            state.withLock { $0.openLoginItemsSettingsCount }
        }

        public var registerHandler: RegisterHandler? {
            get { state.withLock { $0.registerHandler } }
            set { state.withLock { $0.registerHandler = newValue } }
        }

        public var unregisterHandler: UnregisterHandler? {
            get { state.withLock { $0.unregisterHandler } }
            set { state.withLock { $0.unregisterHandler = newValue } }
        }

        public var pingHandler: PingHandler? {
            get { state.withLock { $0.pingHandler } }
            set { state.withLock { $0.pingHandler = newValue } }
        }

        public var startCoreHandler: StartCoreHandler? {
            get { state.withLock { $0.startCoreHandler } }
            set { state.withLock { $0.startCoreHandler = newValue } }
        }

        public var stopCoreHandler: StopCoreHandler? {
            get { state.withLock { $0.stopCoreHandler } }
            set { state.withLock { $0.stopCoreHandler = newValue } }
        }

        public var setSystemProxyHandler: SetSystemProxyHandler? {
            get { state.withLock { $0.setSystemProxyHandler } }
            set { state.withLock { $0.setSystemProxyHandler = newValue } }
        }

        public var restoreSystemProxyHandler: RestoreSystemProxyHandler? {
            get { state.withLock { $0.restoreSystemProxyHandler } }
            set { state.withLock { $0.restoreSystemProxyHandler = newValue } }
        }

        public var publishDNSHandler: PublishDNSHandler? {
            get { state.withLock { $0.publishDNSHandler } }
            set { state.withLock { $0.publishDNSHandler = newValue } }
        }

        public var clearDNSHandler: ClearDNSHandler? {
            get { state.withLock { $0.clearDNSHandler } }
            set { state.withLock { $0.clearDNSHandler = newValue } }
        }

        public var openLoginItemsSettingsHandler: OpenLoginItemsSettingsHandler? {
            get { state.withLock { $0.openLoginItemsSettingsHandler } }
            set { state.withLock { $0.openLoginItemsSettingsHandler = newValue } }
        }

        public func registrationStatus() async -> HelperRegistrationStatus {
            state.withLock { $0.status }
        }

        public func register() async throws(HelperClientError) {
            let handler = state.withLock { current -> RegisterHandler? in
                current.registerCount += 1
                return current.registerHandler
            }
            if let handler {
                try await handler().get()
            } else {
                state.withLock { $0.status = .enabled }
            }
        }

        public func unregister() async throws(HelperClientError) {
            let handler = state.withLock { current -> UnregisterHandler? in
                current.unregisterCount += 1
                return current.unregisterHandler
            }
            if let handler {
                try await handler().get()
            } else {
                state.withLock { $0.status = .notRegistered }
            }
        }

        public func ping() async throws(HelperClientError) -> HelperPingInfo {
            let handler = state.withLock { current -> PingHandler? in
                current.pingCount += 1
                return current.pingHandler
            }
            if let handler {
                return try await handler().get()
            }
            return HelperPingInfo(
                protocolVersion: 1,
                helperPID: 4242,
                bundleIdentifier: "io.github.jojojotarou.mew",
                hostAppBundlePath: "/Applications/Mew.app"
            )
        }

        public func startCore(
            binaryPath: String,
            binarySHA256: String,
            configData: Data,
            ports: CorePorts,
            secret: String
        ) async throws(HelperClientError) -> HelperStartCoreInfo {
            let handler = state.withLock { current -> StartCoreHandler? in
                current.startCoreCalls.append(
                    StartCoreCall(
                        binaryPath: binaryPath,
                        binarySHA256: binarySHA256,
                        configData: configData,
                        ports: ports,
                        secret: secret
                    )
                )
                return current.startCoreHandler
            }
            if let handler {
                return try await handler(binaryPath, binarySHA256, configData, ports, secret).get()
            }
            return HelperStartCoreInfo(pid: 9001, forwardingMarkerPath: nil)
        }

        public func stopCore() async throws(HelperClientError) {
            let handler = state.withLock { current -> StopCoreHandler? in
                current.stopCoreCount += 1
                return current.stopCoreHandler
            }
            if let handler {
                try await handler().get()
            }
        }

        public func setSystemProxy(
            host: String,
            mixedPort: UInt16,
            bypassDomains: [String]
        ) async throws(HelperClientError) {
            let handler = state.withLock { current -> SetSystemProxyHandler? in
                current.setSystemProxyCalls.append(
                    SetSystemProxyCall(host: host, mixedPort: mixedPort, bypassDomains: bypassDomains)
                )
                return current.setSystemProxyHandler
            }
            if let handler {
                try await handler(host, mixedPort, bypassDomains).get()
            }
        }

        public func restoreSystemProxy() async throws(HelperClientError) {
            let handler = state.withLock { current -> RestoreSystemProxyHandler? in
                current.restoreSystemProxyCount += 1
                return current.restoreSystemProxyHandler
            }
            if let handler {
                try await handler().get()
            }
        }

        public func publishDNS(serverAddresses: [String]) async throws(HelperClientError) {
            let handler = state.withLock { current -> PublishDNSHandler? in
                current.publishDNSCalls.append(serverAddresses)
                return current.publishDNSHandler
            }
            if let handler {
                try await handler(serverAddresses).get()
            }
        }

        public func clearDNS() async throws(HelperClientError) {
            let handler = state.withLock { current -> ClearDNSHandler? in
                current.clearDNSCount += 1
                return current.clearDNSHandler
            }
            if let handler {
                try await handler().get()
            }
        }

        public func openLoginItemsSettings() async {
            let handler = state.withLock { current -> OpenLoginItemsSettingsHandler? in
                current.openLoginItemsSettingsCount += 1
                return current.openLoginItemsSettingsHandler
            }
            if let handler {
                await handler()
            }
        }
    }
#endif
