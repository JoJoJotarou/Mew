import CryptoKit
import Darwin
import Dispatch
import Foundation
import Helper
import Mihomo
import Runtime
import os

/// Hybrid `CoreProcess` implementing D7:
///
/// - When the privileged helper is `.enabled` and responds to `ping()`, computes the SHA-256 of
///   the bundled core binary, generates a fresh 64-hex `CLASH_OVERRIDE_SECRET`, delegates launch to
///   `HelperClient.startCore(...)`, and runs controller + SOCKS5 + forwarding-marker readiness checks.
/// - When the helper is not `.enabled` or fails `ping()`, transparently falls back to the
///   unprivileged `fallback` `CoreProcess` (`LiveCoreProcess`).
/// - On `stop()`, stops whichever backend started the active core.
public actor HelperCoreProcess: CoreProcess {
    public enum ActiveBackend: Sendable, Equatable {
        case none
        case helper(pid: Int32)
        case fallback
    }

    public typealias PortTakenCheck = @Sendable (_ port: UInt16) async -> Bool
    public typealias ControllerPortReadyCheck = @Sendable (_ port: UInt16) async -> Bool
    public typealias SOCKS5HandshakeCheck =
        @Sendable (_ port: UInt16, _ deadline: ContinuousClock.Instant) async -> Bool
    public typealias SecretGenerator = @Sendable () -> String

    private let helperClient: any HelperClient
    private let fallback: any CoreProcess
    private let coreBinaryURL: URL
    private let expectedVersion: String
    private let readyTimeout: Duration
    private let makeClient: LiveCoreProcess.MakeClient
    private let portTakenCheck: PortTakenCheck
    private let controllerPortReadyCheck: ControllerPortReadyCheck
    private let socks5HandshakeCheck: SOCKS5HandshakeCheck
    private let secretGenerator: SecretGenerator

    public private(set) var activeBackend: ActiveBackend = .none
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(
        helperClient: any HelperClient,
        fallback: any CoreProcess,
        coreBinaryURL: URL,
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
        await takeTurn()
        defer { endTurn() }
        if Task.isCancelled { throw .cancelled }

        await stopActiveBackend()
        if Task.isCancelled { throw .cancelled }

        let shouldUseHelper = await probeHelperAvailability()
        if Task.isCancelled { throw .cancelled }

        if shouldUseHelper {
            return try await startViaHelper(configuration: configuration, ports: ports)
        }
        return try await startViaFallback(configuration: configuration, ports: ports)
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

    private func probeHelperAvailability() async -> Bool {
        let status = await helperClient.registrationStatus()
        guard status == .enabled else {
            Log.runtime.info(
                "Helper status is \(String(describing: status), privacy: .public); using unprivileged core fallback"
            )
            return false
        }
        do {
            _ = try await helperClient.ping()
            return true
        } catch {
            Log.runtime.warning(
                "Helper ping failed (\(String(describing: error), privacy: .public)); falling back to unprivileged core"
            )
            return false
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

        let binarySHA256: String
        switch BinaryIntegrityVerifier.computeSHA256(atPath: resolvedPath) {
        case .success(let digest):
            binarySHA256 = digest
        case .failure(let error):
            throw .launchFailed("cannot hash core binary at \(resolvedPath): \(error)")
        }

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
            throw .launchFailed("helper startCore failed: \(error)")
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
