import Darwin
import Foundation
import Testing
import os

/// The settings `make test-core` passes in; nil when MEW_CORE is unset, which skips the
/// contract tests.
struct ContractEnvironment {
    let core: URL
    let version: String
    let record: Bool

    static let current: ContractEnvironment? = {
        let environment = ProcessInfo.processInfo.environment
        guard let core = environment["MEW_CORE"], !core.isEmpty else { return nil }
        return ContractEnvironment(
            core: URL(filePath: core),
            version: environment["MEW_CORE_VERSION"] ?? "",
            record: environment["MEW_RECORD"] == "1"
        )
    }()
}

enum ContractError: Error, CustomStringConvertible {
    case setup(String)
    case coreExited(String)
    case unexpectedResponse(String)

    var description: String {
        switch self {
        case .setup(let message), .unexpectedResponse(let message): message
        case .coreExited(let transcript): "the core stopped before it was ready:\n\(transcript)"
        }
    }
}

/// A TCP port held on 127.0.0.1 (bound, not listening) until `release()` or deinit, so
/// ports held together differ. It is a random port below the ephemeral range: the kernel
/// takes a connection's local port and a port-0 listener's from that range, so once
/// `release()` frees the port for the core, none of the test's own sockets can take it
/// first.
final class BoundPort {
    private static let lowest: UInt16 = 10_000

    let port: UInt16
    private var fd: Int32

