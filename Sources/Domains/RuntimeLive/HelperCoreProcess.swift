import CryptoKit
import Darwin
import Dispatch
import Foundation
import Helper
import Mihomo
import Runtime
import os

/// Hybrid `CoreProcess` implementing on-demand privileged execution:
///
/// - When `requiresPrivilegedCore` is `false` (normal / System Proxy mode), launches the
///   unprivileged `fallback` `CoreProcess` (`LiveCoreProcess`) directly without touching the
///   root helper, keeping connection continuity and user-space logs intact.
/// - When `requiresPrivilegedCore` is `true` (TUN Mode) and the privileged helper is `.enabled`
///   and answers `ping()` with matching protocol version and host app bundle path, delegates
///   launch to `HelperClient.startCore(...)` with a cached SHA-256 and fresh 64-hex secret.
/// - When privileged execution is required, an unavailable or mismatched helper fails the
///   start with a typed error.
/// - On `stop()`, stops whichever backend started the active core.
public actor HelperCoreProcess: CoreProcess {
    public enum ActiveBackend: Sendable, Equatable {
        case none
        case helper(pid: Int32)
        case fallback
    }

    private struct BinaryHashCache: Equatable, Sendable {
        let path: String
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
        let sha256: String
    }

    public typealias PortTakenCheck = @Sendable (_ port: UInt16) async -> Bool
    public typealias ControllerPortReadyCheck = @Sendable (_ port: UInt16) async -> Bool
    public typealias SOCKS5HandshakeCheck =
        @Sendable (_ port: UInt16, _ deadline: ContinuousClock.Instant) async -> Bool
    public typealias SecretGenerator = @Sendable () -> String

    private let helperClient: any HelperClient
    private let fallback: any CoreProcess
    private let coreBinaryURL: URL
    private let expectedHostAppBundlePath: String?
    private let expectedVersion: String
    private let readyTimeout: Duration
    private let makeClient: LiveCoreProcess.MakeClient
    private let portTakenCheck: PortTakenCheck
    private let controllerPortReadyCheck: ControllerPortReadyCheck
    private let socks5HandshakeCheck: SOCKS5HandshakeCheck
    private let secretGenerator: SecretGenerator
    private nonisolated let helperBackendActive = OSAllocatedUnfairLock(initialState: false)

    public private(set) var activeBackend: ActiveBackend = .none {
        didSet {
            let isHelper =
                if case .helper = activeBackend {
                    true
                } else {
                    false
                }
            helperBackendActive.withLock { $0 = isHelper }
        }
    }
    /// Nonisolated snapshot of whether the active core is running inside the root helper.
    public nonisolated var isUsingHelperBackend: Bool {
        helperBackendActive.withLock { $0 }
    }
    private var cachedBinaryHash: BinaryHashCache?
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(
        helperClient: any HelperClient,
        fallback: any CoreProcess,
        coreBinaryURL: URL,
        expectedHostAppBundlePath: String? = nil,
        expectedVersion: String,
        readyTimeout: Duration = .seconds(10),
        makeClient: @escaping LiveCoreProcess.MakeClient,
        portTakenCheck: PortTakenCheck? = nil,
        socks5HandshakeCheck: SOCKS5HandshakeCheck? = nil,
        secretGenerator: SecretGenerator? = nil,
        controllerPortReadyCheck: ControllerPortReadyCheck? = nil
    ) {
        self.helperClient = helperClient
        self.fallback = fallback
        self.coreBinaryURL = coreBinaryURL
        self.expectedHostAppBundlePath = expectedHostAppBundlePath
        self.expectedVersion = expectedVersion
        self.readyTimeout = readyTimeout
        self.makeClient = makeClient
        self.portTakenCheck = portTakenCheck ?? { port in await Self.defaultPortTaken(port) }
        self.controllerPortReadyCheck =
            controllerPortReadyCheck ?? { port in await Self.defaultControllerPortReady(port) }
        self.socks5HandshakeCheck =
            socks5HandshakeCheck ?? { port, deadline in
                await Self.defaultHandshakes(port, until: deadline)
            }
        self.secretGenerator = secretGenerator ?? Self.generateSecret
    }

    public nonisolated func allocateAvailablePort(excluding port: UInt16) async -> UInt16? {
        await Self.allocatePort(excluding: port)
    }

    public func start(configuration: String, ports: CorePorts) async throws(CoreProcessError) -> any MihomoClient {
        try await start(configuration: configuration, ports: ports, requiresPrivilegedCore: false)
    }

    public func start(
        configuration: String,
        ports: CorePorts,
        requiresPrivilegedCore: Bool
    ) async throws(CoreProcessError) -> any MihomoClient {
        await takeTurn()
        defer { endTurn() }
        if Task.isCancelled { throw .cancelled }

        await stopActiveBackend()
        if Task.isCancelled { throw .cancelled }

        guard requiresPrivilegedCore else {
            return try await startViaFallback(configuration: configuration, ports: ports)
        }

        try await requireHelperAvailability()
        if Task.isCancelled { throw .cancelled }
        return try await startViaHelper(configuration: configuration, ports: ports)
    }

    public func stop() async {
        await takeTurn()
        defer { endTurn() }
        await stopActiveBackend()
    }

    // MARK: - Turn Serialization

    private func takeTurn() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func endTurn() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }

    // MARK: - Backend Selection & Lifecycle

    private func requireHelperAvailability() async throws(CoreProcessError) {
        let status = await helperClient.registrationStatus()
        if Task.isCancelled { throw .cancelled }
        switch status {
        case .enabled:
            break
        case .requiresApproval:
            throw .helperUnavailable(.notApproved)
        case .notRegistered, .notFound:
            throw .helperUnavailable(.unavailable)
        }

        let pingInfo: HelperPingInfo
        do {
            pingInfo = try await helperClient.ping()
        } catch {
            if Task.isCancelled { throw .cancelled }
            throw .helperUnavailable(error)
        }
        if Task.isCancelled { throw .cancelled }
        guard pingInfo.protocolVersion == HelperIdentity.protocolVersion else {
            throw .helperUnavailable(
                .invalidResponse(
                    "helper protocol version \(pingInfo.protocolVersion), expected \(HelperIdentity.protocolVersion)"))
        }
        if let expectedHostAppBundlePath, pingInfo.hostAppBundlePath != expectedHostAppBundlePath {
            throw .helperUnavailable(
                .invalidResponse(
                    "helper belongs to \(pingInfo.hostAppBundlePath ?? "<nil>"), expected \(expectedHostAppBundlePath)")
            )
        }
    }

    private func startViaFallback(
        configuration: String,
        ports: CorePorts
    ) async throws(CoreProcessError) -> any MihomoClient {
        let client = try await fallback.start(configuration: configuration, ports: ports)
        activeBackend = .fallback
        return client
    }

    private func startViaHelper(
        configuration: String,
        ports: CorePorts
    ) async throws(CoreProcessError) -> any MihomoClient {
        let manager = FileManager.default
        guard manager.isExecutableFile(atPath: coreBinaryURL.path) else {
            throw .missing(.core, path: coreBinaryURL.path)
        }

        let resolvedPath: String
        do {
            resolvedPath = try Self.realPath(coreBinaryURL)
        } catch {
            throw .launchFailed("cannot resolve core binary path: \(error)")
        }

        let binarySHA256 = try resolveCoreBinarySHA256(atPath: resolvedPath)

        for (port, use) in [(ports.mixed, CoreProcessError.PortUse.mixed), (ports.controller, .controller)] {
            if await portTakenCheck(port) {
                throw .portInUse(port: port, use: use)
            }
        }

        let secret = secretGenerator()
        let startInfo: HelperStartCoreInfo
        do {
            startInfo = try await helperClient.startCore(
                binaryPath: resolvedPath,
                binarySHA256: binarySHA256,
                configData: Data(configuration.utf8),
                ports: ports,
                secret: secret
            )
        } catch let error {
            if case .remoteError(let code, _) = error {
                if code == HelperErrorCode.mixedPortInUse.rawValue {
                    throw .portInUse(port: ports.mixed, use: .mixed)
                }
                if code == HelperErrorCode.controllerPortInUse.rawValue {
                    throw .portInUse(port: ports.controller, use: .controller)
                }
            }
            // Best-effort cleanup in case the helper started the core right around a timeout or interruption.
            try? await helperClient.stopCore()
            if Task.isCancelled { throw .cancelled }
            throw .helperUnavailable(error)
        }

        activeBackend = .helper(pid: startInfo.pid)
        let client = makeClient(ports.controller, secret)
        try await waitUntilReady(
            client: client,
            ports: ports,
            forwardingMarkerPath: startInfo.forwardingMarkerPath
        )
        return client
    }

    private func stopActiveBackend() async {
        let current = activeBackend
        activeBackend = .none
        switch current {
        case .none:
            return
        case .helper:
            do {
                try await helperClient.stopCore()
            } catch {
                Log.runtime.warning("helper stopCore failed: \(String(describing: error), privacy: .public)")
            }
        case .fallback:
            await fallback.stop()
        }
    }

    // MARK: - Readiness

    private func waitUntilReady(
        client: any MihomoClient,
        ports: CorePorts,
        forwardingMarkerPath: String?
    ) async throws(CoreProcessError) {
        let deadline = ContinuousClock.now + readyTimeout
        var problem = "the checks did not finish before the deadline"
        while true {
            let result = await runReadinessRound(
                client: client,
                ports: ports,
                forwardingMarkerPath: forwardingMarkerPath,
                until: deadline
            )
            if Task.isCancelled {
                await stopActiveBackend()
                throw .cancelled
            }
            switch result {
            case .ready:
                return
            case .notReady(let reason):
                problem = reason
            case .outOfTime:
                break
            }
            if ContinuousClock.now >= deadline {
                await stopActiveBackend()
                throw .notReady(reason: problem, log: [])
            }
            await Self.pause()
        }
    }

    private enum Readiness: Sendable {
        case ready
        case notReady(String)
        case outOfTime
    }

    private func runReadinessRound(
        client: any MihomoClient,
        ports: CorePorts,
        forwardingMarkerPath: String?,
        until deadline: ContinuousClock.Instant
    ) async -> Readiness {
        let expectedVersion = self.expectedVersion
        let portReadyCheck = self.controllerPortReadyCheck
        let handshakeCheck = self.socks5HandshakeCheck
        return await withTaskGroup(of: Readiness.self) { group in
            group.addTask {
                guard await portReadyCheck(ports.controller) else {
                    return .notReady(
                        "the controller does not answer (port \(ports.controller) is not accepting connections)")
                }
                do {
                    let reported = try await client.version().version
                    guard reported == expectedVersion else {
                        return .notReady("the core reports version \(reported), not \(expectedVersion)")
                    }
                    _ = try await client.configs()
                } catch {
                    return .notReady("the controller does not answer: \(error)")
                }
                guard await handshakeCheck(ports.mixed, deadline) else {
                    return .notReady("the mixed port \(ports.mixed) does not complete a SOCKS5 handshake")
                }
                if let forwardingMarkerPath, !FileManager.default.fileExists(atPath: forwardingMarkerPath) {
                    return .notReady("the core has not run its post-up command, so it does not forward traffic yet")
                }
                return .ready
            }
            group.addTask {
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                } catch {
                    // Cancelled when checks complete first or task cancels.
                }
                return .outOfTime
            }
            let first = await group.next() ?? .outOfTime
            group.cancelAll()
            return first
        }
    }

    // MARK: - Helpers

    public static func generateSecret() -> String {
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    }

    private func resolveCoreBinarySHA256(atPath resolvedPath: String) throws(CoreProcessError) -> String {
        var st = stat()
        let hasStat = Darwin.lstat(resolvedPath, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
        if hasStat,
            let cached = cachedBinaryHash,
            cached.path == resolvedPath,
            cached.device == st.st_dev,
            cached.inode == st.st_ino,
            cached.size == st.st_size,
            cached.mtimeSec == st.st_mtimespec.tv_sec,
            cached.mtimeNsec == st.st_mtimespec.tv_nsec
        {
            return cached.sha256
        }

        let digest: String
        switch BinaryIntegrityVerifier.computeSHA256(atPath: resolvedPath) {
        case .success(let computed):
            digest = computed
        case .failure(let error):
            throw .launchFailed("cannot hash core binary at \(resolvedPath): \(error)")
        }
        if hasStat {
            cachedBinaryHash = BinaryHashCache(
                path: resolvedPath,
                device: st.st_dev,
                inode: st.st_ino,
                size: st.st_size,
                mtimeSec: st.st_mtimespec.tv_sec,
                mtimeNsec: st.st_mtimespec.tv_nsec,
                sha256: digest
            )
        } else {
            cachedBinaryHash = nil
        }
        return digest
    }

    private static func realPath(_ url: URL) throws -> String {
        guard let resolved = Darwin.realpath(url.path, nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.free(resolved) }
        return String(cString: resolved)
    }

    private static func pause() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) {
                continuation.resume()
            }
        }
    }

    @concurrent
    public static func defaultPortTaken(_ port: UInt16) async -> Bool {
        Loopback.isTaken(port)
    }

    @concurrent
    public static func defaultControllerPortReady(_ port: UInt16) async -> Bool {
        Loopback.isAccepting(port)
    }

    @concurrent
    private static func allocatePort(excluding port: UInt16) async -> UInt16? {
        Loopback.allocateAvailablePort(excluding: port)
    }

    @concurrent
    public static func defaultHandshakes(_ port: UInt16, until deadline: ContinuousClock.Instant) async -> Bool {
        Loopback.handshakesSOCKS5(port, within: max(.milliseconds(1), min(.seconds(1), deadline - .now)))
    }
}
