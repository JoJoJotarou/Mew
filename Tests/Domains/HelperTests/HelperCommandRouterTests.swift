import CryptoKit
import Darwin
import Dispatch
import Foundation
import Helper
import Testing
import os

private struct AllowAllRouterAuthorizer: ConnectionAuthorizing {
    func authorize(_ connection: NSXPCConnection) -> Result<Void, CallerRejection> {
        .success(())
    }
}

private enum RouterXPCError: Error {
    case invalidProxy
}

/// Thread-safe event log recording exact teardown ordering across DNS, System Proxy, and Core.
private final class EventTrace: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String]())

    func record(_ event: String) {
        lock.withLock { $0.append(event) }
    }

    var events: [String] {
        lock.withLock { $0 }
    }
}

/// One-shot async signal usable from both synchronous callbacks and async test code.
private final class AsyncSignal: Sendable {
    private struct State {
        var signaled = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func signal() {
        let waiters = state.withLock { current -> [CheckedContinuation<Void, Never>] in
            guard !current.signaled else { return [] }
            current.signaled = true
            let pending = current.waiters
            current.waiters.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let alreadySignaled = state.withLock { current -> Bool in
                if current.signaled {
                    return true
                }
                current.waiters.append(continuation)
                return false
            }
            if alreadySignaled {
                continuation.resume()
            }
        }
    }
}

private final class RecordingSystemProxyBackend: SystemProxyBackend {
    private struct State: Sendable {
        var services: [String: ServiceProxyState]
    }

    private let lock: OSAllocatedUnfairLock<State>
    private let trace: EventTrace
    private let beforeCommit: (@Sendable (_ isRestore: Bool) -> Void)?

    init(
        services: [String: ServiceProxyState],
        trace: EventTrace,
        beforeCommit: (@Sendable (_ isRestore: Bool) -> Void)? = nil
    ) {
        self.lock = OSAllocatedUnfairLock(initialState: State(services: services))
        self.trace = trace
        self.beforeCommit = beforeCommit
    }

    func proxyState(for serviceID: String) -> ServiceProxyState? {
        lock.withLock { $0.services[serviceID] }
    }

    func withLockedSession<T: Sendable>(
        _ body: @Sendable (any SystemProxySession) throws(SystemProxyBackendError) -> T
    ) throws(SystemProxyBackendError) -> T {
        let session = Session(lock: lock, trace: trace, beforeCommit: beforeCommit)
        return try body(session)
    }

    private final class Session: SystemProxySession {
        let lock: OSAllocatedUnfairLock<State>
        let trace: EventTrace
        let beforeCommit: (@Sendable (_ isRestore: Bool) -> Void)?
        var pending: [String: ServiceProxyState] = [:]

        init(
            lock: OSAllocatedUnfairLock<State>,
            trace: EventTrace,
            beforeCommit: (@Sendable (_ isRestore: Bool) -> Void)?
        ) {
            self.lock = lock
            self.trace = trace
            self.beforeCommit = beforeCommit
        }

        func enabledServices() throws(SystemProxyBackendError) -> [SystemProxyServiceRecord] {
            lock.withLock { state in
                state.services.keys.sorted().compactMap { id in
                    guard let proxies = state.services[id] else { return nil }
                    return SystemProxyServiceRecord(id: id, name: id, proxies: proxies)
                }
            }
        }

        func readProxies(serviceID: String) throws(SystemProxyBackendError) -> ServiceProxyState? {
            if let staged = pending[serviceID] { return staged }
            return lock.withLock { $0.services[serviceID] }
        }

        func writeProxies(serviceID: String, state: ServiceProxyState) throws(SystemProxyBackendError) {
            pending[serviceID] = state
        }

        func commitAndApply() throws(SystemProxyBackendError) {
            let writes = pending
            let isRestore = writes.values.allSatisfy { !$0.http.enabled && !$0.https.enabled && !$0.socks.enabled }
            beforeCommit?(isRestore)
            lock.withLock { state in
                for (id, value) in writes {
                    state.services[id] = value
                }
            }
            trace.record(isRestore ? "restoreSystemProxy" : "setSystemProxy")
        }
    }
}

private final class RecordingEphemeralDNSBackend: EphemeralDNSBackend {
    private let lock = OSAllocatedUnfairLock(initialState: [String: EphemeralDNSPayload]())
    private let trace: EventTrace

    init(trace: EventTrace) {
        self.trace = trace
    }

    var currentEntries: [String: EphemeralDNSPayload] {
        lock.withLock { $0 }
    }

    func publishDNS(key: String, payload: EphemeralDNSPayload) throws(EphemeralDNSError) {
        lock.withLock { $0[key] = payload }
        trace.record("publishDNS")
    }

    func clearDNS(key: String) throws(EphemeralDNSError) {
        lock.withLock { _ = $0.removeValue(forKey: key) }
        trace.record("clearDNS")
    }
}

private final class ScriptedSerializerHandler: HelperCommandHandler {
    private struct Counts {
        var startCore = 0
        var setSystemProxy = 0
        var restoreSystemProxy = 0
        var publishDNS = 0
        var clearDNS = 0
    }

    private let counts = OSAllocatedUnfairLock(initialState: Counts())
    private let trace: EventTrace
    private let onSetSystemProxy: (@Sendable () async -> Void)?
    private let onClearDNS: (@Sendable () async -> Void)?

    init(
        trace: EventTrace,
        onSetSystemProxy: (@Sendable () async -> Void)? = nil,
        onClearDNS: (@Sendable () async -> Void)? = nil
    ) {
        self.trace = trace
        self.onSetSystemProxy = onSetSystemProxy
        self.onClearDNS = onClearDNS
    }