    init() throws {
        var ephemeral: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("net.inet.ip.portrange.first", &ephemeral, &size, nil, 0) == 0,
            let firstEphemeral = UInt16(exactly: ephemeral), firstEphemeral > Self.lowest
        else {
            throw ContractError.setup("cannot read the ephemeral port range: errno \(errno)")
        }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ContractError.setup("socket() failed: errno \(errno)") }
        // Another process may hold a port in the range, so a taken one means trying another.
        for _ in 0..<100 {
            let port = UInt16.random(in: Self.lowest..<firstEphemeral)
            if Self.bind(fd, to: port) {
                self.fd = fd
                self.port = port
                return
            }
            guard errno == EADDRINUSE else { break }
        }
        let error = errno
        close(fd)
        throw ContractError.setup("cannot bind a port on 127.0.0.1 below \(firstEphemeral): errno \(error)")
    }

    /// `port` again, once the core that listened on it has stopped: the stopped core leaves
    /// its connections in TIME_WAIT on the port, which only SO_REUSEADDR binds past.
    init(reusing port: UInt16) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ContractError.setup("socket() failed: errno \(errno)") }
        var on: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
            Self.bind(fd, to: port)
        else {
            let error = errno
            close(fd)
            throw ContractError.setup("cannot bind 127.0.0.1:\(port) again: errno \(error)")
        }
        self.fd = fd
        self.port = port
    }

    deinit { release() }

    private static func bind(_ fd: Int32, to port: UInt16) -> Bool {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                Darwin.bind(fd, address, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    /// Frees the port for the process that is about to listen on it.
    func release() {
        guard fd >= 0 else { return }
        close(fd)
        fd = -1
    }
}

/// The pinned core, run as this user the way the app runs it: a throwaway home (`-d`),
/// the configuration on stdin (`-f -`), the secret in CLASH_OVERRIDE_SECRET and an
/// environment holding nothing else. `-post-up` touches a file in the home, the core's
/// only sign that it takes connections. `stop()` (also run by deinit) ends it and deletes
/// the home. The home's name holds the test process's PID and the home holds the core's,
/// so `reapOrphans()` can end a core whose test was killed.
final class CoreProcess {
    private static let homePrefix = "MihomoContract-"
    private static let pidFile = "core.pid"
    private static let runningFile = "running"

    /// Usable until `stop()`, which invalidates its session: a request after that raises an
    /// Objective-C exception that ends the whole test process instead of failing one test.
    let controller: ControllerClient
    let mixedPort: UInt16
    private let process = Process()
    private let home: URL
    private let exited = DispatchSemaphore(value: 0)

    /// Returns once the controller and the mixed port that `configuration` sets listen, the
    /// core passes connections on, and `/version` reports `version`. Releases both ports just
    /// before the core starts. A core restarted on the same controller port takes the stopped
    /// one's `secret`, so a client of the first reaches it.
    init(
        executable: URL, version: String, controllerPort: BoundPort, mixedPort: BoundPort, configuration: String,
        secret: String = UUID().uuidString
    ) async throws {
        controller = ControllerClient(port: controllerPort.port, secret: secret)
        self.mixedPort = mixedPort.port
        home = FileManager.default.temporaryDirectory.appending(
            path: "\(Self.homePrefix)\(getpid())-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        process.executableURL = executable
        let running = home.appending(path: Self.runningFile)
        // sh reads the path inside single quotes, where only a quote needs escaping.
        let quoted = "'" + running.path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        process.arguments = ["-d", home.path, "-f", "-", "-post-up", "touch \(quoted)"]
        process.environment = ["PATH": "/usr/bin:/bin", "CLASH_OVERRIDE_SECRET": secret]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let input = Pipe()
        process.standardInput = input

        let (events, sink) = AsyncStream.makeStream(of: Startup.self, bufferingPolicy: .unbounded)
        // Not `FileHandle.bytes`: its reads wait in a blocking read() that holds up the other
        // cores' readers in this process, so while a running core is quiet, the next core's
        // startup lines go unread and its start never returns. `availableData` raises an
        // Objective-C exception, which ends the test process, on a closed descriptor, so
        // nothing here may close the read end while the handler is set.
        let pending = OSAllocatedUnfairLock(initialState: Data())
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            let complete = pending.withLock { buffer in
                buffer.append(data)
                var lines: [String] = []
                while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    lines.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
                    buffer.removeSubrange(buffer.startIndex...newline)
                }
                // At the end of the output, an unterminated last line still counts.
                if data.isEmpty && !buffer.isEmpty {
                    lines.append(String(decoding: buffer, as: UTF8.self))
                    buffer.removeAll()
                }
                return lines
            }
            for line in complete { sink.yield(.line(line)) }
            if data.isEmpty {
                handle.readabilityHandler = nil
                sink.finish()
            }
        }
        // Watched before the core starts, so the file cannot appear unseen.
        let directory = open(home.path, O_EVTONLY)
        guard directory >= 0 else {
            let error = errno
            stop()
            throw ContractError.setup("cannot watch \(home.path): errno \(error)")
        }
        let watcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: directory, eventMask: .write, queue: .global())
        watcher.setEventHandler {
            if FileManager.default.fileExists(atPath: running.path) { sink.yield(.running) }
        }
        watcher.setCancelHandler { close(directory) }
        watcher.activate()
        defer { watcher.cancel() }

        let exited = exited
        process.terminationHandler = { _ in exited.signal() }
        controllerPort.release()
        mixedPort.release()
        try process.run()
        do {
            try Data("\(process.processIdentifier)".utf8).write(to: home.appending(path: Self.pidFile))
            try input.fileHandleForWriting.write(contentsOf: Data(configuration.utf8))
            try input.fileHandleForWriting.close()
        } catch {
            stop()
            throw error
        }

        // The core logs each listener once it accepts connections; an error before both
        // means a bad configuration or a taken port. The mixed port accepts before the core
        // has loaded its providers, and until then the core answers a CONNECT and hangs up,
        // so only `-post-up`, run after loading, says connections pass. The controller
        // listens on its own goroutine, so `-post-up` may also come before its log line.
        var waitingFor = ["RESTful API listening at", "Mixed(http+socks) proxy listening at"]
        var passesConnections = false
        var transcript: [String] = []
        for await event in events {
            switch event {
            case .line(let line):
                transcript.append(line)
                if line.contains("level=error") || line.contains("level=fatal") {
                    stop()
                    throw ContractError.coreExited(transcript.joined(separator: "\n"))
                }
                waitingFor.removeAll { line.contains($0) }
            case .running:
                passesConnections = true
            }
            if passesConnections && waitingFor.isEmpty { break }
        }
        guard passesConnections && waitingFor.isEmpty else {
            stop()
            throw ContractError.coreExited(transcript.joined(separator: "\n"))
        }

        let response = try await controller.request("GET", ["version"])
        let reported = (try? JSONSerialization.jsonObject(with: response.body) as? [String: Any])?["version"]
        guard response.status == 200, let reported = reported as? String, reported == version else {
            stop()
            throw ContractError.setup(
                "the core at \(executable.path) answers /version with \(response.status) "
                    + "\(String(decoding: response.body, as: UTF8.self)), not \(version) as Runtime.xcconfig pins"
            )
        }
    }

    deinit { stop() }

    func stop() {
        controller.invalidate()
        if process.isRunning {
            process.terminate()
            if exited.wait(timeout: .now() + .seconds(5)) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        guard FileManager.default.fileExists(atPath: home.path) else { return }
        do {
            try FileManager.default.removeItem(at: home)
        } catch {
            Issue.record(error, "cannot remove the core's home \(home.path)")
        }
    }

    private enum Startup: Sendable {
        case line(String)
        case running
    }

    /// Ends the cores of test runs that were killed (their parent is gone, so launchd
    /// adopted them) and deletes the homes of test processes that have exited. A test
    /// process that still runs, this one or another worktree's, deletes its own homes in
    /// `stop()`: deleting a home whose core has just stopped would race that. Runs once per
    /// test process, so parallel tests do not reap the same home together.
    static func reapOrphans() throws { try reaped.get() }

    private static let reaped = Result { try reap() }

    private static func reap() throws {
        let temporary = FileManager.default.temporaryDirectory
        for name in try FileManager.default.contentsOfDirectory(atPath: temporary.path)
        where name.hasPrefix(homePrefix) {
            let home = temporary.appending(path: name)
            let core = (try? String(contentsOf: home.appending(path: pidFile), encoding: .utf8)).flatMap { pid_t($0) }
            if let core, let parent = parentOfMihomo(core) {
                guard parent == 1 else { continue }
                kill(core, SIGKILL)
            } else if isRunning(owner(of: name)) {
                continue
            }
            do {
                try FileManager.default.removeItem(at: home)
            } catch CocoaError.fileNoSuchFile {
                // A test process in another worktree reaped it first.
            }
        }
    }

    /// The test process that made the home named `name`; nil for a name without one.
    private static func owner(of name: String) -> pid_t? {
        pid_t(name.dropFirst(homePrefix.count).prefix { $0 != "-" })
    }

    private static func isRunning(_ pid: pid_t?) -> Bool {
        guard let pid else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// The parent of `pid` if it is a running process whose executable is named mihomo.
    private static func parentOfMihomo(_ pid: pid_t) -> pid_t? {
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0, String(decoding: path.prefix(Int(length)), as: UTF8.self).hasSuffix("/mihomo") else {
            return nil
        }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }
}
