import Darwin
import Foundation
import Mihomo
import Runtime
import os

/// Runs the bundled core as this user under `core-supervisor`, which ends the core when the
/// app exits however it exits. The core's home holds its caches, the GEO data copied from
/// the app, `logs/core.log`, and a record of the supervisor and the core (PID and executable
/// path), so the next start can end a core the supervisor left behind.
///
/// Starts and stops run one at a time, in the order they are called: a call made while
/// another is under way waits for it. Cancel a start's task to cut it short.
public actor LiveCoreProcess: CoreProcess {
    /// Builds the controller client for a port and secret; the app passes `LiveMihomoClient`.
    public typealias MakeClient = @Sendable (_ port: UInt16, _ secret: String) -> any MihomoClient
    typealias ControllerPortReadyCheck = @Sendable (_ port: UInt16) async -> Bool

    static let geoFiles = ["geoip.metadb", "GeoSite.dat", "GeoIP.dat"]
    static let supervisorRecord = "core-supervisor.pid"
    static let coreRecord = "core.pid"
    /// Written by the core's `-post-up` command, which it runs only once it forwards traffic.
    static let forwardingMarker = "core.forwarding"
    private static let stopTimeout: Duration = .seconds(5)
    /// How long a stop waits on what cannot be hurried: processes after SIGKILL, and the end
    /// of the log after both are gone.
    private static let settleTimeout: Duration = .seconds(2)

    private let core: URL
    private let supervisor: URL
    private let geoData: URL
    private let version: String
    private let home: URL
    private let readyTimeout: Duration
    private let makeClient: MakeClient
    private let controllerPortReadyCheck: ControllerPortReadyCheck
    private var running: Running?
    /// Whether a start or stop is under way; later calls wait in `waiting`, first come first.
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private struct Running {
        let supervisor: Process
        let log: CoreLog
        var core: pid_t?
    }

    /// A process a start ran, as its record in the home holds it.
    private struct Record {
        let pid: pid_t
        let executable: String
    }

    /// - Parameters:
    ///   - core: the mihomo executable, `Contents/Helpers/mihomo` in the app.
    ///   - supervisor: `Contents/Helpers/core-supervisor` in the app.
    ///   - geoData: the folder holding the bundled GEO data, `Contents/Resources/Geo`.
    ///   - version: the version the core must report, such as `v1.19.34`.
    ///   - home: the core's home (`-d`); created when missing.
    ///   - readyTimeout: how long a start waits for the core to become ready.
    public init(
        core: URL, supervisor: URL, geoData: URL, version: String, home: URL,
        readyTimeout: Duration = .seconds(10), makeClient: @escaping MakeClient
    ) {
        self.init(
            core: core,
            supervisor: supervisor,
            geoData: geoData,
            version: version,
            home: home,
            readyTimeout: readyTimeout,
            makeClient: makeClient,
            controllerPortReadyCheck: { port in await Self.isAccepting(port) }
        )
    }

    init(
        core: URL, supervisor: URL, geoData: URL, version: String, home: URL,
        readyTimeout: Duration = .seconds(10), makeClient: @escaping MakeClient,
        controllerPortReadyCheck: @escaping ControllerPortReadyCheck
    ) {
        self.core = core
        self.supervisor = supervisor
        self.geoData = geoData
        self.version = version
        self.home = home
        self.readyTimeout = readyTimeout
        self.makeClient = makeClient
        self.controllerPortReadyCheck = controllerPortReadyCheck
    }

    public nonisolated func allocateAvailablePort(excluding port: UInt16) async -> UInt16? {
        await Self.allocatePort(excluding: port)
    }

    public func start(configuration: String, ports: CorePorts) async throws(CoreProcessError) -> any MihomoClient {
        await takeTurn()
        defer { endTurn() }
        if Task.isCancelled { throw .cancelled }
        return try await launch(configuration: configuration, ports: ports)
    }

    public func stop() async {
        await takeTurn()
        defer { endTurn() }
        await stopRunning()
    }

    // MARK: - One call at a time

    /// The actor lets another call in at every `await`; without turns, a second start would
    /// find no core running yet and start one beside the first.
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

    // MARK: - Start

    private func launch(configuration: String, ports: CorePorts) async throws(CoreProcessError) -> any MihomoClient {
        await stopRunning()
        let manager = FileManager.default
        guard manager.isExecutableFile(atPath: core.path) else { throw .missing(.core, path: core.path) }
        guard manager.isExecutableFile(atPath: supervisor.path) else {
            throw .missing(.supervisor, path: supervisor.path)
        }
        for name in Self.geoFiles where !manager.fileExists(atPath: geoData.appending(path: name).path) {
            throw .missing(.geoData, path: geoData.appending(path: name).path)
        }
        let corePath: String
        let supervisorPath: String
        do {
            corePath = try Self.realPath(core)
            supervisorPath = try Self.realPath(supervisor)
        } catch {
            throw .launchFailed("cannot resolve the core's or the supervisor's path: \(error)")
        }
        await endOrphans()
        for (port, use) in [(ports.mixed, CoreProcessError.PortUse.mixed), (ports.controller, .controller)] {
            if await Self.isTaken(port) { throw .portInUse(port: port, use: use) }
        }
        do {
            try prepareHome()
        } catch {
            throw .launchFailed("cannot prepare the core's home \(home.path): \(error)")
        }

        let secret = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        let process = Process()
        process.executableURL = supervisor
        // The core opens its listeners before it loads providers, and closes every connection
        // they accept until it has; nothing on the controller tells when that ends, but the
        // -post-up command runs right after.
        let marker = home.appending(path: Self.forwardingMarker)
        process.arguments = [
            core.path, "-d", home.path, "-f", "-", "-post-up", "touch \(Self.shellQuoted(marker.path))",
        ]
        process.environment = ["PATH": "/usr/bin:/bin", "CLASH_OVERRIDE_SECRET": secret]
        // Passed as file handles, not pipes, so the copies here are this actor's to close:
        // the log ends only once the supervisor and the core hold the only write ends.
        let output = Pipe()
        let input = Pipe()
        let (outputReader, outputWriter) = (output.fileHandleForReading, output.fileHandleForWriting)
        let (inputReader, inputWriter) = (input.fileHandleForReading, input.fileHandleForWriting)
        process.standardOutput = outputWriter
        process.standardError = outputWriter
        process.standardInput = inputReader
        let logs = home.appending(path: "logs")
        let log: CoreLog
        do {
            log = try CoreLog(directory: logs, output: outputReader)
        } catch {
            Self.close([outputReader, outputWriter, inputReader, inputWriter])
            throw .launchFailed("cannot open the core's log in \(logs.path): \(error)")
        }
        do {
            try process.run()
        } catch {
            // The log owns the read end and ends once the write end closes.
            Self.close([outputWriter, inputReader, inputWriter])
            throw .launchFailed("cannot start \(supervisor.path): \(error)")
        }
        running = Running(supervisor: process, log: log)
        Self.close([outputWriter, inputReader])
        do {
            try write(Record(pid: process.processIdentifier, executable: supervisorPath), to: Self.supervisorRecord)
            // A core that exits before reading it all must not end the app with SIGPIPE.
            guard fcntl(inputWriter.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try inputWriter.write(contentsOf: Data(configuration.utf8))
            try inputWriter.close()
        } catch {
            Self.close([inputWriter])
            if !process.isRunning { throw await exited(process, log) }
            await stopRunning()
            throw .launchFailed("cannot hand the configuration to the core: \(error)")
        }

        let client = makeClient(ports.controller, secret)
        try await waitUntilReady(
            process,
            log,
            client: client,
            ports: ports,
            core: corePath
        )
        return client
    }

    private func stopRunning() async {
        guard var running else { return }
        self.running = nil
        running.core =
            running.core
            ?? childOf(running.supervisor.processIdentifier)
            ?? readRecord(Self.coreRecord).flatMap { Self.parent(of: $0) != nil ? $0.pid : nil }
        // Not Process.terminate(), which signals the supervisor's whole process group (the
        // core and anything it started too); the supervisor forwards TERM and escalates.
        if running.supervisor.isRunning {
            kill(running.supervisor.processIdentifier, SIGTERM)
        } else if let core = running.core, Self.isAlive(core) {
            kill(core, SIGTERM)
        }
        let gone = { [running] in !running.supervisor.isRunning && !Self.isAlive(running.core) }
        if !(await Self.waitUntil(Self.stopTimeout, gone)) {
            Log.runtime.error(
                "the core did not stop within \(Self.stopTimeout, privacy: .public); killing it and its supervisor")
            if running.supervisor.isRunning { kill(running.supervisor.processIdentifier, SIGKILL) }
            if let core = running.core, Self.isAlive(core) { kill(core, SIGKILL) }
            if !(await Self.waitUntil(Self.settleTimeout, gone)) {
                Log.runtime.error(
                    "the core or its supervisor still runs \(Self.settleTimeout, privacy: .public) after SIGKILL")
            }
        }
        await drain(running.log)
        if gone() {
            removeRunFiles()
        }
    }

    /// Waits a moment for the log to take the last lines.
    private func drain(_ log: CoreLog) async {
        if !(await Self.waitUntil(Self.settleTimeout) { log.isFinished }) {
            Log.runtime.error(
                "the core's output is still open \(Self.settleTimeout, privacy: .public) after it stopped; a process it started holds it"
            )
        }
    }

    // MARK: - Readiness

    private func waitUntilReady(
        _ process: Process, _ log: CoreLog, client: any MihomoClient, ports: CorePorts, core: String
    ) async throws(CoreProcessError) {
        let deadline = ContinuousClock.now + readyTimeout
        var problem = "the checks did not finish before the deadline"
        while true {
            if !process.isRunning { throw await exited(process, log) }
            let readiness = await Self.readiness(
                client, version: version, ports: ports,
                controllerPortReadyCheck: controllerPortReadyCheck,
                marker: home.appending(path: Self.forwardingMarker), until: deadline)
            if Task.isCancelled {
                await stopRunning()
                throw .cancelled
            }
            // After the checks, not before: the core can start and become ready while one
            // round runs, and a start must not return without recording it.
            if running?.supervisor === process, running?.core == nil, let pid = childOf(process.processIdentifier) {
                running?.core = pid
                do {
                    try write(Record(pid: pid, executable: core), to: Self.coreRecord)
                } catch {
                    await stopRunning()
                    throw .launchFailed("cannot record the core's PID in \(home.path): \(error)")
                }
            }
            switch readiness {
            case .ready where running?.core != nil: return
            case .ready: problem = "the checks passed, but the supervisor has not started the core"
            case .notReady(let reason): problem = reason
            case .outOfTime: break
            }
            if ContinuousClock.now >= deadline {
                await stopRunning()
                throw .notReady(reason: problem, log: log.tail())
            }
            await Self.pause()
        }
    }

    private enum Readiness: Sendable {
        case ready
        /// The first check that failed, in the order they run.
        case notReady(String)
        /// The deadline came, or the start was cancelled, before the checks finished.
        case outOfTime
    }

    /// Runs the checks in order, each given only the time left before `deadline`, so a
    /// controller that never answers cannot hold a start past it.
    private static func readiness(
        _ client: any MihomoClient, version: String, ports: CorePorts,
        controllerPortReadyCheck: @escaping ControllerPortReadyCheck,
        marker: URL, until deadline: ContinuousClock.Instant
    ) async -> Readiness {
        await withTaskGroup(of: Readiness.self) { group in
            group.addTask {
                guard await controllerPortReadyCheck(ports.controller) else {
                    return .notReady(
                        "the controller does not answer (port \(ports.controller) is not accepting connections)")
                }
                do {
                    let reported = try await client.version().version
                    guard reported == version else {
                        return .notReady("the core reports version \(reported), not \(version)")
                    }
                    _ = try await client.configs()
                } catch {
                    return .notReady("the controller does not answer: \(error)")
                }
                guard await handshakes(ports.mixed, until: deadline) else {
                    return .notReady("the mixed port \(ports.mixed) does not complete a SOCKS5 handshake")
                }
                guard FileManager.default.fileExists(atPath: marker.path) else {
                    return .notReady("the core has not run its post-up command, so it does not forward traffic yet")
                }
                return .ready
            }
            group.addTask {
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                } catch {
                    // Cancelled: the checks finished first, or the start was cancelled.
                }
                return .outOfTime
            }
            let first = await group.next() ?? .outOfTime
            group.cancelAll()
            return first
        }
    }

    private func exited(_ process: Process, _ log: CoreLog) async -> CoreProcessError {
        if running?.supervisor === process { running = nil }
        await drain(log)
        removeRunFiles()
        let status = process.terminationStatus
        return .exitedDuringStart(
            status: process.terminationReason == .uncaughtSignal ? 128 + status : status, log: log.tail())
    }

    // MARK: - Home

    /// Creates the home, drops a forwarding marker a previous run left (it would make this
    /// start look ready at once), and copies in each bundled GEO file the home lacks or has an
    /// older copy of. A copy keeps its modification time, by which the core judges how old its
    /// data is, and lands under a temporary name first so the core never reads half a file.
    private func prepareHome() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let marker = home.appending(path: Self.forwardingMarker)
        if manager.fileExists(atPath: marker.path) { try manager.removeItem(at: marker) }
        for name in Self.geoFiles {
            let source = geoData.appending(path: name)
            let destination = home.appending(path: name)
            let bundled = try manager.attributesOfItem(atPath: source.path)[.modificationDate] as? Date
            if manager.fileExists(atPath: destination.path) {
                let current = try manager.attributesOfItem(atPath: destination.path)[.modificationDate] as? Date
                if let bundled, let current, bundled <= current { continue }
            }
            let staging = home.appending(path: ".\(name)-\(UUID().uuidString)")
            do {
                try manager.copyItem(at: source, to: staging)
                if let bundled { try manager.setAttributes([.modificationDate: bundled], ofItemAtPath: staging.path) }
                if manager.fileExists(atPath: destination.path) {
                    _ = try manager.replaceItemAt(destination, withItemAt: staging)
                } else {
                    try manager.moveItem(at: staging, to: destination)
                }
            } catch {
                if manager.fileExists(atPath: staging.path) {
                    do {
                        try manager.removeItem(at: staging)
                    } catch let removing {
                        Log.runtime.error(
                            "cannot remove \(staging.path, privacy: .public): \(removing, privacy: .public)")
                    }
                }
                throw error
            }
        }
    }

    /// A record is the PID and, on the next line, the executable's resolved path.
    private func write(_ record: Record, to name: String) throws {
        try Data("\(record.pid)\n\(record.executable)\n".utf8).write(to: home.appending(path: name), options: .atomic)
    }

    private func readRecord(_ name: String) -> Record? {
        let file = home.appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
            guard lines.count == 2, let pid = pid_t(lines[0]), lines[1].hasPrefix("/") else {
                Log.runtime.error("\(file.path, privacy: .public) is not a PID and a path: \(lines, privacy: .public)")
                return nil
            }
            return Record(pid: pid, executable: lines[1])
        } catch {
            Log.runtime.error("cannot read \(file.path, privacy: .public): \(error, privacy: .public)")
            return nil
        }
    }

    /// The records and the forwarding marker, which describe one run.
    private func removeRunFiles() {
        for name in [Self.coreRecord, Self.supervisorRecord, Self.forwardingMarker] {
            let file = home.appending(path: name)
            do {
                try FileManager.default.removeItem(at: file)
            } catch CocoaError.fileNoSuchFile {
                // Never written: the core exited before its PID was found or it forwarded.
            } catch {
                Log.runtime.error("cannot remove \(file.path, privacy: .public): \(error, privacy: .public)")
            }
        }
    }

    // MARK: - Orphans

    /// Ends a supervisor and core a previous run left, as the home's records name them. A
    /// record matches only a running process of the executable it names, so a PID reused by
    /// anything else is left alone; the path is the recorded one, not this app's, so a core
    /// left by a copy of the app elsewhere (an older version, a disk image) is still found.
    /// A supervisor counts as left once launchd has adopted it (the app that started it is
    /// gone); a core once launchd has adopted it, or while its parent is still that recorded
    /// supervisor, which has exited or is ended here (launchd adopts a core a moment after
    /// its supervisor dies). A supervisor another running app owns keeps itself and its core.
    private func endOrphans() async {
        let supervisor = readRecord(Self.supervisorRecord)
        var ended: [pid_t] = []
        if let supervisor, let parent = Self.parent(of: supervisor) {
            guard parent == 1 else { return }
            ended.append(supervisor.pid)
        }
        if let core = readRecord(Self.coreRecord), let parent = Self.parent(of: core),
            parent == 1 || parent == supervisor?.pid
        {
            ended.append(core.pid)
        }
        for pid in ended {
            Log.runtime.notice("ending \(pid), left running by a previous start")
            kill(pid, SIGKILL)
        }
        // Gone once launchd has reaped them: an exiting process can already fail proc_pidinfo
        // while it still holds its ports.
        if !(await Self.waitUntil(Self.settleTimeout) { !ended.contains { Self.isAlive($0) } }) {
            // The start goes on; a port the leftover still holds fails its port check.
            Log.runtime.error("processes left by a previous start still run \(Self.settleTimeout) after SIGKILL")
        }
    }

    /// The parent of the recorded process if it still runs the recorded executable.
    private static func parent(of record: Record) -> pid_t? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(record.pid, &buffer, UInt32(buffer.count))
        guard length > 0, String(decoding: buffer.prefix(Int(length)), as: UTF8.self) == record.executable else {
            return nil
        }
        return parent(of: record.pid)
    }

    /// The parent of `pid` if it is a running process, not a zombie.
    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != SZOMB else { return nil }
        return pid_t(info.pbi_ppid)
    }

    // MARK: - Processes

    private static func realPath(_ url: URL) throws -> String {
        guard let resolved = realpath(url.path, nil) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func close(_ handles: [FileHandle]) {
        for handle in handles {
            do {
                try handle.close()
            } catch {
                Log.runtime.error("cannot close a pipe to the core: \(error, privacy: .public)")
            }
        }
    }

    private func childOf(_ parent: pid_t) -> pid_t? {
        var children = [pid_t](repeating: 0, count: 4)
        let count = proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<pid_t>.size))
        return count > 0 ? children[0] : nil
    }

    private static func isAlive(_ pid: pid_t?) -> Bool {
        guard let pid else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// Polls `done` until it holds or `limit` passes; whether it held.
    private static func waitUntil(_ limit: Duration, _ done: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !done() {
            if ContinuousClock.now >= deadline { return false }
            await pause()
        }
        return true
    }

    /// A short wait that cancellation does not cut short: stopping a core must finish.
    private static func pause() async {
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) { resume.resume() }
        }
    }

    @concurrent private static func isTaken(_ port: UInt16) async -> Bool { Loopback.isTaken(port) }

    @concurrent private static func isAccepting(_ port: UInt16) async -> Bool { Loopback.isAccepting(port) }

    @concurrent private static func allocatePort(excluding port: UInt16) async -> UInt16? {
        Loopback.allocateAvailablePort(excluding: port)
    }

    @concurrent private static func handshakes(_ port: UInt16, until deadline: ContinuousClock.Instant) async -> Bool {
        Loopback.handshakesSOCKS5(port, within: max(.milliseconds(1), min(.seconds(1), deadline - .now)))
    }
}