    var startCoreCount: Int { counts.withLock { $0.startCore } }
    var setSystemProxyCount: Int { counts.withLock { $0.setSystemProxy } }
    var restoreSystemProxyCount: Int { counts.withLock { $0.restoreSystemProxy } }
    var publishDNSCount: Int { counts.withLock { $0.publishDNS } }

    func startCore(
        _ request: StartCoreRequest,
        resolvedBinaryPath: String
    ) async -> HelperResponse<StartCoreReply> {
        counts.withLock { $0.startCore += 1 }
        trace.record("startCore:start")
        trace.record("startCore:end")
        return .ok(StartCoreReply(pid: 9999, controllerPort: request.controllerPort))
    }

    func stopCore() async -> HelperResponse<HelperAck> {
        trace.record("stopCore:start")
        trace.record("stopCore:end")
        return .ok(HelperAck())
    }

    func setSystemProxy(_ request: SetSystemProxyRequest) async -> HelperResponse<HelperAck> {
        counts.withLock { $0.setSystemProxy += 1 }
        trace.record("setSystemProxy:start")
        if let onSetSystemProxy {
            await onSetSystemProxy()
        }
        trace.record("setSystemProxy:end")
        return .ok(HelperAck())
    }

    func restoreSystemProxy() async -> HelperResponse<HelperAck> {
        counts.withLock { $0.restoreSystemProxy += 1 }
        trace.record("restoreSystemProxy:start")
        trace.record("restoreSystemProxy:end")
        return .ok(HelperAck())
    }

    func publishDNS(_ request: PublishDNSRequest) async -> HelperResponse<HelperAck> {
        counts.withLock { $0.publishDNS += 1 }
        trace.record("publishDNS:start")
        trace.record("publishDNS:end")
        return .ok(HelperAck())
    }

    func clearDNS() async -> HelperResponse<HelperAck> {
        counts.withLock { $0.clearDNS += 1 }
        trace.record("clearDNS:start")
        if let onClearDNS {
            await onClearDNS()
        }
        trace.record("clearDNS:end")
        return .ok(HelperAck())
    }
}

@Suite(.timeLimit(.minutes(1)))
final class HelperCommandRouterTests {
    private let tempRoot: URL
    private let appBundle: URL
    private let helpersDir: URL
    private let layout: HelperPaths.Layout
    private let validSecret = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    init() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mew-router-tests-\(UUID().uuidString)", isDirectory: true)
        appBundle = tempRoot.appendingPathComponent("Mew.app", isDirectory: true)
        helpersDir = appBundle.appendingPathComponent("Contents/Helpers", isDirectory: true)
        let helperBase = tempRoot.appendingPathComponent("helper-root", isDirectory: true)
        layout = HelperPaths.Layout(baseDirectory: helperBase)
        try FileManager.default.createDirectory(at: helpersDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: helperBase, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    @Test func routesSystemProxyAndDNSAndGatesMutatingCommandsDuringShutdown() async throws {
        let trace = EventTrace()
        let proxyBackend = RecordingSystemProxyBackend(services: ["wifi": ServiceProxyState()], trace: trace)
        let dnsBackend = RecordingEphemeralDNSBackend(trace: trace)
        let journalStore = SystemProxyJournalStore(
            journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)
        let coreExecutor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false }
        )
        let router = HelperCommandRouter(
            coreExecutor: coreExecutor,
            systemProxyExecutor: SystemProxyExecutor(backend: proxyBackend, journalStore: journalStore),
            dnsExecutor: EphemeralDNSExecutor(backend: dnsBackend)
        )

        let setResp = await router.setSystemProxy(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        )
        #expect(setResp == .ok(HelperAck()))
        #expect(proxyBackend.proxyState(for: "wifi")?.http.port == 7890)

        let dnsResp = await router.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2"]))
        #expect(dnsResp == .ok(HelperAck()))
        #expect(dnsBackend.currentEntries[EphemeralDNSExecutor.dynamicStoreKey]?.serverAddresses == ["198.18.0.2"])

        // Shutdown enforces clearDNS -> restoreSystemProxy -> stopCore order and sets isShuttingDown.
        await router.shutdown()
        #expect(router.isShuttingDown)
        #expect(trace.events == ["setSystemProxy", "publishDNS", "clearDNS", "restoreSystemProxy"])
        #expect(dnsBackend.currentEntries.isEmpty)
        #expect(proxyBackend.proxyState(for: "wifi") == ServiceProxyState())
        #expect(try journalStore.read() == nil)

        // Subsequent mutating commands are rejected while shutting down.
        let lateProxy = await router.setSystemProxy(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        )
        #expect(lateProxy.error?.code == .proxyFailed)
        #expect(lateProxy.error?.message == "Helper is shutting down")

        let lateDNS = await router.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2"]))
        #expect(lateDNS.error?.code == .dnsFailed)
        #expect(lateDNS.error?.message == "Helper is shutting down")
    }

