import CryptoKit
import Darwin
import Dispatch
import Foundation
import Helper
import Mihomo
import Runtime
import RuntimeLive
import Testing
import os

private struct AllowAllXPCAuthorizer: ConnectionAuthorizing {
    func authorize(_ connection: NSXPCConnection) -> Result<Void, CallerRejection> {
        .success(())
    }
}

private final class FakeDaemonManager: DaemonServiceManaging {
    private struct State: Sendable {
        var status: HelperRegistrationStatus
        var registerError: (any Error)?
        var unregisterError: (any Error)?
        var registerCalls = 0
        var unregisterCalls = 0
        var openLoginItemsCalls = 0
    }

    private let state: OSAllocatedUnfairLock<State>

    init(
        status: HelperRegistrationStatus,
        registerError: (any Error)? = nil,
        unregisterError: (any Error)? = nil
    ) {
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                status: status,
                registerError: registerError,
                unregisterError: unregisterError
            )
        )
    }

    var status: HelperRegistrationStatus {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }

    var registerCalls: Int {
        state.withLock { $0.registerCalls }
    }

    var unregisterCalls: Int {
        state.withLock { $0.unregisterCalls }
    }

    var openLoginItemsCalls: Int {
        state.withLock { $0.openLoginItemsCalls }
    }

    func register() throws {
        let errorToThrow = state.withLock { current -> (any Error)? in
            current.registerCalls += 1
            return current.registerError
        }
        if let errorToThrow {
            throw errorToThrow
        }
        state.withLock { $0.status = .enabled }
    }

    func unregister() async throws {
        let errorToThrow = state.withLock { current -> (any Error)? in
            current.unregisterCalls += 1
            return current.unregisterError
        }
        if let errorToThrow {
            throw errorToThrow
        }
        state.withLock { $0.status = .notRegistered }
    }

    func openSystemSettingsLoginItems() {
        state.withLock { $0.openLoginItemsCalls += 1 }
    }
}

private final class IsolatedSystemProxyBackend: SystemProxyBackend {
    private let lock: OSAllocatedUnfairLock<[String: ServiceProxyState]>

    init(services: [String: ServiceProxyState] = ["wifi": ServiceProxyState()]) {
        self.lock = OSAllocatedUnfairLock(initialState: services)
    }

    func state(for serviceID: String) -> ServiceProxyState? {
        lock.withLock { $0[serviceID] }
    }

    func withLockedSession<T: Sendable>(
        _ body: @Sendable (any SystemProxySession) throws(SystemProxyBackendError) -> T
    ) throws(SystemProxyBackendError) -> T {
        try body(Session(lock: lock))
    }

    private final class Session: SystemProxySession {
        let lock: OSAllocatedUnfairLock<[String: ServiceProxyState]>
        var pending: [String: ServiceProxyState] = [:]

        init(lock: OSAllocatedUnfairLock<[String: ServiceProxyState]>) {
            self.lock = lock
        }

        func enabledServices() throws(SystemProxyBackendError) -> [SystemProxyServiceRecord] {
            lock.withLock { map in
                map.keys.sorted().compactMap { id in
                    map[id].map { SystemProxyServiceRecord(id: id, name: id, proxies: $0) }
                }
            }
        }

        func readProxies(serviceID: String) throws(SystemProxyBackendError) -> ServiceProxyState? {
            pending[serviceID] ?? lock.withLock { $0[serviceID] }
        }

        func writeProxies(serviceID: String, state: ServiceProxyState) throws(SystemProxyBackendError) {
            pending[serviceID] = state
        }

        func commitAndApply() throws(SystemProxyBackendError) {
            let writes = pending
            lock.withLock { map in
                for (id, value) in writes {
                    map[id] = value
                }
            }
        }
    }
}

private final class IsolatedDNSBackend: EphemeralDNSBackend {
    private let lock = OSAllocatedUnfairLock(initialState: [String: EphemeralDNSPayload]())

    var entries: [String: EphemeralDNSPayload] {
        lock.withLock { $0 }
    }

    func publishDNS(key: String, payload: EphemeralDNSPayload) throws(EphemeralDNSError) {
        lock.withLock { $0[key] = payload }
    }

