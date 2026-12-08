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

        public typealias RegisterHandler = @Sendable () async -> Result<Void, HelperClientError>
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

        private struct State: Sendable {
            var status: HelperRegistrationStatus
            var registerCount = 0
            var pingCount = 0
            var startCoreCalls: [StartCoreCall] = []
            var stopCoreCount = 0
            var registerHandler: RegisterHandler?
            var pingHandler: PingHandler?
            var startCoreHandler: StartCoreHandler?
            var stopCoreHandler: StopCoreHandler?
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(
            status: HelperRegistrationStatus = .enabled,
            registerHandler: RegisterHandler? = nil,
            pingHandler: PingHandler? = nil,
            startCoreHandler: StartCoreHandler? = nil,
            stopCoreHandler: StopCoreHandler? = nil
        ) {
            self.state = OSAllocatedUnfairLock(
                initialState: State(
                    status: status,
                    registerHandler: registerHandler,
                    pingHandler: pingHandler,
                    startCoreHandler: startCoreHandler,
                    stopCoreHandler: stopCoreHandler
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

        public var pingCount: Int {
            state.withLock { $0.pingCount }
        }

        public var startCoreCalls: [StartCoreCall] {
            state.withLock { $0.startCoreCalls }
        }

        public var stopCoreCount: Int {
            state.withLock { $0.stopCoreCount }
        }

        public var registerHandler: RegisterHandler? {
            get { state.withLock { $0.registerHandler } }
            set { state.withLock { $0.registerHandler = newValue } }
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
    }
#endif