    @Test func cleanupAfterClientDisconnectOrdersClearDNSRestoreProxyStopCoreWithoutPermanentShutdown() async throws {
        let trace = EventTrace()
        let proxyBackend = RecordingSystemProxyBackend(services: ["wifi": ServiceProxyState()], trace: trace)
        let dnsBackend = RecordingEphemeralDNSBackend(trace: trace)
        let journalStore = SystemProxyJournalStore(
            journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)

        let readyMarker = tempRoot.appendingPathComponent("core-ready")
        let stoppedMarker = tempRoot.appendingPathComponent("core-stopped")
        let script = helpersDir.appendingPathComponent("mihomo")
        let scriptBody = """
            #!/bin/sh
            trap 'touch "\(stoppedMarker.path)"; exit 0' TERM INT
            cat >/dev/null
            touch "\(readyMarker.path)"
            while true; do /bin/sleep 1; done
            """
        try Data(scriptBody.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        let coreExecutor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false },
            gracefulStopTimeout: .seconds(2)
        )
        let router = HelperCommandRouter(
            coreExecutor: coreExecutor,
            systemProxyExecutor: SystemProxyExecutor(backend: proxyBackend, journalStore: journalStore),
            dnsExecutor: EphemeralDNSExecutor(backend: dnsBackend)
        )

        let startResp = await router.startCore(
            StartCoreRequest(
                coreBinaryPath: script.path,
                coreBinarySHA256: sha,
                configData: Data("mixed-port: 27890\n".utf8),
                mixedPort: 27890,
                controllerPort: 29090,
                controllerSecret: validSecret
            ),
            resolvedBinaryPath: script.path
        )
        let started = try #require(startResp.payload)
        defer {
            if kill(started.pid, 0) == 0 {
                _ = kill(started.pid, SIGKILL)
            }
        }
        #expect(await Self.waitUntilFileAppears(readyMarker, withinSeconds: 10))

