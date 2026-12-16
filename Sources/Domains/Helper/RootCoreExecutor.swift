import Darwin
import Dispatch
import Foundation
import os

/// Bridges `Process.terminationHandler` to async Swift continuations without polling.
final class ProcessExitWaiter: Sendable {
    private struct State {
        var exitStatus: Int32?
        var waiters: [UUID: @Sendable (Int32) -> Void] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var hasExited: Bool {
        state.withLock { $0.exitStatus != nil }
    }

    var exitStatus: Int32? {
        state.withLock { $0.exitStatus }
    }

    func markExited(status: Int32) {
        let waiters = state.withLock { current -> [@Sendable (Int32) -> Void] in
            guard current.exitStatus == nil else { return [] }
            current.exitStatus = status
            let pending = Array(current.waiters.values)
            current.waiters.removeAll()
            return pending
        }
        for notify in waiters {
            notify(status)
        }
    }

    /// Waits for `terminationHandler` to fire, returning the exit status or `nil` if `timeout` elapses first.
    func wait(timeout: Duration) async -> Int32? {
        if let status = exitStatus {
            return status
        }
        return await withCheckedContinuation { continuation in
            let waiterID = UUID()
            let slot = OSAllocatedUnfairLock<CheckedContinuation<Int32?, Never>?>(initialState: continuation)
            let stateLock = self.state
            let timeoutTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

            let finish: @Sendable (Int32?) -> Void = { result in
                let pending = slot.withLock { current -> CheckedContinuation<Int32?, Never>? in
                    let value = current
                    current = nil
                    return value
                }
                guard let pending else { return }
                timeoutTask.withLock { task in
                    task?.cancel()
                    task = nil
                }
                stateLock.withLock { current in
                    _ = current.waiters.removeValue(forKey: waiterID)
                }
                pending.resume(returning: result)
            }

            let alreadyExited = stateLock.withLock { current -> Int32? in
                if let status = current.exitStatus {
                    return status
                }
                current.waiters[waiterID] = { status in
                    finish(status)
                }
                return nil
            }

            if let alreadyExited {
                finish(alreadyExited)
                return
            }

            let timer = Task {
                do {
                    try await Task.sleep(for: timeout)
                    finish(nil)
                } catch {
                    // Cancelled when terminationHandler fired before timeout.
                }
            }
            let shouldCancel = slot.withLock { $0 == nil }
            if shouldCancel {
                timer.cancel()
            } else {
                timeoutTask.withLock { $0 = timer }
            }
        }
    }
}

/// Serialized root core lifecycle manager executed inside `NetworkHelper`.
///
/// Guarantees:
/// - Only one core process runs at a time; starting while running stops the previous core first.
/// - Binary integrity is verified in a single pass by streaming the `O_NOFOLLOW` source fd into a
///   `0700` staged file inside `0700` `runtimeDirectory`, checking constant-time SHA-256, code
///   signature, and bounded `-v` version probe strictly on that staged file (zero TOCTOU window).
/// - Environment is stripped to `PATH` and `CLASH_OVERRIDE_SECRET` only; config is passed over
///   stdin off-actor with `O_NONBLOCK` + `poll(POLLOUT)` under a strict bounded deadline.
/// - Exit waiting uses `Process.terminationHandler` (no polling loops) and escalates `SIGTERM` -> `SIGKILL`.
/// - `stopCore` waits for both ports (`mixedPort`, `controllerPort`) to release on `127.0.0.1` before returning.
public actor RootCoreExecutor {
    public typealias CommandBuilder =
        @Sendable (_ binaryPath: String, _ coreHomePath: String, _ forwardingMarkerPath: String)
        -> (executableURL: URL, arguments: [String])
    public typealias PortInUseProbe = @Sendable (_ port: UInt16) -> Bool

    public static let geoFiles = ["geoip.metadb", "GeoSite.dat", "GeoIP.dat"]

    private struct ExitMonitorState: Sendable {
        var armed = false
        var intentionalStop = false
        var exited = false
        var exitStatus: Int32?
        var callbackFired = false
    }

    private struct SourceBinaryFingerprint: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    private struct ReusableStagedBinary: Sendable {
        let sourceBinaryPath: String
        let sourceFingerprint: SourceBinaryFingerprint
        let verifiedBinary: VerifiedBinary
    }

    private struct RunningCore {
        let process: Process
        let pid: pid_t
        let executablePath: String
        let stagedBinaryPath: String
        let sourceBinaryPath: String
        let sourceFingerprint: SourceBinaryFingerprint?
        let verifiedBinary: VerifiedBinary
        let mixedPort: UInt16
        let controllerPort: UInt16
        let exitWaiter: ProcessExitWaiter
        let exitMonitor: OSAllocatedUnfairLock<ExitMonitorState>
        let log: HelperCoreLog
    }

    private struct PIDRecord {
        let pid: pid_t
        let executablePath: String
    }

    private enum StdinWriteOutcome: Sendable {
        case success
        case timedOut
        case cancelled
        case brokenPipe
        case failed(Int32)
    }

    private let layout: HelperPaths.Layout
    private let geoSourceDirectory: URL?
    private let requireGeoFiles: Bool
    private let verifier: BinaryIntegrityVerifier
    private let commandBuilder: CommandBuilder
    private let portInUseProbe: PortInUseProbe
    private let stdinWriteTimeout: Duration
    private let gracefulStopTimeout: Duration
    private let killSettleTimeout: Duration
    private let logDrainTimeout: Duration
    private let portReleaseTimeout: Duration
    private let portReleasePollInterval: Duration
    private let logLimitBytes: UInt64
    private nonisolated let onUnexpectedExitLock: OSAllocatedUnfairLock<(@Sendable () async -> Void)?>

    private var running: RunningCore?
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(
        layout: HelperPaths.Layout = HelperPaths.Layout(),
        hostAppBundlePath: String? = nil,
        geoSourceDirectory: URL? = nil,
        requireGeoFiles: Bool = false,
        verifier: BinaryIntegrityVerifier = BinaryIntegrityVerifier(),
        commandBuilder: CommandBuilder? = nil,
        portInUseProbe: @escaping PortInUseProbe = HelperLoopback.isPortInUse,
        stdinWriteTimeout: Duration = .seconds(5),
        gracefulStopTimeout: Duration = .seconds(5),
        killSettleTimeout: Duration = .seconds(2),
        logDrainTimeout: Duration = .seconds(2),
        portReleaseTimeout: Duration = .seconds(3),
        portReleasePollInterval: Duration = .milliseconds(25),
        logLimitBytes: UInt64 = 5 * 1024 * 1024,
        onUnexpectedExit: (@Sendable () async -> Void)? = nil
    ) {
        self.layout = layout
        if let geoSourceDirectory {
            self.geoSourceDirectory = geoSourceDirectory
        } else if let hostAppBundlePath, !hostAppBundlePath.isEmpty {
            self.geoSourceDirectory = URL(fileURLWithPath: hostAppBundlePath, isDirectory: true)
                .appendingPathComponent("Contents/Resources/Geo", isDirectory: true)
        } else {
            self.geoSourceDirectory = nil
        }
        self.requireGeoFiles = requireGeoFiles
        self.verifier = verifier
        self.commandBuilder =
            commandBuilder
            ?? { binaryPath, coreHomePath, forwardingMarkerPath in
                (
                    URL(fileURLWithPath: binaryPath),
                    [
                        "-d", coreHomePath,
                        "-f", "-",
                        "-post-up", "touch \(Self.shellQuoted(forwardingMarkerPath))",
                    ]
                )
            }
        self.portInUseProbe = portInUseProbe
        self.stdinWriteTimeout = stdinWriteTimeout
        self.gracefulStopTimeout = gracefulStopTimeout
        self.killSettleTimeout = killSettleTimeout
        self.logDrainTimeout = logDrainTimeout
        self.portReleaseTimeout = portReleaseTimeout
        self.portReleasePollInterval = portReleasePollInterval
        self.logLimitBytes = logLimitBytes
        self.onUnexpectedExitLock = OSAllocatedUnfairLock(initialState: onUnexpectedExit)
    }

    /// Installs or replaces the unexpected-exit handler invoked when a running child core process
    /// exits outside of an intentional `stopCore()` or `startCore()` restart.
    public nonisolated func setOnUnexpectedExit(_ handler: (@Sendable () async -> Void)?) {
        onUnexpectedExitLock.withLock { $0 = handler }
    }

    internal nonisolated var currentOnUnexpectedExit: (@Sendable () async -> Void)? {
        onUnexpectedExitLock.withLock { $0 }
    }

    public var currentPID: Int32? {
        guard let running, !running.exitWaiter.hasExited else { return nil }
        return running.pid
    }

    /// Terminates any verified orphaned root core process and removes leftover staged binaries
    /// left behind by a prior helper crash before client commands are accepted.
    public func recoverOnStartup() async {
        await takeTurn()
        defer { endTurn() }
        await cleanupOrphanedCore()
        cleanupStagedBinaries()
    }

    public func startCore(
        _ request: StartCoreRequest,
        resolvedBinaryPath: String
    ) async -> HelperResponse<StartCoreReply> {
        await takeTurn()
        defer { endTurn() }

        let reusableCandidate: ReusableStagedBinary? =
            if let active = running,
                let fingerprint = active.sourceFingerprint,
                active.sourceBinaryPath == resolvedBinaryPath,
                Self.constantTimeEqual(active.verifiedBinary.sha256, request.coreBinarySHA256.lowercased()),
                Self.statRegularFileNoFollow(atPath: resolvedBinaryPath) == fingerprint
            {
                ReusableStagedBinary(
                    sourceBinaryPath: active.sourceBinaryPath,
                    sourceFingerprint: fingerprint,
                    verifiedBinary: active.verifiedBinary
                )
            } else {
                nil
            }

        let stopResult = await stopRunningCore(preserveStagedBinary: reusableCandidate != nil)
        guard stopResult.isSuccess else {
            if running == nil, let reusableCandidate {
                removeStagedBinary(atPath: reusableCandidate.verifiedBinary.path)
            }
            return .failure(
                code: .coreFailed,
                message: stopResult.error?.message ?? "Previous core process failed to terminate"
            )
        }
        await cleanupOrphanedCore()

        let preservedVerified: VerifiedBinary? =
            if let reusableCandidate,
                Self.canReuseStagedBinary(
                    reusableCandidate,
                    forSourcePath: resolvedBinaryPath,
                    expectedSHA256: request.coreBinarySHA256
                )
            {
                reusableCandidate.verifiedBinary
            } else {
                nil
            }

        if let preservedVerified {
            cleanupStagedBinaries(preservingPath: preservedVerified.path)
        } else {
            if let reusableCandidate {
                removeStagedBinary(atPath: reusableCandidate.verifiedBinary.path)
            }
            cleanupStagedBinaries()
        }

        guard let mixedPort = UInt16(exactly: request.mixedPort),
            let controllerPort = UInt16(exactly: request.controllerPort)
        else {
            if let preservedVerified {
                removeStagedBinary(atPath: preservedVerified.path)
            }
            return .failure(code: .invalidRequest, message: "Ports out of UInt16 range")
        }

        do {
            try prepareStagingDirectory()
        } catch {
            if let preservedVerified {
                removeStagedBinary(atPath: preservedVerified.path)
            }
            Log.helper.error("Failed to prepare helper staging directory: \(error, privacy: .public)")
            return .failure(code: .coreFailed, message: "Failed to prepare helper staging directory: \(error)")
        }

        let verified: VerifiedBinary
        let sourceFingerprint: SourceBinaryFingerprint?
        if let preservedVerified {
            verified = preservedVerified
            sourceFingerprint = reusableCandidate?.sourceFingerprint
        } else {
            let capturedFingerprint = Self.statRegularFileNoFollow(atPath: resolvedBinaryPath)
            let verifier = self.verifier
            let stagingDir = self.layout.runtimeDirectory
            let verification = await Self.runOffActor {
                verifier.verify(
                    path: resolvedBinaryPath,
                    expectedSHA256: request.coreBinarySHA256,
                    stagingDirectory: stagingDir
                )
            }

            switch verification {
            case .success(let binary):
                verified = binary
                let afterFingerprint = Self.statRegularFileNoFollow(atPath: resolvedBinaryPath)
                sourceFingerprint = capturedFingerprint == afterFingerprint ? capturedFingerprint : nil
            case .failure(let error):
                Log.helper.error(
                    "Binary verification failed for \(resolvedBinaryPath, privacy: .public): \(String(describing: error), privacy: .public)"
                )
                return .failure(code: .coreFailed, message: "Binary verification failed: \(error)")
            }
        }

        var stagedBinaryOwnedByRunning = false
        defer {
            if !stagedBinaryOwnedByRunning {
                removeStagedBinary(atPath: verified.path)
            }
        }

        if await checkPortInUse(mixedPort) {
            return .failure(code: .mixedPortInUse, message: "Mixed port \(mixedPort) is already in use")
        }
        if await checkPortInUse(controllerPort) {
            return .failure(code: .controllerPortInUse, message: "Controller port \(controllerPort) is already in use")
        }

        do {
            try prepareWorkingDirectories()
        } catch {
            Log.helper.error("Failed to prepare helper working directory: \(error, privacy: .public)")
            return .failure(code: .coreFailed, message: "Failed to prepare helper working directory: \(error)")
        }

        let outputPipe = Pipe()
        let inputPipe = Pipe()
        let (outputReader, outputWriter) = (outputPipe.fileHandleForReading, outputPipe.fileHandleForWriting)
        let (inputReader, inputWriter) = (inputPipe.fileHandleForReading, inputPipe.fileHandleForWriting)

        let log: HelperCoreLog
        do {
            log = try HelperCoreLog(
                directory: layout.logsDirectory,
                output: outputReader,
                limit: logLimitBytes
            )
        } catch {
            Self.closeHandles([outputReader, outputWriter, inputReader, inputWriter])
            return .failure(code: .coreFailed, message: "Failed to open core.log: \(error)")
        }

        let forwardingMarkerPath = layout.forwardingMarkerURL.path
        let command = commandBuilder(verified.path, layout.runtimeDirectory.path, forwardingMarkerPath)
        let process = Process()
        process.executableURL = command.executableURL
        process.arguments = command.arguments
        process.currentDirectoryURL = layout.runtimeDirectory
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "CLASH_OVERRIDE_SECRET": request.controllerSecret,
        ]
        process.standardOutput = outputWriter
        process.standardError = outputWriter
        process.standardInput = inputReader

        let exitWaiter = ProcessExitWaiter()
        let exitMonitor = OSAllocatedUnfairLock(initialState: ExitMonitorState())
        process.terminationHandler = { [weak self] finished in
            let raw = finished.terminationStatus
            let status = finished.terminationReason == .uncaughtSignal ? 128 + raw : raw
            let terminatedPID = finished.processIdentifier
            exitWaiter.markExited(status: status)
            let shouldNotify = exitMonitor.withLock { state -> Bool in
                state.exited = true
                state.exitStatus = status
                guard state.armed, !state.intentionalStop, !state.callbackFired else {
                    return false
                }
                state.callbackFired = true
                return true
            }
            if shouldNotify {
                Task { [weak self] in
                    await self?.handleUnexpectedProcessExit(
                        pid: terminatedPID,
                        status: status,
                        exitMonitor: exitMonitor
                    )
                }
            }
        }

        do {
            try process.run()
        } catch {
            Self.closeHandles([outputWriter, inputReader, inputWriter])
            _ = await log.waitUntilFinished(timeout: logDrainTimeout)
            return .failure(code: .coreFailed, message: "Failed to launch core process: \(error)")
        }

        let pid = process.processIdentifier
        Self.closeHandles([outputWriter, inputReader])

        let active = RunningCore(
            process: process,
            pid: pid,
            executablePath: verified.path,
            stagedBinaryPath: verified.path,
            sourceBinaryPath: resolvedBinaryPath,
            sourceFingerprint: sourceFingerprint,
            verifiedBinary: verified,
            mixedPort: mixedPort,
            controllerPort: controllerPort,
            exitWaiter: exitWaiter,
            exitMonitor: exitMonitor,
            log: log
        )
        running = active
        stagedBinaryOwnedByRunning = true

        do {
            try writePIDRecord(PIDRecord(pid: pid, executablePath: verified.path))
        } catch {
            Self.closeHandles([inputWriter])
            _ = await stopRunningCore()
            return .failure(code: .coreFailed, message: "Failed to record core PID: \(error)")
        }

        let stdinOutcome = await Self.writeStdinBounded(
            handle: inputWriter,
            data: request.configData,
            timeout: stdinWriteTimeout
        )
        Self.closeHandles([inputWriter])

        switch stdinOutcome {
        case .success:
            break
        case .timedOut:
            Log.helper.error(
                "Timed out writing config over stdin to root core pid=\(pid, privacy: .public)"
            )
            _ = await stopRunningCore()
            return .failure(code: .coreFailed, message: "Timed out writing config over stdin")
        case .cancelled:
            _ = await stopRunningCore()
            return .failure(code: .coreFailed, message: "Cancelled while writing config over stdin")
        case .brokenPipe, .failed:
            if !process.isRunning || exitWaiter.hasExited {
                if let status = await exitWaiter.wait(timeout: killSettleTimeout) {
                    self.running = nil
                    _ = await log.waitUntilFinished(timeout: logDrainTimeout)
                    removePIDRecord()
                    removeForwardingMarker()
                    removeStagedBinary(atPath: active.stagedBinaryPath)
                    let tail = log.tail().joined(separator: " | ")
                    return .failure(
                        code: .coreFailed,
                        message: "Core exited immediately (status \(status)) while receiving config: \(tail)"
                    )
                }
            }
            _ = await stopRunningCore()
            let detail: String =
                switch stdinOutcome {
                case .brokenPipe:
                    "EPIPE"
                case .failed(let code):
                    "errno \(code)"
                case .success, .timedOut, .cancelled:
                    "unknown"
                }
            return .failure(code: .coreFailed, message: "Failed to write config over stdin: \(detail)")
        }

        let alreadyExitedStatus: Int32? = exitMonitor.withLock { state in
            if state.exited {
                return state.exitStatus
            }
            state.armed = true
            return nil
        }
        if let status = alreadyExitedStatus {
            self.running = nil
            _ = await log.waitUntilFinished(timeout: logDrainTimeout)
            removePIDRecord()
            removeForwardingMarker()
            removeStagedBinary(atPath: active.stagedBinaryPath)
            let tail = log.tail().joined(separator: " | ")
            return .failure(
                code: .coreFailed,
                message: "Core exited immediately (status \(status)): \(tail)"
            )
        }

        Log.helper.notice("Started root core pid=\(pid, privacy: .public) controllerPort=\(controllerPort)")
        return .ok(
            StartCoreReply(
                pid: pid,
                controllerPort: request.controllerPort,
                forwardingMarkerPath: forwardingMarkerPath
            )
        )
    }