    func clearDNS(key: String) throws(EphemeralDNSError) {
        lock.withLock { _ = $0.removeValue(forKey: key) }
    }
}

private enum FakeDaemonError: Error {
    case denied
}

@Suite(.timeLimit(.minutes(1)))
final class HelperCoreProcessTests {
    private let scratch: Scratch
    private let appBundle: URL
    private let helpersDir: URL
    private let coreBinary: URL
    private let coreSHA256: String

    init() throws {
        scratch = try Scratch()
        appBundle = scratch.url.appending(path: "Mew.app")
        helpersDir = appBundle.appending(path: "Contents/Helpers")
        try FileManager.default.createDirectory(at: helpersDir, withIntermediateDirectories: true)
        coreBinary = helpersDir.appending(path: "mihomo")
        let scriptData = Data("#!/bin/sh\ncat >/dev/null\nexec /bin/sleep 60\n".utf8)
        try scriptData.write(to: coreBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: coreBinary.path)
        coreSHA256 = SHA256.hash(data: scriptData).map { String(format: "%02x", $0) }.joined()
    }

    @Test(arguments: [HelperRegistrationStatus.enabled, .notRegistered, .requiresApproval, .notFound])
    func usesFallbackWithoutTouchingHelperWhenPrivilegedCoreIsNotRequired(_ status: HelperRegistrationStatus)
        async throws
    {
        let helper = MockHelperClient(status: status, pingHandler: { .failure(.connectionInterrupted) })
        let fallback = MockCoreProcess()
        let process = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            readyTimeout: .seconds(2),
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )

        let ports = CorePorts(mixed: 27889, controller: 29089)
        _ = try await process.start(configuration: "mixed-port: 27889\nmode: rule\n", ports: ports)

        #expect(helper.pingCount == 0)
        #expect(helper.startCoreCalls.isEmpty)
        #expect(fallback.startCalls.count == 1)
        #expect(await process.activeBackend == HelperCoreProcess.ActiveBackend.fallback)
        #expect(!process.isUsingHelperBackend)