        #expect(
            await router.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 27890, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )
        #expect(await router.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2"])) == .ok(HelperAck()))

        // Disconnect cleanup clears DNS, restores system proxy, and stops root core — without setting shuttingDown.
        await router.cleanupAfterClientDisconnect()
        #expect(!router.isShuttingDown)
        #expect(await coreExecutor.currentPID == nil)
        #expect(FileManager.default.fileExists(atPath: stoppedMarker.path))
        #expect(dnsBackend.currentEntries.isEmpty)
        #expect(proxyBackend.proxyState(for: "wifi") == ServiceProxyState())
        #expect(trace.events == ["setSystemProxy", "publishDNS", "clearDNS", "restoreSystemProxy"])

        // New client can still use the router after disconnect cleanup.
        let secondProxy = await router.setSystemProxy(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 27890, bypassDomains: ["localhost"])
        )
        #expect(secondProxy == .ok(HelperAck()))
        _ = await router.restoreSystemProxy()
    }

    @Test func recoverOnStartupRestoresLeftoverCrashJournalBeforeServing() async throws {
        let trace = EventTrace()
        let mewApplied = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            https: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            socks: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            bypassDomains: ["localhost"],
            excludeSimpleHostnames: true
        )
        let proxyBackend = RecordingSystemProxyBackend(services: ["wifi": mewApplied], trace: trace)
        let dnsBackend = RecordingEphemeralDNSBackend(trace: trace)
        let journalStore = SystemProxyJournalStore(
            journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)
        try journalStore.write(
            SystemProxyJournal(entries: [
                ServiceProxyJournalEntry(serviceID: "wifi", original: ServiceProxyState(), applied: mewApplied)
            ])
        )

        let coreExecutor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false }
        )
        let router = HelperCommandRouter(
            coreExecutor: coreExecutor,
            systemProxyExecutor: SystemProxyExecutor(backend: proxyBackend, journalStore: journalStore),
            dnsExecutor: EphemeralDNSExecutor(backend: dnsBackend)
        )

        await router.recoverOnStartup()
        #expect(proxyBackend.proxyState(for: "wifi") == ServiceProxyState())
        #expect(try journalStore.read() == nil)
        #expect(trace.events == ["restoreSystemProxy"])
    }

    @Test func anonymousXPCRoundTripForSystemProxyAndDNS() async throws {
        let trace = EventTrace()
        let proxyBackend = RecordingSystemProxyBackend(services: ["wifi": ServiceProxyState()], trace: trace)
        let dnsBackend = RecordingEphemeralDNSBackend(trace: trace)
        let journalStore = SystemProxyJournalStore(
            journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)
        let coreExecutor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false }
        )
        let router = HelperCommandRouter(
            coreExecutor: coreExecutor,
            systemProxyExecutor: SystemProxyExecutor(backend: proxyBackend, journalStore: journalStore),
            dnsExecutor: EphemeralDNSExecutor(backend: dnsBackend)
        )
        let server = HelperXPCServer(
            authorizer: AllowAllRouterAuthorizer(),
            handler: router,
            hostAppBundlePath: appBundle.resolvingSymlinksInPath().path
        )
        server.resume()
        defer { server.invalidate() }

        let connection = NSXPCConnection(listenerEndpoint: server.endpoint)
        connection.remoteObjectInterface = HelperXPCInterface.make()
        connection.resume()
        defer { connection.invalidate() }

        let encodedProxy = try HelperWireCodec.encode(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost", "*.local"])
        )
        let setRaw = try await Self.callXPC(on: connection) { proxy, reply in
            proxy.setSystemProxy(requestData: encodedProxy, reply: reply)
        }
        let setResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: setRaw)
        #expect(setResp == .ok(HelperAck()))

        let encodedDNS = try HelperWireCodec.encode(PublishDNSRequest(serverAddresses: ["198.18.0.2"]))
        let pubRaw = try await Self.callXPC(on: connection) { proxy, reply in
            proxy.publishDNS(requestData: encodedDNS, reply: reply)
        }
        let pubResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: pubRaw)
        #expect(pubResp == .ok(HelperAck()))

        let clearRaw = try await Self.callXPC(on: connection) { proxy, reply in
            proxy.clearDNS(reply: reply)
        }
        let clearResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: clearRaw)
        #expect(clearResp == .ok(HelperAck()))

        let restoreRaw = try await Self.callXPC(on: connection) { proxy, reply in
            proxy.restoreSystemProxy(reply: reply)
        }
        let restoreResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: restoreRaw)
        #expect(restoreResp == .ok(HelperAck()))
        #expect(trace.events == ["setSystemProxy", "publishDNS", "clearDNS", "restoreSystemProxy"])
    }

    @Test func disconnectCleanupAbortsWhenNewClientConnectsOrMutatesBeforeExecution() async throws {
        let trace = EventTrace()
        let proxyBackend = RecordingSystemProxyBackend(services: ["wifi": ServiceProxyState()], trace: trace)
        let dnsBackend = RecordingEphemeralDNSBackend(trace: trace)
        let journalStore = SystemProxyJournalStore(
            journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)

        let readyMarker = tempRoot.appendingPathComponent("c1-core-ready")
        let script = helpersDir.appendingPathComponent("mihomo-c1")
        let scriptBody = """
            #!/bin/sh
            cat >/dev/null
            touch "\(readyMarker.path)"
            while true; do /bin/sleep 1; done
            """
        try Data(scriptBody.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        let coreExecutor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false },
            gracefulStopTimeout: .seconds(2)
        )
        let router = HelperCommandRouter(
            coreExecutor: coreExecutor,
            systemProxyExecutor: SystemProxyExecutor(backend: proxyBackend, journalStore: journalStore),
            dnsExecutor: EphemeralDNSExecutor(backend: dnsBackend)
        )

        let capturedGuard = OSAllocatedUnfairLock<(@Sendable () -> Bool)?>(initialState: nil)
        let disconnectedOnce = AsyncSignal()
        let server = HelperXPCServer(
            authorizer: AllowAllRouterAuthorizer(),
            handler: router,
            hostAppBundlePath: appBundle.resolvingSymlinksInPath().path,
            onConnectionAccepted: {
                router.noteClientConnected()
            },
            onConnectionInvalidated: { shouldContinue in
                capturedGuard.withLock { current in
                    if current == nil {
                        current = shouldContinue
                        disconnectedOnce.signal()
                    }
                }
            }
        )
        server.resume()
        defer { server.invalidate() }

        // Client 1 connects and immediately disconnects; capture its disconnect guard before running cleanup.
        let conn1 = NSXPCConnection(listenerEndpoint: server.endpoint)
        conn1.remoteObjectInterface = HelperXPCInterface.make()
        conn1.resume()
        _ = try await Self.callXPC(on: conn1) { proxy, reply in
            proxy.ping(reply: reply)
        }
        #expect(server.hasActiveConnections)
        let epochAfterConn1 = server.connectionEpoch()
        conn1.invalidate()
        await disconnectedOnce.wait()
        let staleGuard = try #require(capturedGuard.withLock { $0 })
        #expect(staleGuard())

        // Client 2 connects and sets up active core, System Proxy, and DNS BEFORE Client 1's cleanup executes.
        let conn2 = NSXPCConnection(listenerEndpoint: server.endpoint)
        conn2.remoteObjectInterface = HelperXPCInterface.make()
        conn2.resume()
        defer { conn2.invalidate() }
        _ = try await Self.callXPC(on: conn2) { proxy, reply in
            proxy.ping(reply: reply)
        }
        #expect(server.hasActiveConnections)
        #expect(server.connectionEpoch() > epochAfterConn1)
        #expect(!staleGuard())

        let startResp = await router.startCore(
            StartCoreRequest(
                coreBinaryPath: script.path,
                coreBinarySHA256: sha,
                configData: Data("mixed-port: 27891\n".utf8),
                mixedPort: 27891,
                controllerPort: 29091,
                controllerSecret: validSecret
            ),
            resolvedBinaryPath: script.path
        )
        let started = try #require(startResp.payload)
        defer {
            if kill(started.pid, 0) == 0 {
                _ = kill(started.pid, SIGKILL)
            }
        }
        #expect(await Self.waitUntilFileAppears(readyMarker, withinSeconds: 10))
        #expect(
            await router.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 27891, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )
        #expect(await router.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2"])) == .ok(HelperAck()))

        // Running Client 1's stale disconnect cleanup MUST abort without touching Client 2's state.
        await router.cleanupAfterClientDisconnect(shouldContinue: staleGuard)
        #expect(await coreExecutor.currentPID == started.pid)
        #expect(proxyBackend.proxyState(for: "wifi")?.http.port == 27891)
        #expect(dnsBackend.currentEntries[EphemeralDNSExecutor.dynamicStoreKey]?.serverAddresses == ["198.18.0.2"])
        #expect(trace.events == ["setSystemProxy", "publishDNS"])

        // Clean up Client 2 explicitly so no process leaks.
        await router.shutdown()
    }

    @Test func beginStartupRecoveryBlocksConcurrentSetSystemProxyUntilRecoveryCompletes() async throws {
        let trace = EventTrace()
        let mewApplied = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            https: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            socks: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            bypassDomains: ["localhost"],
            excludeSimpleHostnames: true
        )
        let recoveryEntered = AsyncSignal()
        let allowRecoveryFinish = DispatchSemaphore(value: 0)
        let proxyBackend = RecordingSystemProxyBackend(
            services: ["wifi": mewApplied],
            trace: trace,
            beforeCommit: { isRestore in
                if isRestore {
                    recoveryEntered.signal()
                    _ = allowRecoveryFinish.wait(timeout: .now() + .seconds(5))
                }
            }
        )
        let dnsBackend = RecordingEphemeralDNSBackend(trace: trace)
        let journalStore = SystemProxyJournalStore(
            journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)
        try journalStore.write(
            SystemProxyJournal(entries: [
                ServiceProxyJournalEntry(serviceID: "wifi", original: ServiceProxyState(), applied: mewApplied)
            ])
        )

        let coreExecutor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false }
        )
        let router = HelperCommandRouter(
            coreExecutor: coreExecutor,
            systemProxyExecutor: SystemProxyExecutor(backend: proxyBackend, journalStore: journalStore),
            dnsExecutor: EphemeralDNSExecutor(backend: dnsBackend)
        )

        // beginStartupRecovery returns immediately without blocking the caller.
        router.beginStartupRecovery()
        await recoveryEntered.wait()

        // Issue a concurrent setSystemProxy while recovery is still mid-commit.
        let epochBeforeSet = router.currentActivityEpoch()
        let setTask = Task {
            await router.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7899, bypassDomains: ["localhost"])
            )
        }
        try #require(await Self.waitUntil(withinSeconds: 5) { router.currentActivityEpoch() != epochBeforeSet })
        // setSystemProxy has entered HelperCommandRouter and is gated behind startup recovery.
        #expect(trace.events.isEmpty)

        allowRecoveryFinish.signal()
        let setResp = await setTask.value
        #expect(setResp == .ok(HelperAck()))
        // Recovery MUST complete BEFORE setSystemProxy applies so the new proxy is never clobbered.
        #expect(trace.events == ["restoreSystemProxy", "setSystemProxy"])
        #expect(proxyBackend.proxyState(for: "wifi")?.http.port == 7899)
    }

    @Test func unexpectedCoreExitTriggersClearDNSAndRestoreSystemProxyInSafeOrder() async throws {
        let trace = EventTrace()
        let proxyBackend = RecordingSystemProxyBackend(services: ["wifi": ServiceProxyState()], trace: trace)
        let dnsBackend = RecordingEphemeralDNSBackend(trace: trace)
        let journalStore = SystemProxyJournalStore(
            journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)

        let readyMarker = tempRoot.appendingPathComponent("c3-core-ready")
        let script = helpersDir.appendingPathComponent("mihomo-c3")
        let scriptBody = """
            #!/bin/sh
            cat >/dev/null
            touch "\(readyMarker.path)"
            while true; do /bin/sleep 1; done
            """
        try Data(scriptBody.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        let cleanupDone = AsyncSignal()
        let coreExecutor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false },
            gracefulStopTimeout: .seconds(2),
            onUnexpectedExit: {
                cleanupDone.signal()
            }
        )
        let router = HelperCommandRouter(
            coreExecutor: coreExecutor,
            systemProxyExecutor: SystemProxyExecutor(backend: proxyBackend, journalStore: journalStore),
            dnsExecutor: EphemeralDNSExecutor(backend: dnsBackend)
        )

        let startResp = await router.startCore(
            StartCoreRequest(
                coreBinaryPath: script.path,
                coreBinarySHA256: sha,
                configData: Data("mixed-port: 27892\n".utf8),
                mixedPort: 27892,
                controllerPort: 29092,
                controllerSecret: validSecret
            ),
            resolvedBinaryPath: script.path
        )
        let started = try #require(startResp.payload)
        #expect(await Self.waitUntilFileAppears(readyMarker, withinSeconds: 10))
        #expect(
            await router.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 27892, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )
        #expect(await router.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2"])) == .ok(HelperAck()))

        // Crash the root core process with SIGKILL outside stopCore().
        #expect(kill(started.pid, SIGKILL) == 0)
        await cleanupDone.wait()

        // HelperCommandRouter must have cleared DNS -> restored System Proxy and cleaned up core state.
        #expect(await coreExecutor.currentPID == nil)
        #expect(dnsBackend.currentEntries.isEmpty)
        #expect(proxyBackend.proxyState(for: "wifi") == ServiceProxyState())
        #expect(try journalStore.read() == nil)
        #expect(trace.events == ["setSystemProxy", "publishDNS", "clearDNS", "restoreSystemProxy"])
    }

    @Test func startupRecoveryCleansUpLeftoverStagedBinariesAndProxyJournal() async throws {
        try FileManager.default.createDirectory(at: layout.runtimeDirectory, withIntermediateDirectories: true)
        let staleStaged = layout.runtimeDirectory.appendingPathComponent(
            "\(BinaryIntegrityVerifier.stagedBinaryPrefix)\(UUID().uuidString)")
        try Data("stale".utf8).write(to: staleStaged)
        #expect(FileManager.default.fileExists(atPath: staleStaged.path))

        let trace = EventTrace()
        let coreExecutor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false }
        )
        let journalStore = SystemProxyJournalStore(
            journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)
        let applied = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            https: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            socks: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            bypassDomains: ["localhost"],
            excludeSimpleHostnames: true
        )
        try journalStore.write(
            SystemProxyJournal(entries: [
                ServiceProxyJournalEntry(serviceID: "wifi", original: ServiceProxyState(), applied: applied)
            ])
        )
        let proxyBackend = RecordingSystemProxyBackend(services: ["wifi": applied], trace: trace)
        let router = HelperCommandRouter(
            coreExecutor: coreExecutor,
            systemProxyExecutor: SystemProxyExecutor(backend: proxyBackend, journalStore: journalStore),
            dnsExecutor: EphemeralDNSExecutor(backend: RecordingEphemeralDNSBackend(trace: trace))
        )

        router.beginStartupRecovery()
        await router.recoverOnStartup()

        #expect(!FileManager.default.fileExists(atPath: staleStaged.path))
        #expect(proxyBackend.proxyState(for: "wifi") == ServiceProxyState())
        #expect(try journalStore.read() == nil)
    }

    @Test func startCoreRacingWithShutdownStopsCoreInsteadOfOrphaningIt() async throws {
        let trace = EventTrace()
        let script = helpersDir.appendingPathComponent("mihomo-shutdown-race")
        let scriptBody = """
            #!/bin/sh
            cat >/dev/null
            while true; do /bin/sleep 1; done
            """
        try Data(scriptBody.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        let coreExecutor = RootCoreExecutor(
            layout: layout,
            verifier: BinaryIntegrityVerifier(requireValidCodeSignature: false),
            portInUseProbe: { _ in false },
            gracefulStopTimeout: .seconds(2)
        )
        let router = HelperCommandRouter(
            coreExecutor: coreExecutor,
            systemProxyExecutor: SystemProxyExecutor(
                backend: RecordingSystemProxyBackend(services: [:], trace: trace),
                journalStore: SystemProxyJournalStore(
                    journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)
            ),
            dnsExecutor: EphemeralDNSExecutor(backend: RecordingEphemeralDNSBackend(trace: trace))
        )

        let secret = validSecret
        let startTask = Task {
            await router.startCore(
                StartCoreRequest(
                    coreBinaryPath: script.path,
                    coreBinarySHA256: sha,
                    configData: Data("mixed-port: 27894\n".utf8),
                    mixedPort: 27894,
                    controllerPort: 29094,
                    controllerSecret: secret
                ),
                resolvedBinaryPath: script.path
            )
        }

        await router.shutdown()
        let startReply = await startTask.value

        #expect(!startReply.isSuccess)
        #expect(startReply.error?.code == .coreFailed)
        #expect(await coreExecutor.currentPID == nil)
    }

    @Test func invalidatedConnectionQueuedEnablingMutationsAreRejectedWithoutInvokingHandler() async throws {
        let trace = EventTrace()
        let clearEntered = AsyncSignal()
        let clearRelease = AsyncSignal()
        let handler = ScriptedSerializerHandler(
            trace: trace,
            onClearDNS: {
                clearEntered.signal()
                await clearRelease.wait()
            }
        )

        let script = helpersDir.appendingPathComponent("mihomo-serializer")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        let server = HelperXPCServer(
            authorizer: AllowAllRouterAuthorizer(),
            handler: handler,
            hostAppBundlePath: appBundle.resolvingSymlinksInPath().path
        )
        server.resume()
        defer { server.invalidate() }

        let staleConn = NSXPCConnection(listenerEndpoint: server.endpoint)
        staleConn.remoteObjectInterface = HelperXPCInterface.make()
        staleConn.resume()

        // 1. Occupy the shared FIFO CommandSerializer with an in-flight clearDNS on staleConn.
        let clearCall = Self.startXPC(on: staleConn) { proxy, reply in
            proxy.clearDNS(reply: reply)
        }
        await clearEntered.wait()

        // 2. Queue enabling mutations behind clearDNS on staleConn, then ping() (lock-free) on the
        //    same connection so we know all three enabling calls have arrived and been enqueued.
        let encodedProxy = try HelperWireCodec.encode(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        )
        let encodedDNS = try HelperWireCodec.encode(PublishDNSRequest(serverAddresses: ["198.18.0.2"]))
        let encodedCore = try HelperWireCodec.encode(
            StartCoreRequest(
                coreBinaryPath: script.path,
                coreBinarySHA256: sha,
                configData: Data("mixed-port: 27895\n".utf8),
                mixedPort: 27895,
                controllerPort: 29095,
                controllerSecret: validSecret
            ),
            maxBytes: HelperWireCodec.maxStartCoreMessageBytes
        )
        let staleProxyCall = Self.startXPC(on: staleConn) { proxy, reply in
            proxy.setSystemProxy(requestData: encodedProxy, reply: reply)
        }
        let staleDNSCall = Self.startXPC(on: staleConn) { proxy, reply in
            proxy.publishDNS(requestData: encodedDNS, reply: reply)
        }
        let staleCoreCall = Self.startXPC(on: staleConn) { proxy, reply in
            proxy.startCore(requestData: encodedCore, reply: reply)
        }
        _ = try await Self.callXPC(on: staleConn) { proxy, reply in
            proxy.ping(reply: reply)
        }

        // 3. Drop staleConn (simulating client timeout/disconnect) and wait for server invalidation.
        staleConn.invalidate()
        try #require(await Self.waitUntil(withinSeconds: 5) { !server.hasActiveConnections })

        // 4. Open a fresh connection and enqueue compensating restoreSystemProxy behind the stale work.
        let freshConn = NSXPCConnection(listenerEndpoint: server.endpoint)
        freshConn.remoteObjectInterface = HelperXPCInterface.make()
        freshConn.resume()
        defer { freshConn.invalidate() }
        let restoreCall = Self.startXPC(on: freshConn) { proxy, reply in
            proxy.restoreSystemProxy(reply: reply)
        }
        _ = try await Self.callXPC(on: freshConn) { proxy, reply in
            proxy.ping(reply: reply)
        }

        // 5. Release the blocking clearDNS; stale enabling mutations must be rejected without running,
        //    followed by freshConn's restoreSystemProxy executing cleanly.
        clearRelease.signal()
        let restoreRaw = try await restoreCall.value()
        let restoreResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: restoreRaw)
        #expect(restoreResp == .ok(HelperAck()))

        _ = try? await clearCall.value()
        _ = try? await staleProxyCall.value()
        _ = try? await staleDNSCall.value()
        _ = try? await staleCoreCall.value()

        #expect(handler.setSystemProxyCount == 0)
        #expect(handler.publishDNSCount == 0)
        #expect(handler.startCoreCount == 0)
        #expect(handler.restoreSystemProxyCount == 1)
        #expect(
            trace.events == ["clearDNS:start", "clearDNS:end", "restoreSystemProxy:start", "restoreSystemProxy:end"])
    }

    @Test func compensatingRollbackFromNewConnectionSerializesStrictlyAfterInFlightMutation() async throws {
        let trace = EventTrace()
        let setEntered = AsyncSignal()
        let setRelease = AsyncSignal()
        let handler = ScriptedSerializerHandler(
            trace: trace,
            onSetSystemProxy: {
                setEntered.signal()
                await setRelease.wait()
            }
        )

        let server = HelperXPCServer(
            authorizer: AllowAllRouterAuthorizer(),
            handler: handler,
            hostAppBundlePath: appBundle.resolvingSymlinksInPath().path
        )
        server.resume()
        defer { server.invalidate() }

        let conn1 = NSXPCConnection(listenerEndpoint: server.endpoint)
        conn1.remoteObjectInterface = HelperXPCInterface.make()
        conn1.resume()

        let encodedProxy = try HelperWireCodec.encode(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        )
        let setCall = Self.startXPC(on: conn1) { proxy, reply in
            proxy.setSystemProxy(requestData: encodedProxy, reply: reply)
        }
        await setEntered.wait()
        #expect(trace.events == ["setSystemProxy:start"])

        // Simulate client timing out and opening a fresh connection to issue compensating restoreSystemProxy
        // while conn1's setSystemProxy is already mid-execution.
        conn1.invalidate()
        let conn2 = NSXPCConnection(listenerEndpoint: server.endpoint)
        conn2.remoteObjectInterface = HelperXPCInterface.make()
        conn2.resume()
        defer { conn2.invalidate() }

        let restoreCall = Self.startXPC(on: conn2) { proxy, reply in
            proxy.restoreSystemProxy(reply: reply)
        }
        // Lock-free ping confirms restoreSystemProxy has arrived and been queued behind setSystemProxy.
        _ = try await Self.callXPC(on: conn2) { proxy, reply in
            proxy.ping(reply: reply)
        }
        #expect(trace.events == ["setSystemProxy:start"])

        // Release setSystemProxy; restoreSystemProxy must start strictly AFTER setSystemProxy completes.
        setRelease.signal()
        let restoreRaw = try await restoreCall.value()
        let restoreResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: restoreRaw)
        #expect(restoreResp == .ok(HelperAck()))
        _ = try? await setCall.value()

        #expect(handler.setSystemProxyCount == 1)
        #expect(handler.restoreSystemProxyCount == 1)
        #expect(
            trace.events == [
                "setSystemProxy:start", "setSystemProxy:end", "restoreSystemProxy:start", "restoreSystemProxy:end",
            ]
        )
    }

    @Test func disconnectCleanupSerializesAfterInFlightCommandAndSkipsWhenClientReconnects() async throws {
        let trace = EventTrace()
        let firstSetEntered = AsyncSignal()
        let firstSetRelease = AsyncSignal()
        let secondSetEntered = AsyncSignal()
        let secondSetRelease = AsyncSignal()
        let setCallCount = OSAllocatedUnfairLock(initialState: 0)
        let cleanupCount = OSAllocatedUnfairLock(initialState: 0)
        let cleanupDone = AsyncSignal()

        let handler = ScriptedSerializerHandler(
            trace: trace,
            onSetSystemProxy: {
                let call = setCallCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                if call == 1 {
                    firstSetEntered.signal()
                    await firstSetRelease.wait()
                } else {
                    secondSetEntered.signal()
                    await secondSetRelease.wait()
                }
            }
        )

        let server = HelperXPCServer(
            authorizer: AllowAllRouterAuthorizer(),
            handler: handler,
            hostAppBundlePath: appBundle.resolvingSymlinksInPath().path,
            onConnectionInvalidated: { shouldContinue in
                guard shouldContinue() else { return }
                cleanupCount.withLock { $0 += 1 }
                trace.record("disconnectCleanup")
                cleanupDone.signal()
            }
        )
        server.resume()
        defer { server.invalidate() }

        let encodedProxy = try HelperWireCodec.encode(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        )

        // 1. conn1 starts setSystemProxy (holding CommandSerializer) and drops while still in flight.
        let conn1 = NSXPCConnection(listenerEndpoint: server.endpoint)
        conn1.remoteObjectInterface = HelperXPCInterface.make()
        conn1.resume()
        let firstSetCall = Self.startXPC(on: conn1) { proxy, reply in
            proxy.setSystemProxy(requestData: encodedProxy, reply: reply)
        }
        await firstSetEntered.wait()
        #expect(trace.events == ["setSystemProxy:start"])

        conn1.invalidate()
        try #require(await Self.waitUntil(withinSeconds: 5) { !server.hasActiveConnections })
        // Disconnect cleanup must wait behind the in-flight command, not run concurrently.
        #expect(cleanupCount.withLock { $0 } == 0)
        #expect(trace.events == ["setSystemProxy:start"])

        // 2. conn2 reconnects BEFORE the in-flight command finishes and queues clearDNS.
        let conn2 = NSXPCConnection(listenerEndpoint: server.endpoint)
        conn2.remoteObjectInterface = HelperXPCInterface.make()
        conn2.resume()
        _ = try await Self.callXPC(on: conn2) { proxy, reply in
            proxy.ping(reply: reply)
        }
        #expect(server.hasActiveConnections)
        let clearCall = Self.startXPC(on: conn2) { proxy, reply in
            proxy.clearDNS(reply: reply)
        }
        _ = try await Self.callXPC(on: conn2) { proxy, reply in
            proxy.ping(reply: reply)
        }

        // Release conn1's setSystemProxy; conn1's queued disconnect cleanup must see shouldContinue() == false
        // when it gets its serializer turn and skip without tearing down conn2's reconnected session.
        firstSetRelease.signal()
        let clearRaw = try await clearCall.value()
        let clearResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: clearRaw)
        #expect(clearResp == .ok(HelperAck()))
        _ = try? await firstSetCall.value()
        #expect(cleanupCount.withLock { $0 } == 0)
        #expect(
            trace.events == [
                "setSystemProxy:start", "setSystemProxy:end", "clearDNS:start", "clearDNS:end",
            ]
        )

        // 3. Now conn2 starts a second setSystemProxy and disconnects WITHOUT reconnecting.
        //    Cleanup must still wait strictly until setSystemProxy finishes, then execute once.
        let secondSetCall = Self.startXPC(on: conn2) { proxy, reply in
            proxy.setSystemProxy(requestData: encodedProxy, reply: reply)
        }
        await secondSetEntered.wait()
        conn2.invalidate()
        try #require(await Self.waitUntil(withinSeconds: 5) { !server.hasActiveConnections })
        // Invalidation atomically enqueues cleanup before `hasActiveConnections` flips false;
        // yield on the cooperative pool so any unserialized callback would run before release.
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(cleanupCount.withLock { $0 } == 0)

        secondSetRelease.signal()
        await cleanupDone.wait()
        _ = try? await secondSetCall.value()
        #expect(cleanupCount.withLock { $0 } == 1)
        #expect(
            trace.events == [
                "setSystemProxy:start", "setSystemProxy:end",
                "clearDNS:start", "clearDNS:end",
                "setSystemProxy:start", "setSystemProxy:end",
                "disconnectCleanup",
            ]
        )
    }

    private final class PendingXPCResult: Sendable {
        private struct State {
            var result: Result<Data, any Error>?
            var waiters: [CheckedContinuation<Result<Data, any Error>, Never>] = []
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func complete(_ result: Result<Data, any Error>) {
            let waiters = state.withLock { current -> [CheckedContinuation<Result<Data, any Error>, Never>] in
                guard current.result == nil else { return [] }
                current.result = result
                let pending = current.waiters
                current.waiters.removeAll()
                return pending
            }
            for waiter in waiters {
                waiter.resume(returning: result)
            }
        }

        func value() async throws -> Data {
            let outcome: Result<Data, any Error> = await withCheckedContinuation { continuation in
                let existing = state.withLock { current -> Result<Data, any Error>? in
                    if let result = current.result {
                        return result
                    }
                    current.waiters.append(continuation)
                    return nil
                }
                if let existing {
                    continuation.resume(returning: existing)
                }
            }
            return try outcome.get()
        }
    }

    private static func startXPC(
        on connection: NSXPCConnection,
        invoke: (any HelperXPCProtocol, @escaping @Sendable (Data) -> Void) -> Void
    ) -> PendingXPCResult {
        let pending = PendingXPCResult()
        guard
            let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                pending.complete(.failure(error))
            }) as? any HelperXPCProtocol
        else {
            pending.complete(.failure(RouterXPCError.invalidProxy))
            return pending
        }
        invoke(proxy) { data in
            pending.complete(.success(data))
        }
        return pending
    }

    private static func callXPC(
        on connection: NSXPCConnection,
        invoke: @escaping @Sendable (any HelperXPCProtocol, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let slot = OSAllocatedUnfairLock<CheckedContinuation<Data, any Error>?>(initialState: continuation)
            guard
                let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                    slot.withLock { $0.take() }?.resume(throwing: error)
                }) as? any HelperXPCProtocol
            else {
                slot.withLock { $0.take() }?.resume(throwing: RouterXPCError.invalidProxy)
                return
            }
            invoke(proxy) { data in
                slot.withLock { $0.take() }?.resume(returning: data)
            }
        }
    }

    private static func waitUntilFileAppears(_ file: URL, withinSeconds seconds: Int) async -> Bool {
        let deadline = DispatchTime.now() + .seconds(seconds)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                while DispatchTime.now() < deadline {
                    if FileManager.default.fileExists(atPath: file.path) {
                        continuation.resume(returning: true)
                        return
                    }
                    usleep(20_000)
                }
                continuation.resume(returning: FileManager.default.fileExists(atPath: file.path))
            }
        }
    }

    private static func waitUntil(
        withinSeconds seconds: Int,
        condition: () -> Bool
    ) async -> Bool {
        if condition() {
            return true
        }
        let deadline = DispatchTime.now() + .seconds(seconds)
        let ticks = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            let active = OSAllocatedUnfairLock<(any DispatchSourceTimer)?>(uncheckedState: timer)
            timer.schedule(deadline: .now() + .milliseconds(5), repeating: .milliseconds(5))
            timer.setEventHandler {
                continuation.yield()
                if DispatchTime.now() >= deadline {
                    active.withLockUnchecked { $0.take() }?.cancel()
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in
                active.withLockUnchecked { $0.take() }?.cancel()
            }
            timer.resume()
        }
        for await _ in ticks {
            if condition() {
                return true
            }
        }
        return condition()
    }
}