    public func stopCore() async -> HelperResponse<HelperAck> {
        await takeTurn()
        defer { endTurn() }

        let result = await stopRunningCore()
        await cleanupOrphanedCore()
        removeForwardingMarker()
        cleanupStagedBinaries()
        return result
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

    // MARK: - Stop Lifecycle

    private func handleUnexpectedProcessExit(
        pid: pid_t,
        status: Int32,
        exitMonitor: OSAllocatedUnfairLock<ExitMonitorState>
    ) async {
        let callbackToInvoke: (@Sendable () async -> Void)? = await {
            await takeTurn()
            defer { endTurn() }

            guard exitMonitor.withLock({ !$0.intentionalStop }) else {
                return nil
            }

            if let active = running, active.pid == pid {
                running = nil
                _ = await active.log.waitUntilFinished(timeout: logDrainTimeout)
                removePIDRecord()
                removeForwardingMarker()
                removeStagedBinary(atPath: active.stagedBinaryPath)
            }

            Log.helper.error(
                "Root core pid=\(pid, privacy: .public) exited unexpectedly (status \(status, privacy: .public))"
            )
            return onUnexpectedExitLock.withLock { $0 }
        }()

        if let callbackToInvoke {
            await callbackToInvoke()
        }
    }

    private func stopRunningCore(preserveStagedBinary: Bool = false) async -> HelperResponse<HelperAck> {
        guard let active = running else {
            return .ok(HelperAck())
        }

        active.exitMonitor.withLock { $0.intentionalStop = true }

        if !active.exitWaiter.hasExited {
            _ = Darwin.kill(active.pid, SIGTERM)
            let gracefulStatus = await active.exitWaiter.wait(timeout: gracefulStopTimeout)
            if gracefulStatus == nil {
                Log.helper.warning(
                    "Root core pid=\(active.pid, privacy: .public) did not exit after SIGTERM; escalating to SIGKILL"
                )
                _ = Darwin.kill(active.pid, SIGKILL)
                _ = await active.exitWaiter.wait(timeout: killSettleTimeout)
            }
        }

        _ = await active.log.waitUntilFinished(timeout: logDrainTimeout)

        let exited = active.exitWaiter.hasExited || !Self.isAlive(active.pid)
        if exited {
            running = nil
            removePIDRecord()
            removeForwardingMarker()
            if !preserveStagedBinary {
                removeStagedBinary(atPath: active.stagedBinaryPath)
            }
        } else {
            // Keep `running` populated so subsequent startCore/stopCore calls still track this process.
            Log.helper.error("Root core pid=\(active.pid, privacy: .public) still alive after SIGKILL")
            return .failure(code: .coreFailed, message: "Core process \(active.pid) did not terminate after SIGKILL")
        }

        let portsReleased = await waitUntilPortsFree(mixedPort: active.mixedPort, controllerPort: active.controllerPort)
        if !portsReleased {
            Log.helper.error(
                "Ports \(active.mixedPort, privacy: .public)/\(active.controllerPort, privacy: .public) remained bound after core exit"
            )
            return .failure(
                code: .coreFailed,
                message: "Ports (\(active.mixedPort), \(active.controllerPort)) did not release in time"
            )
        }

        return .ok(HelperAck())
    }

    private func arePortsFree(mixedPort: UInt16, controllerPort: UInt16) async -> Bool {
        if await checkPortInUse(mixedPort) { return false }
        if await checkPortInUse(controllerPort) { return false }
        return true
    }

    private func waitUntilPortsFree(mixedPort: UInt16, controllerPort: UInt16) async -> Bool {
        if await arePortsFree(mixedPort: mixedPort, controllerPort: controllerPort) {
            return true
        }
        let deadlineNanos =
            DispatchTime.now().uptimeNanoseconds + Self.uint64Nanoseconds(from: portReleaseTimeout)
        let pollNanos = max(UInt64(1_000_000), Self.uint64Nanoseconds(from: portReleasePollInterval))

        while DispatchTime.now().uptimeNanoseconds < deadlineNanos {
            await Self.delay(nanoseconds: pollNanos)
            if await arePortsFree(mixedPort: mixedPort, controllerPort: controllerPort) {
                return true
            }
        }
        return await arePortsFree(mixedPort: mixedPort, controllerPort: controllerPort)
    }

    // MARK: - Working Directory, Staging & GEO Data

    private func prepareStagingDirectory() throws {
        try Self.ensureDirectoryNoFollow(at: layout.rootDirectory, mode: 0o755)
        try Self.ensureDirectoryNoFollow(at: layout.runtimeDirectory, mode: 0o700)
    }

    private func prepareWorkingDirectories() throws {
        try prepareStagingDirectory()
        try Self.ensureDirectoryNoFollow(at: layout.stateDirectory, mode: 0o755)
        try Self.ensureDirectoryNoFollow(at: layout.logsDirectory, mode: 0o750)
        removeForwardingMarker()

        guard let geoSourceDirectory else {
            if requireGeoFiles {
                throw CocoaError(.fileNoSuchFile)
            }
            return
        }

        for name in Self.geoFiles {
            let source = geoSourceDirectory.appendingPathComponent(name, isDirectory: false)
            let destination = layout.runtimeDirectory.appendingPathComponent(name, isDirectory: false)
            try copyGeoFileNoFollow(from: source, to: destination, name: name)
        }
    }

    private func copyGeoFileNoFollow(from source: URL, to destination: URL, name: String) throws {
        let srcFD = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard srcFD >= 0 else {
            if errno == ENOENT {
                if requireGeoFiles {
                    throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: source.path])
                }
                return
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(srcFD) }

        var srcStat = stat()
        guard Darwin.fstat(srcFD, &srcStat) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (srcStat.st_mode & S_IFMT) == S_IFREG else {
            throw POSIXError(.EINVAL)
        }

        var dstStat = stat()
        if Darwin.lstat(destination.path, &dstStat) == 0 {
            let dstType = dstStat.st_mode & S_IFMT
            if dstType == S_IFLNK {
                throw POSIXError(.ELOOP)
            }
            guard dstType == S_IFREG else {
                throw POSIXError(.EINVAL)
            }
            if Self.compareTimespec(srcStat.st_mtimespec, dstStat.st_mtimespec) <= 0 {
                return
            }
        } else if errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let staging = layout.runtimeDirectory.appendingPathComponent(
            ".\(name)-\(UUID().uuidString)", isDirectory: false)
        let dstFD = Darwin.open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard dstFD >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var stagedMoved = false
        defer {
            if !stagedMoved {
                _ = Darwin.unlink(staging.path)
            }
        }

        do {
            guard Darwin.fchmod(dstFD, 0o600) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = Darwin.read(srcFD, &buffer, buffer.count)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if count == 0 { break }
                let writeErr: Int32? = buffer.withUnsafeBytes { rawBuffer -> Int32? in
                    guard let base = rawBuffer.baseAddress else { return EIO }
                    var writtenTotal = 0
                    while writtenTotal < count {
                        let written = Darwin.write(dstFD, base.advanced(by: writtenTotal), count - writtenTotal)
                        if written < 0 {
                            if errno == EINTR { continue }
                            return errno
                        }
                        if written == 0 { return EIO }
                        writtenTotal += written
                    }
                    return nil
                }
                if let writeErr {
                    throw POSIXError(POSIXErrorCode(rawValue: writeErr) ?? .EIO)
                }
            }
            var times = [srcStat.st_atimespec, srcStat.st_mtimespec]
            _ = Darwin.futimens(dstFD, &times)
        } catch {
            _ = Darwin.close(dstFD)
            throw error
        }
        guard Darwin.close(dstFD) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        guard Darwin.rename(staging.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        stagedMoved = true
    }