        await process.stop()
        #expect(fallback.stopCount == 1)
        #expect(helper.stopCoreCount == 0)
        #expect(!process.isUsingHelperBackend)
    }

    @Test func usesHelperPathWhenPrivilegedCoreRequiredAndPingMatches() async throws {
        let helper = MockHelperClient(status: .enabled)
        let fallback = MockCoreProcess()
        let capturedSecret = OSAllocatedUnfairLock<String?>(initialState: nil)
        let capturedPort = OSAllocatedUnfairLock<UInt16?>(initialState: nil)

        let process = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            readyTimeout: .seconds(2),
            makeClient: { port, secret in
                capturedPort.withLock { $0 = port }
                capturedSecret.withLock { $0 = secret }
                return MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true))
            },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )

        let ports = CorePorts(mixed: 27890, controller: 29090)
        let yaml = "mixed-port: 27890\nmode: rule\n"
        let client = try await process.start(configuration: yaml, ports: ports, requiresPrivilegedCore: true)

        let version = try await client.version()
        #expect(version.version == "v1.19.34")
        #expect(helper.pingCount == 1)
        #expect(helper.startCoreCalls.count == 1)
        #expect(fallback.startCalls.isEmpty)
        #expect(await process.activeBackend == HelperCoreProcess.ActiveBackend.helper(pid: 9001))
        #expect(process.isUsingHelperBackend)

        let call = try #require(helper.startCoreCalls.first)
        #expect(call.binarySHA256 == coreSHA256)
        #expect(call.configData == Data(yaml.utf8))
        #expect(call.ports == ports)
        #expect(call.secret.count == 64)
        #expect(capturedSecret.withLock { $0 } == call.secret)
        #expect(capturedPort.withLock { $0 } == ports.controller)

        await process.stop()
        #expect(helper.stopCoreCount == 1)
        #expect(fallback.stopCount == 0)
        #expect(await process.activeBackend == HelperCoreProcess.ActiveBackend.none)
        #expect(!process.isUsingHelperBackend)
    }

    @Test func userCoreImplementationRejectsPrivilegedStartBeforeLaunching() async {
        let process = LiveCoreProcess(
            core: coreBinary,
            supervisor: scratch.url.appending(path: "missing-supervisor"),
            geoData: scratch.url.appending(path: "missing-geo"),
            version: "v1.19.34",
            home: scratch.url.appending(path: "unused-home"),
            makeClient: { _, _ in MockMihomoClient() }
        )

        await #expect(throws: CoreProcessError.helperUnavailable(.unavailable)) {
            try await process.start(
                configuration: "tun:\n  enable: true\n",
                ports: CorePorts(mixed: 27890, controller: 29090),
                requiresPrivilegedCore: true
            )
        }
        #expect(!FileManager.default.fileExists(atPath: scratch.url.appending(path: "unused-home").path))
    }

    @Test func rejectsPrivilegedStartWhenHelperPingHostBundleOrProtocolVersionMismatches() async throws {
        let wrongBundleHelper = MockHelperClient(
            status: .enabled,
            pingHandler: {
                .success(
                    HelperPingInfo(
                        protocolVersion: HelperIdentity.protocolVersion,
                        helperPID: 4242,
                        bundleIdentifier: HelperIdentity.appBundleIdentifier,
                        hostAppBundlePath: "/Other/Worktree/Mew.app"
                    )
                )
            }
        )
        let fallback1 = MockCoreProcess()
        let process1 = HelperCoreProcess(
            helperClient: wrongBundleHelper,
            fallback: fallback1,
            coreBinaryURL: coreBinary,
            expectedHostAppBundlePath: "/Applications/Mew.app",
            expectedVersion: "v1.19.34",
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )
        await #expect(
            throws: CoreProcessError.helperUnavailable(
                .invalidResponse("helper belongs to /Other/Worktree/Mew.app, expected /Applications/Mew.app"))
        ) {
            try await process1.start(
                configuration: "mode: rule\n",
                ports: CorePorts(mixed: 27888, controller: 29088),
                requiresPrivilegedCore: true
            )
        }
        #expect(wrongBundleHelper.pingCount == 1)
        #expect(wrongBundleHelper.startCoreCalls.isEmpty)
        #expect(fallback1.startCalls.isEmpty)
        #expect(await process1.activeBackend == .none)
        await process1.stop()

        let wrongVersionHelper = MockHelperClient(
            status: .enabled,
            pingHandler: {
                .success(
                    HelperPingInfo(
                        protocolVersion: HelperIdentity.protocolVersion + 1,
                        helperPID: 4242,
                        bundleIdentifier: HelperIdentity.appBundleIdentifier,
                        hostAppBundlePath: "/Applications/Mew.app"
                    )
                )
            }
        )
        let fallback2 = MockCoreProcess()
        let process2 = HelperCoreProcess(
            helperClient: wrongVersionHelper,
            fallback: fallback2,
            coreBinaryURL: coreBinary,
            expectedHostAppBundlePath: "/Applications/Mew.app",
            expectedVersion: "v1.19.34",
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )
        await #expect(
            throws: CoreProcessError.helperUnavailable(
                .invalidResponse(
                    "helper protocol version \(HelperIdentity.protocolVersion + 1), expected \(HelperIdentity.protocolVersion)"
                ))
        ) {
            try await process2.start(
                configuration: "mode: rule\n",
                ports: CorePorts(mixed: 27888, controller: 29088),
                requiresPrivilegedCore: true
            )
        }
        #expect(wrongVersionHelper.pingCount == 1)
        #expect(wrongVersionHelper.startCoreCalls.isEmpty)
        #expect(fallback2.startCalls.isEmpty)
        #expect(await process2.activeBackend == .none)
        await process2.stop()
    }

    @Test func callsBestEffortStopCoreWhenStartCoreThrows() async {
        let helper = MockHelperClient(
            status: .enabled,
            startCoreHandler: { _, _, _, _, _ in .failure(.connectionInterrupted) }
        )
        let fallback = MockCoreProcess()

        let process = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            readyTimeout: .seconds(2),
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )

        await #expect(throws: CoreProcessError.helperUnavailable(.connectionInterrupted)) {
            try await process.start(
                configuration: "mode: rule\n",
                ports: CorePorts(mixed: 27890, controller: 29090),
                requiresPrivilegedCore: true
            )
        }
        #expect(helper.startCoreCalls.count == 1)
        #expect(helper.stopCoreCount == 1)
        #expect(fallback.startCalls.isEmpty)
        #expect(await process.activeBackend == HelperCoreProcess.ActiveBackend.none)
    }

    @Test func readinessWaitsForForwardingMarkerWhenProvided() async throws {
        let markerURL = scratch.url.appending(path: "core.forwarding")
        let helper = MockHelperClient(
            status: .enabled,
            startCoreHandler: { _, _, _, _, _ in
                .success(HelperStartCoreInfo(pid: 9100, forwardingMarkerPath: markerURL.path))
            }
        )
        let fallback = MockCoreProcess()

        // 1. Fails with .notReady and cleans up if marker never appears.
        let missingMarkerProcess = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            readyTimeout: .milliseconds(150),
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )
        let missingError = await #expect(throws: CoreProcessError.self) {
            try await missingMarkerProcess.start(
                configuration: "mode: rule\n",
                ports: CorePorts(mixed: 27894, controller: 29094),
                requiresPrivilegedCore: true
            )
        }
        guard case .notReady(let reason, _) = missingError else {
            Issue.record(
                "Expected .notReady when forwarding marker is missing, got \(String(describing: missingError))")
            return
        }
        #expect(reason.contains("post-up"))
        #expect(helper.stopCoreCount == 1)
        #expect(await missingMarkerProcess.activeBackend == HelperCoreProcess.ActiveBackend.none)

        // 2. Waits across rounds until marker appears, then succeeds.
        let handshakeAttempts = OSAllocatedUnfairLock(initialState: 0)
        let delayedMarkerProcess = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            readyTimeout: .seconds(2),
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in
                let count = handshakeAttempts.withLock { current -> Int in
                    current += 1
                    return current
                }
                if count == 2 {
                    try? Data().write(to: markerURL)
                }
                return true
            },
            controllerPortReadyCheck: { _ in true }
        )
        _ = try await delayedMarkerProcess.start(
            configuration: "mode: rule\n",
            ports: CorePorts(mixed: 27894, controller: 29094),
            requiresPrivilegedCore: true
        )
        #expect(handshakeAttempts.withLock { $0 } >= 2)
        #expect(await delayedMarkerProcess.activeBackend == HelperCoreProcess.ActiveBackend.helper(pid: 9100))

        await delayedMarkerProcess.stop()
        #expect(helper.stopCoreCount == 2)
    }

    @Test(arguments: [
        HelperRegistrationStatus.notRegistered,
        .requiresApproval,
        .notFound,
    ])
    func rejectsPrivilegedStartWhenHelperNotEnabled(_ status: HelperRegistrationStatus) async throws {
        let helper = MockHelperClient(status: status)
        let fallback = MockCoreProcess()

        let process = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )

        let ports = CorePorts(mixed: 27891, controller: 29091)
        let helperError: HelperClientError = status == .requiresApproval ? .notApproved : .unavailable
        await #expect(throws: CoreProcessError.helperUnavailable(helperError)) {
            try await process.start(configuration: "mode: rule\n", ports: ports, requiresPrivilegedCore: true)
        }

        #expect(helper.pingCount == 0)
        #expect(helper.startCoreCalls.isEmpty)
        #expect(fallback.startCalls.isEmpty)
        #expect(await process.activeBackend == HelperCoreProcess.ActiveBackend.none)

        await process.stop()
        #expect(helper.stopCoreCount == 0)
        #expect(fallback.stopCount == 0)
        #expect(await process.activeBackend == HelperCoreProcess.ActiveBackend.none)
    }

    @Test(arguments: [
        HelperClientError.connectionInterrupted,
        .unavailable,
        .notApproved,
        .invalidResponse("malformed ping"),
        .remoteError(code: "ping_failed", message: "cannot answer"),
    ])
    func rejectsPrivilegedStartWhenEnabledHelperPingFails(_ error: HelperClientError) async throws {
        let helper = MockHelperClient(
            status: .enabled,
            pingHandler: { .failure(error) }
        )
        let fallback = MockCoreProcess()

        let process = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )

        let ports = CorePorts(mixed: 27892, controller: 29092)
        await #expect(throws: CoreProcessError.helperUnavailable(error)) {
            try await process.start(configuration: "mode: global\n", ports: ports, requiresPrivilegedCore: true)
        }

        #expect(helper.pingCount == 1)
        #expect(helper.startCoreCalls.isEmpty)
        #expect(fallback.startCalls.isEmpty)
        #expect(await process.activeBackend == HelperCoreProcess.ActiveBackend.none)

        await process.stop()
        #expect(fallback.stopCount == 0)
        #expect(helper.stopCoreCount == 0)
    }

    @Test func cleansUpHelperCoreWhenReadinessFailsAndStopsPreviousBackendOnSwitch() async throws {
        let helper = MockHelperClient(status: .enabled)
        let fallback = MockCoreProcess()

        let failingProcess = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            readyTimeout: .milliseconds(120),
            makeClient: { _, _ in
                MockMihomoClient(versionHandler: { .failure(.unreachable("connection refused")) })
            },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )

        let ports = CorePorts(mixed: 27893, controller: 29093)
        let error = await #expect(throws: CoreProcessError.self) {
            try await failingProcess.start(configuration: "mode: rule\n", ports: ports, requiresPrivilegedCore: true)
        }
        guard case .notReady = error else {
            Issue.record("Expected .notReady, got \(String(describing: error))")
            return
        }
        #expect(helper.stopCoreCount == 1)
        #expect(await failingProcess.activeBackend == HelperCoreProcess.ActiveBackend.none)

        // Losing the helper stops the old core and rejects a privileged restart.
        let switchingProcess = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            readyTimeout: .seconds(2),
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )

        _ = try await switchingProcess.start(configuration: "mode: rule\n", ports: ports, requiresPrivilegedCore: true)
        #expect(await switchingProcess.activeBackend == HelperCoreProcess.ActiveBackend.helper(pid: 9001))

        helper.status = .notRegistered
        await #expect(throws: CoreProcessError.helperUnavailable(.unavailable)) {
            try await switchingProcess.start(configuration: "mode: rule\n", ports: ports, requiresPrivilegedCore: true)
        }
        #expect(helper.stopCoreCount == 2)
        #expect(fallback.startCalls.isEmpty)
        #expect(await switchingProcess.activeBackend == HelperCoreProcess.ActiveBackend.none)
        #expect(!switchingProcess.isUsingHelperBackend)

        helper.status = .enabled
        _ = try await switchingProcess.start(configuration: "mode: rule\n", ports: ports, requiresPrivilegedCore: true)
        #expect(switchingProcess.isUsingHelperBackend)

        helper.status = .notRegistered
        _ = try await switchingProcess.start(configuration: "mode: rule\n", ports: ports, requiresPrivilegedCore: false)
        #expect(helper.stopCoreCount == 3)
        #expect(fallback.startCalls.count == 1)
        #expect(await switchingProcess.activeBackend == HelperCoreProcess.ActiveBackend.fallback)

        await switchingProcess.stop()
        #expect(fallback.stopCount == 1)
    }

    @Test func controllerPortReadyCheckGatesVersionCallsAndAllocatesEphemeralPort() async throws {
        let helper = MockHelperClient(status: .enabled)
        let fallback = MockCoreProcess()
        let probeCalls = OSAllocatedUnfairLock(initialState: 0)
        let versionCalls = OSAllocatedUnfairLock(initialState: 0)

        let blockedProcess = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            readyTimeout: .milliseconds(120),
            makeClient: { _, _ in
                MockMihomoClient(versionHandler: {
                    versionCalls.withLock { $0 += 1 }
                    return .success(CoreVersion(version: "v1.19.34", meta: true))
                })
            },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in
                probeCalls.withLock { $0 += 1 }
                return false
            }
        )

        let blockedError = await #expect(throws: CoreProcessError.self) {
            try await blockedProcess.start(
                configuration: "mode: rule\n",
                ports: CorePorts(mixed: 27896, controller: 29096),
                requiresPrivilegedCore: true
            )
        }
        guard case .notReady = blockedError else {
            Issue.record("Expected .notReady, got \(String(describing: blockedError))")
            return
        }
        #expect(probeCalls.withLock { $0 } >= 1)
        #expect(versionCalls.withLock { $0 } == 0)

        let delayedProbeCalls = OSAllocatedUnfairLock(initialState: 0)
        let delayedVersionCalls = OSAllocatedUnfairLock(initialState: 0)
        let delayedProcess = HelperCoreProcess(
            helperClient: helper,
            fallback: fallback,
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            readyTimeout: .seconds(2),
            makeClient: { _, _ in
                MockMihomoClient(versionHandler: {
                    delayedVersionCalls.withLock { $0 += 1 }
                    return .success(CoreVersion(version: "v1.19.34", meta: true))
                })
            },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in
                let count = delayedProbeCalls.withLock { current -> Int in
                    current += 1
                    return current
                }
                return count >= 2
            }
        )

        _ = try await delayedProcess.start(
            configuration: "mode: rule\n",
            ports: CorePorts(mixed: 27896, controller: 29096),
            requiresPrivilegedCore: true
        )
        #expect(delayedProbeCalls.withLock { $0 } >= 2)
        #expect(delayedVersionCalls.withLock { $0 } == 1)

        let allocated = await delayedProcess.allocateAvailablePort(excluding: 27896)
        #expect(allocated != nil)
        #expect(allocated != 0)
        #expect(allocated != 27896)

        await delayedProcess.stop()
    }

    @Test func helperPortInUseRemoteErrorsMapToTypedCoreProcessPortInUse() async {
        let controllerConflictHelper = MockHelperClient(
            status: .enabled,
            startCoreHandler: { _, _, _, _, _ in
                .failure(.remoteError(code: HelperErrorCode.controllerPortInUse.rawValue, message: "busy"))
            }
        )
        let controllerProcess = HelperCoreProcess(
            helperClient: controllerConflictHelper,
            fallback: MockCoreProcess(),
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )
        await #expect(throws: CoreProcessError.portInUse(port: 29097, use: .controller)) {
            try await controllerProcess.start(
                configuration: "mode: rule\n",
                ports: CorePorts(mixed: 27897, controller: 29097),
                requiresPrivilegedCore: true
            )
        }
        #expect(controllerConflictHelper.stopCoreCount == 0)

        let mixedConflictHelper = MockHelperClient(
            status: .enabled,
            startCoreHandler: { _, _, _, _, _ in
                .failure(.remoteError(code: HelperErrorCode.mixedPortInUse.rawValue, message: "busy"))
            }
        )
        let mixedProcess = HelperCoreProcess(
            helperClient: mixedConflictHelper,
            fallback: MockCoreProcess(),
            coreBinaryURL: coreBinary,
            expectedVersion: "v1.19.34",
            makeClient: { _, _ in MockMihomoClient(version: CoreVersion(version: "v1.19.34", meta: true)) },
            portTakenCheck: { _ in false },
            socks5HandshakeCheck: { _, _ in true },
            controllerPortReadyCheck: { _ in true }
        )
        await #expect(throws: CoreProcessError.portInUse(port: 27897, use: .mixed)) {
            try await mixedProcess.start(
                configuration: "mode: rule\n",
                ports: CorePorts(mixed: 27897, controller: 29097),
                requiresPrivilegedCore: true
            )
        }
        #expect(mixedConflictHelper.stopCoreCount == 0)
    }

    @Test func liveHelperClientDaemonManagerStatusAndRegistrationErrors() async throws {
        let listener = NSXPCListener.anonymous()
        defer { listener.invalidate() }

        let notRegisteredManager = FakeDaemonManager(status: .notRegistered)
        let client1 = LiveHelperClient(endpoint: listener.endpoint, daemonManager: notRegisteredManager)
        #expect(await client1.registrationStatus() == .notRegistered)
        try await client1.register()
        #expect(notRegisteredManager.registerCalls == 1)
        #expect(await client1.registrationStatus() == .enabled)

        let approvalManager = FakeDaemonManager(
            status: .requiresApproval,
            registerError: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        )
        let client2 = LiveHelperClient(endpoint: listener.endpoint, daemonManager: approvalManager)
        await #expect(throws: HelperClientError.notApproved) {
            try await client2.register()
        }

        let genericFailureWhileApprovalPending = FakeDaemonManager(
            status: .requiresApproval,
            registerError: FakeDaemonError.denied
        )
        let client2b = LiveHelperClient(endpoint: listener.endpoint, daemonManager: genericFailureWhileApprovalPending)
        await #expect(throws: HelperClientError.unavailable) {
            try await client2b.register()
        }

        let unavailableManager = FakeDaemonManager(status: .notFound, registerError: FakeDaemonError.denied)
        let client3 = LiveHelperClient(endpoint: listener.endpoint, daemonManager: unavailableManager)
        await #expect(throws: HelperClientError.unavailable) {
            try await client3.register()
        }
    }

    @Test func endToEndAnonymousXPCRoundTripBetweenLiveHelperClientAndHelperXPCServer() async throws {
        let readyMarker = scratch.url.appending(path: "e2e-ready")
        let stdinDump = scratch.url.appending(path: "e2e-stdin.yaml")
        let script = helpersDir.appending(path: "mihomo-e2e")
        let scriptContent = Data(
            """
            #!/bin/sh
            cat > '\(stdinDump.path)'
            touch '\(readyMarker.path)'
            exec /bin/sleep 60
            """.utf8
        )
        try scriptContent.write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let resolvedApp = appBundle.resolvingSymlinksInPath()
        let resolvedScript = script.resolvingSymlinksInPath()
        let sha = SHA256.hash(data: scriptContent).map { String(format: "%02x", $0) }.joined()
        let helperBaseDir = scratch.url.appending(path: "helper-base")
        let layout = HelperPaths.Layout(baseDirectory: helperBaseDir)

        final class AsyncSignal: Sendable {
            private struct State {
                var signaled = false
                var waiters: [CheckedContinuation<Void, Never>] = []
            }

            private let lock = OSAllocatedUnfairLock(initialState: State())

            func signal() {
                let pending = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                    state.signaled = true
                    let waiters = state.waiters
                    state.waiters.removeAll()
                    return waiters
                }
                for waiter in pending {
                    waiter.resume()
                }
            }

            func wait() async {
                let alreadySignaled = lock.withLock { $0.signaled }
                if alreadySignaled { return }
                await withCheckedContinuation { continuation in
                    let resumeNow = lock.withLock { state -> Bool in
                        if state.signaled { return true }
                        state.waiters.append(continuation)
                        return false
                    }
                    if resumeNow {
                        continuation.resume()
                    }
                }
            }
        }

        let shutdownDone = AsyncSignal()
        let executor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false },
            gracefulStopTimeout: .seconds(2)
        )
        let proxyBackend = IsolatedSystemProxyBackend()
        let dnsBackend = IsolatedDNSBackend()
        let proxyStore = SystemProxyJournalStore(journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)
        let router = HelperCommandRouter(
            coreExecutor: executor,
            systemProxyExecutor: SystemProxyExecutor(backend: proxyBackend, journalStore: proxyStore),
            dnsExecutor: EphemeralDNSExecutor(backend: dnsBackend)
        )
        let server = HelperXPCServer(
            authorizer: AllowAllXPCAuthorizer(),
            handler: router,
            hostAppBundlePath: resolvedApp.path,
            onConnectionAccepted: {
                router.noteClientConnected()
            },
            onConnectionInvalidated: { shouldContinue in
                await router.cleanupAfterClientDisconnect(shouldContinue: shouldContinue)
                shutdownDone.signal()
            }
        )
        server.resume()
        defer { server.invalidate() }

        let daemonManager = FakeDaemonManager(status: .enabled)
        let client = LiveHelperClient(
            endpoint: server.endpoint,
            daemonManager: daemonManager,
            requestTimeout: .seconds(5),
            pingTimeout: .seconds(5)
        )

        // 1. Ping round-trip.
        let ping = try await client.ping()
        #expect(ping.protocolVersion == HelperIdentity.protocolVersion)
        #expect(ping.helperPID == getpid())
        #expect(ping.bundleIdentifier == HelperIdentity.appBundleIdentifier)
        #expect(ping.hostAppBundlePath == resolvedApp.path)

        // 2. Start & explicit stop round-trip.
        let config = Data("mixed-port: 27895\nmode: rule\n".utf8)
        let ports = CorePorts(mixed: 27895, controller: 29095)
        let secret = HelperCoreProcess.generateSecret()
        let startInfo1 = try await client.startCore(
            binaryPath: resolvedScript.path,
            binarySHA256: sha,
            configData: config,
            ports: ports,
            secret: secret
        )
        let pid1 = startInfo1.pid
        defer {
            if Support.isAlive(pid1) {
                _ = Darwin.kill(pid1, SIGKILL)
            }
        }
        #expect(startInfo1.forwardingMarkerPath == layout.forwardingMarkerURL.path)
        #expect(await Self.waitUntilFileAppears(readyMarker, withinSeconds: 15))
        #expect(Support.isAlive(pid1))
        #expect(try Data(contentsOf: stdinDump) == config)

        try await client.stopCore()
        #expect(!Support.isAlive(pid1))

        // 3. Start again, then invalidate client connection -> server automatically cleans up core.
        try? FileManager.default.removeItem(at: readyMarker)
        let startInfo2 = try await client.startCore(
            binaryPath: resolvedScript.path,
            binarySHA256: sha,
            configData: config,
            ports: ports,
            secret: HelperCoreProcess.generateSecret()
        )
        let pid2 = startInfo2.pid
        defer {
            if Support.isAlive(pid2) {
                _ = Darwin.kill(pid2, SIGKILL)
            }
        }
        #expect(await Self.waitUntilFileAppears(readyMarker, withinSeconds: 15))
        #expect(Support.isAlive(pid2))

        await client.invalidate()
        await shutdownDone.wait()
        #expect(await executor.currentPID == nil)
        #expect(!Support.isAlive(pid2))
    }

    @Test func liveHelperClientAnonymousXPCSystemProxyDNSAndLoginItemsRoundTrip() async throws {
        let layout = HelperPaths.Layout(baseDirectory: scratch.url.appending(path: "helper-root-proxy-dns"))
        let proxyBackend = IsolatedSystemProxyBackend(services: ["wifi": ServiceProxyState()])
        let dnsBackend = IsolatedDNSBackend()
        let proxyStore = SystemProxyJournalStore(journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)
        let coreExecutor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false }
        )
        let router = HelperCommandRouter(
            coreExecutor: coreExecutor,
            systemProxyExecutor: SystemProxyExecutor(backend: proxyBackend, journalStore: proxyStore),
            dnsExecutor: EphemeralDNSExecutor(backend: dnsBackend)
        )
        let server = HelperXPCServer(
            authorizer: AllowAllXPCAuthorizer(),
            handler: router,
            hostAppBundlePath: appBundle.resolvingSymlinksInPath().path
        )
        server.resume()
        defer { server.invalidate() }

        let daemonManager = FakeDaemonManager(status: .enabled)
        let client = LiveHelperClient(
            endpoint: server.endpoint,
            daemonManager: daemonManager,
            requestTimeout: .seconds(5),
            pingTimeout: .seconds(5)
        )

        try await client.setSystemProxy(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost", "*.local"])
        let applied = try #require(proxyBackend.state(for: "wifi"))
        #expect(applied.http == ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890))
        #expect(applied.https == ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890))
        #expect(applied.socks == ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890))
        #expect(applied.bypassDomains == ["localhost", "*.local"])

        try await client.publishDNS(serverAddresses: ["198.18.0.2"])
        #expect(dnsBackend.entries[EphemeralDNSExecutor.dynamicStoreKey]?.serverAddresses == ["198.18.0.2"])

        try await client.clearDNS()
        #expect(dnsBackend.entries.isEmpty)

        try await client.restoreSystemProxy()
        #expect(proxyBackend.state(for: "wifi") == ServiceProxyState())
        #expect(try proxyStore.read() == nil)

        await client.openLoginItemsSettings()
        #expect(daemonManager.openLoginItemsCalls == 1)

        await client.invalidate()
    }

    private static func waitUntilFileAppears(_ file: URL, withinSeconds seconds: Int) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Support.appears(file, within: seconds))
            }
        }
    }
}