    private static func ensureDirectoryNoFollow(at url: URL, mode: mode_t) throws {
        var dirStat = stat()
        if Darwin.lstat(url.path, &dirStat) == 0 {
            if (dirStat.st_mode & S_IFMT) == S_IFLNK {
                throw POSIXError(.ELOOP)
            }
            guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
                throw POSIXError(.ENOTDIR)
            }
        } else if errno == ENOENT {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: Int(mode)]
            )
            guard Darwin.lstat(url.path, &dirStat) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if (dirStat.st_mode & S_IFMT) == S_IFLNK {
                throw POSIXError(.ELOOP)
            }
            guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
                throw POSIXError(.ENOTDIR)
            }
        } else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        _ = Darwin.chmod(url.path, mode)
    }

    private static func compareTimespec(_ lhs: timespec, _ rhs: timespec) -> Int {
        if lhs.tv_sec != rhs.tv_sec {
            return lhs.tv_sec < rhs.tv_sec ? -1 : 1
        }
        if lhs.tv_nsec != rhs.tv_nsec {
            return lhs.tv_nsec < rhs.tv_nsec ? -1 : 1
        }
        return 0
    }

    private func removeStagedBinary(atPath path: String) {
        _ = Darwin.unlink(path)
    }

    private func cleanupStagedBinaries(preservingPath: String? = nil) {
        guard running == nil, readPIDRecord() == nil else { return }
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: layout.runtimeDirectory.path) else {
            return
        }
        let preservedCanonical = preservingPath.flatMap { path -> String? in
            guard let resolved = Darwin.realpath(path, nil) else { return path }
            defer { Darwin.free(resolved) }
            return String(cString: resolved)
        }
        for entry in entries where entry.hasPrefix(BinaryIntegrityVerifier.stagedBinaryPrefix) {
            let fullPath = layout.runtimeDirectory.appendingPathComponent(entry, isDirectory: false).path
            if let preservedCanonical {
                let candidateCanonical: String =
                    if let resolved = Darwin.realpath(fullPath, nil) {
                        {
                            defer { Darwin.free(resolved) }
                            return String(cString: resolved)
                        }()
                    } else {
                        fullPath
                    }
                if candidateCanonical == preservedCanonical {
                    continue
                }
            }
            _ = Darwin.unlink(fullPath)
        }
    }

    private static func statRegularFileNoFollow(atPath path: String) -> SourceBinaryFingerprint? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        return SourceBinaryFingerprint(
            device: st.st_dev,
            inode: st.st_ino,
            size: st.st_size,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec
        )
    }

    private static func canReuseStagedBinary(
        _ candidate: ReusableStagedBinary,
        forSourcePath resolvedBinaryPath: String,
        expectedSHA256: String
    ) -> Bool {
        guard resolvedBinaryPath == candidate.sourceBinaryPath,
            constantTimeEqual(candidate.verifiedBinary.sha256, expectedSHA256.lowercased()),
            statRegularFileNoFollow(atPath: resolvedBinaryPath) == candidate.sourceFingerprint
        else {
            return false
        }
        let fd = Darwin.open(candidate.verifiedBinary.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
            && st.st_uid == Darwin.geteuid()
            && (st.st_mode & 0o777) == 0o700
            && st.st_nlink == 1
            && st.st_dev == candidate.verifiedBinary.device
            && st.st_ino == candidate.verifiedBinary.inode
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var diff: UInt8 = 0
        for index in 0..<left.count {
            diff |= left[index] ^ right[index]
        }
        return diff == 0
    }

    private func removeForwardingMarker() {
        _ = Darwin.unlink(layout.forwardingMarkerURL.path)
    }

    // MARK: - Bounded Non-Blocking Stdin Delivery

    private static func writeStdinBounded(
        handle: FileHandle,
        data: Data,
        timeout: Duration
    ) async -> StdinWriteOutcome {
        guard !data.isEmpty else { return .success }
        let fd = handle.fileDescriptor
        let cancelled = OSAllocatedUnfairLock(initialState: Task.isCancelled)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let outcome = Self.writeAllNonBlocking(
                        fd: fd,
                        data: data,
                        timeout: timeout,
                        isCancelled: { cancelled.withLock { $0 } }
                    )
                    continuation.resume(returning: outcome)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private static func writeAllNonBlocking(
        fd: Int32,
        data: Data,
        timeout: Duration,
        isCancelled: () -> Bool
    ) -> StdinWriteOutcome {
        guard Darwin.fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else {
            return .failed(errno)
        }
        let currentFlags = Darwin.fcntl(fd, F_GETFL)
        guard currentFlags >= 0, Darwin.fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK) == 0 else {
            return .failed(errno)
        }

        let deadlineNanos = DispatchTime.now().uptimeNanoseconds + uint64Nanoseconds(from: timeout)
        return data.withUnsafeBytes { rawBuffer -> StdinWriteOutcome in
            guard let base = rawBuffer.baseAddress else { return .success }
            let total = rawBuffer.count
            var offset = 0

            while offset < total {
                if isCancelled() {
                    return .cancelled
                }
                let now = DispatchTime.now().uptimeNanoseconds
                if now >= deadlineNanos {
                    return .timedOut
                }
                let remainingNanos = deadlineNanos - now
                let sliceMs = Int32(min(UInt64(50), max(UInt64(1), (remainingNanos + 999_999) / 1_000_000)))
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = Darwin.poll(&pfd, 1, sliceMs)
                if ready < 0 {
                    if errno == EINTR { continue }
                    return .failed(errno)
                }
                if ready == 0 {
                    continue
                }
                if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0,
                    (pfd.revents & Int16(POLLOUT)) == 0
                {
                    return .brokenPipe
                }

                let written = Darwin.write(fd, base.advanced(by: offset), total - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 {
                    if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                        continue
                    }
                    if errno == EPIPE {
                        return .brokenPipe
                    }
                    return .failed(errno)
                } else {
                    return .failed(EIO)
                }
            }
            return .success
        }
    }

    // MARK: - PID Record & Orphan Cleanup

    private func writePIDRecord(_ record: PIDRecord) throws {
        let payload = Data("\(record.pid)\n\(record.executablePath)\n".utf8)
        try payload.write(to: layout.corePIDFileURL, options: .atomic)
    }

    private func readPIDRecord() -> PIDRecord? {
        let file = layout.corePIDFileURL
        guard FileManager.default.fileExists(atPath: file.path),
            let text = try? String(contentsOf: file, encoding: .utf8)
        else {
            return nil
        }
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count == 2, let pid = pid_t(lines[0]), pid > 0, lines[1].hasPrefix("/") else {
            return nil
        }
        return PIDRecord(pid: pid, executablePath: lines[1])
    }

    private func removePIDRecord() {
        _ = Darwin.unlink(layout.corePIDFileURL.path)
    }

    private func cleanupOrphanedCore() async {
        guard let record = readPIDRecord() else { return }
        guard record.pid != Darwin.getpid() else {
            removePIDRecord()
            return
        }
        guard let actualPath = Self.executablePath(of: record.pid),
            actualPath == record.executablePath,
            Self.parentPID(of: record.pid) == 1
        else {
            // PID reused by another binary, already exited, or owned by another live parent.
            if !Self.isAlive(record.pid) {
                removePIDRecord()
            }
            return
        }

        Log.helper.notice("Cleaning up orphaned core pid=\(record.pid, privacy: .public)")
        _ = Darwin.kill(record.pid, SIGTERM)
        let exitedGracefully = await Self.waitForExternalExit(pid: record.pid, timeout: killSettleTimeout)
        if !exitedGracefully {
            _ = Darwin.kill(record.pid, SIGKILL)
            _ = await Self.waitForExternalExit(pid: record.pid, timeout: killSettleTimeout)
        }
        if !Self.isAlive(record.pid) {
            removePIDRecord()
        }
    }

    // MARK: - Process Utilities

    private func checkPortInUse(_ port: UInt16) async -> Bool {
        let probe = portInUseProbe
        return await Self.runOffActor { probe(port) }
    }

    private static func runOffActor<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }

    private static func waitForExternalExit(pid: pid_t, timeout: Duration) async -> Bool {
        await runOffActor {
            let queue = Darwin.kqueue()
            guard queue >= 0 else { return !isAlive(pid) }
            defer { Darwin.close(queue) }

            var change = kevent(
                ident: UInt(pid),
                filter: Int16(EVFILT_PROC),
                flags: UInt16(EV_ADD | EV_ONESHOT | EV_RECEIPT),
                fflags: UInt32(NOTE_EXIT),
                data: 0,
                udata: nil
            )
            var receipt = kevent()
            guard kevent(queue, &change, 1, &receipt, 1, nil) == 1 else {
                return !isAlive(pid)
            }
            if receipt.data == Int(ESRCH) {
                return true
            }
            guard receipt.data == 0 else {
                return !isAlive(pid)
            }

            let (seconds, attoseconds) = timeout.components
            var spec = timespec(
                tv_sec: max(0, Int(seconds)),
                tv_nsec: max(0, Int(attoseconds / 1_000_000_000))
            )
            var event = kevent()
            return kevent(queue, nil, 0, &event, 1, &spec) == 1
        }
    }

    private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != SZOMB else {
            return nil
        }
        return pid_t(info.pbi_ppid)
    }

    private static func isAlive(_ pid: pid_t) -> Bool {
        Darwin.kill(pid, 0) == 0 || errno == EPERM
    }

    private static func closeHandles(_ handles: [FileHandle]) {
        for handle in handles {
            try? handle.close()
        }
    }

    private static func delay(nanoseconds: UInt64) async {
        let clamped = Int(min(nanoseconds, UInt64(Int.max)))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: DispatchTime.now() + .nanoseconds(clamped)
            ) {
                continuation.resume()
            }
        }
    }

    private static func uint64Nanoseconds(from duration: Duration) -> UInt64 {
        let (seconds, attoseconds) = duration.components
        guard seconds >= 0 else { return 0 }
        let secNanos = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
        guard !secNanos.overflow else { return UInt64.max }
        let subNanos = UInt64(max(0, attoseconds) / 1_000_000_000)
        let total = secNanos.partialValue.addingReportingOverflow(subNanos)
        return total.overflow ? UInt64.max : total.partialValue
    }
}
