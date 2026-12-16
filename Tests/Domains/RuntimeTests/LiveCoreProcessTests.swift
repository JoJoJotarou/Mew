import Darwin
import Foundation
import Mihomo
import MihomoLive
import Runtime
import Testing
import os

@testable import RuntimeLive

/// `LiveCoreProcess` with stand-in cores, which never become ready: what happens before the
/// core runs and when a start fails.
@Suite(.timeLimit(.minutes(1)))
final class LiveCoreProcessTests {
    private let scratch: Scratch
    private let home: URL
    private let geo: URL

    init() throws {
        scratch = try Scratch()
        home = scratch.url.appending(path: "home")
        geo = scratch.url.appending(path: "Geo")
        try FileManager.default.createDirectory(at: geo, withIntermediateDirectories: true)
        for name in Self.geoFiles {
            try Data("bundled \(name)".utf8).write(to: geo.appending(path: name))
            try Self.setModified(geo.appending(path: name), to: Self.published)
        }
    }

    static let geoFiles = ["geoip.metadb", "GeoSite.dat", "GeoIP.dat"]
    static let published = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: [CoreProcessError.PortUse.mixed, .controller])
    func refusesATakenPortAndStartsNothing(_ use: CoreProcessError.PortUse) async throws {
        let marker = scratch.url.appending(path: "started")
        let core = try scratch.script("core", "touch '\(marker.path)'")
        let listener = try Listener()
        let free = try Support.freePort()
        let ports =
            use == .mixed
            ? CorePorts(mixed: listener.port, controller: free) : CorePorts(mixed: free, controller: listener.port)

        await #expect(throws: CoreProcessError.portInUse(port: listener.port, use: use)) {
            try await self.process(core: core).start(configuration: "", ports: ports)
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "core-supervisor.pid").path))
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "logs").path))
    }

    @Test func reportsAMissingCoreOrSupervisor() async throws {
        let absent = scratch.url.appending(path: "absent")
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())
        await #expect(throws: CoreProcessError.missing(.core, path: absent.path)) {
            try await self.process(core: absent).start(configuration: "", ports: ports)
        }
        let core = try scratch.script("core", "exit 0")
        await #expect(throws: CoreProcessError.missing(.supervisor, path: absent.path)) {
            try await self.process(core: core, supervisor: absent).start(configuration: "", ports: ports)
        }
        let geoFile = geo.appending(path: "GeoSite.dat")
        try FileManager.default.removeItem(at: geoFile)
        await #expect(throws: CoreProcessError.missing(.geoData, path: geoFile.path)) {
            try await self.process(core: core).start(configuration: "", ports: ports)
        }
        #expect(!FileManager.default.fileExists(atPath: home.path))
    }

    @Test func reportsALogItCannotOpenAndStartsNothing() async throws {
        // A file where the logs folder goes.
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data().write(to: home.appending(path: "logs"))
        let marker = scratch.url.appending(path: "started")
        let core = try scratch.script("core", "touch '\(marker.path)'")
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        let error = await #expect(throws: CoreProcessError.self) {
            try await self.process(core: core).start(configuration: "", ports: ports)
        }

        guard case .launchFailed(let reason) = error else {
            Issue.record("expected launchFailed, got \(String(describing: error))")
            return
        }
        #expect(reason.hasPrefix("cannot open the core's log in \(home.appending(path: "logs").path)"))
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "core-supervisor.pid").path))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func survivesACoreThatExitsBeforeReadingItsConfiguration() async throws {
        let core = try scratch.script("core", "exit 3")
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())
        // Far past a pipe's buffer: the write fails once the supervisor, the last reader,
        // exits. Without F_SETNOSIGPIPE that failure is a SIGPIPE, which ends this process.
        let configuration = String(repeating: "# filler\n", count: 200_000)

        let error = await #expect(throws: CoreProcessError.self) {
            try await self.process(core: core).start(configuration: configuration, ports: ports)
        }

        switch error {
        case .exitedDuringStart(let status, _): #expect(status == 3)
        case .launchFailed(let reason): #expect(reason.hasPrefix("cannot hand the configuration to the core"))
        default: Issue.record("expected exitedDuringStart or launchFailed, got \(String(describing: error))")
        }
    }

    @Test func quotesAHomeWithAQuoteForThePostUpCommand() async throws {
        let home = scratch.url.appending(path: "it's a \"home\" $HOME `id`")
        // Runs the -post-up command as the core does, through a shell, and reports the marker.
        let core = try scratch.script(
            "core",
            #"""
            while [ $# -gt 0 ]; do
                case $1 in -d) home=$2; shift ;; -post-up) post=$2; shift ;; esac
                shift
            done
            /bin/sh -c "$post" 2>&1
            [ -e "$home/core.forwarding" ] && echo marker made
            exit 4
            """#)
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        let error = await #expect(throws: CoreProcessError.self) {
            try await self.process(core: core, home: home).start(configuration: "", ports: ports)
        }

        #expect(error == .exitedDuringStart(status: 4, log: ["marker made"]))
    }

    @Test func runsOneStartAtATime() async throws {
        let core = try scratch.script(
            "core", #"[ "$1" = --warm-up ] && exit 0; echo $$ >> "$0.pids"; cat >/dev/null; exec /bin/sleep 69"#)
        try await Support.runBlocking { try Support.warmUp([core]) }
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())
        let process = process(core: core, readyTimeout: .seconds(1))

        // Without turns the second start finds no core yet, starts its own beside the
        // first, and one of the two is never stopped.
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    await #expect(throws: CoreProcessError.self) {
                        try await process.start(configuration: "", ports: ports)
                    }
                }
            }
        }

        let started = try String(contentsOf: core.appendingPathExtension("pids"), encoding: .utf8)
            .split(separator: "\n").compactMap { pid_t($0) }
        #expect(started.count == 2)
        for pid in started where Support.isAlive(pid) {
            Issue.record("stand-in core \(pid) outlived both starts")
            kill(pid, SIGKILL)
        }
    }

    @Test func givesUpOnAControllerThatNeverAnswers() async throws {
        let core = try scratch.script("core", #"[ "$1" = --warm-up ] && exit 0; cat >/dev/null; exec /bin/sleep 68"#)
        try await Support.runBlocking { try Support.warmUp([core]) }
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())
        let process = LiveCoreProcess(
            core: core, supervisor: Support.supervisor, geoData: geo, version: "v0", home: home,
            readyTimeout: .seconds(1), makeClient: { _, _ in StalledClient() },
            controllerPortReadyCheck: { _ in true }
        )

        // A check that never returns must not hold the start past its timeout; were it to,
        // the suite's time limit would end this test.
        let error = await #expect(throws: CoreProcessError.self) {
            try await process.start(configuration: "", ports: ports)
        }

        guard case .notReady = error else {
            Issue.record("expected notReady, got \(String(describing: error))")
            return
        }
    }

    @Test func stopsWhenAProcessTheCoreStartedHoldsItsOutput() async throws {
        // The background sleep outlives the core and keeps the log's pipe open.
        let core = try scratch.script(
            "core",
            #"[ "$1" = --warm-up ] && exit 0; /bin/sleep 66 & echo holder $!; cat >/dev/null; exec /bin/sleep 67"#)
        try await Support.runBlocking { try Support.warmUp([core]) }
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        let error = await #expect(throws: CoreProcessError.self) {
            try await self.process(core: core, readyTimeout: .seconds(1)).start(configuration: "", ports: ports)
        }

        guard case .notReady(_, let log) = error else {
            Issue.record("expected notReady, got \(String(describing: error))")
            return
        }
        let line = try #require(log.first { $0.hasPrefix("holder ") }, "no holder in \(log)")
        let holder = try #require(pid_t(line.dropFirst("holder ".count)))
        #expect(Support.isAlive(holder))
        kill(holder, SIGKILL)
    }

    @Test func reportsACoreThatExitsWithItsLastLinesAndConfiguration() async throws {
        // Echoes the configuration it reads from stdin, as the core logs a bad one.
        let core = try scratch.script(
            "core", #"echo "args: $*"; for i in $(seq 1 30); do echo "line $i"; done; cat >&2; exit 2"#)
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        let error = await #expect(throws: CoreProcessError.self) {
            try await self.process(core: core).start(configuration: "mode: rule", ports: ports)
        }

        guard case .exitedDuringStart(let status, let log) = error else {
            Issue.record("expected exitedDuringStart, got \(String(describing: error))")
            return
        }
        #expect(status == 2)
        #expect(log.count == 20)
        #expect(log.first == "line 12")
        #expect(log.last == "mode: rule")
        let file = try String(contentsOf: home.appending(path: "logs/core.log"), encoding: .utf8)
        let marker = home.appending(path: "core.forwarding").path
        #expect(file.hasPrefix("args: -d \(home.path) -f - -post-up touch '\(marker)'\n"))
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "core-supervisor.pid").path))
    }

    @Test func stopsACoreThatIsNotReadyInTime() async throws {
        // Prints its PID, then ignores TERM, so the supervisor has to kill it.
        let core = try scratch.script(
            "core", #"[ "$1" = --warm-up ] && exit 0; echo pid $$; trap '' TERM; cat >/dev/null; exec /bin/sleep 62"#)
        try await Support.runBlocking { try Support.warmUp([core]) }
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        // The 1 s timeout is what this test exercises, so it is a fixed time. The assertions
        // on the PID need the stand-in to print it within that time; warmed up (see
        // Support.warmUp), the supervisor and the stand-in start in milliseconds.
        let process = self.process(core: core, readyTimeout: .seconds(1)) { _, _ in
            MockMihomoClient(versionHandler: { .failure(.unreachable("connection refused")) })
        }
        let error = await #expect(throws: CoreProcessError.self) {
            try await process.start(configuration: "", ports: ports)
        }

        guard case .notReady(let reason, let log) = error else {
            Issue.record("expected notReady, got \(String(describing: error))")
            return
        }
        #expect(reason.contains("the controller does not answer"))
        let line = try #require(log.first { $0.hasPrefix("pid ") }, "no PID in \(log)")
        let pid = try #require(pid_t(line.dropFirst("pid ".count)))
        #expect(!Support.isAlive(pid))
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "core.pid").path))
    }

    @Test func copiesGeoDataTheHomeLacksOrHasOlder() async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: home, withIntermediateDirectories: true)
        // Newer than the bundle: the core updated it, so it stays.
        try Data("updated".utf8).write(to: home.appending(path: "GeoSite.dat"))
        try Self.setModified(home.appending(path: "GeoSite.dat"), to: Self.published.addingTimeInterval(60))
        // Older than the bundle: replaced.
        try Data("stale".utf8).write(to: home.appending(path: "GeoIP.dat"))
        try Self.setModified(home.appending(path: "GeoIP.dat"), to: Self.published.addingTimeInterval(-60))
        let core = try scratch.script("core", "exit 1")
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        await #expect(throws: CoreProcessError.self) {
            try await self.process(core: core).start(configuration: "", ports: ports)
        }

        for (name, contents, modified) in [
            ("geoip.metadb", "bundled geoip.metadb", Self.published),
            ("GeoSite.dat", "updated", Self.published.addingTimeInterval(60)),
            ("GeoIP.dat", "bundled GeoIP.dat", Self.published),
        ] {
            let file = home.appending(path: name)
            #expect(try String(contentsOf: file, encoding: .utf8) == contents, "\(name)")
            #expect(try manager.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == modified, "\(name)")
        }
    }

    @Test func rotatesTheLogPastFiveMegabytes() async throws {
        let logs = home.appending(path: "logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data("oldest\n".utf8).write(to: logs.appending(path: "core.1.log"))
        // 6 MB in one run: the file rotates while the core writes.
        let core = try scratch.script("core", "head -c 6000000 /dev/zero | tr '\\0' x; echo; echo last; exit 1")
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        let error = await #expect(throws: CoreProcessError.self) {
            try await self.process(core: core).start(configuration: "", ports: ports)
        }

        guard case .exitedDuringStart(status: 1, _) = error else {
            Issue.record("expected the core to exit with 1, got \(String(describing: error))")
            return
        }
        let size = { (name: String) in
            try FileManager.default.attributesOfItem(atPath: logs.appending(path: name).path)[.size] as? Int ?? 0
        }
        #expect(try size("core.1.log") > 5 * 1024 * 1024)
        #expect(try size("core.log") < 1024 * 1024)
        #expect(try String(contentsOf: logs.appending(path: "core.log"), encoding: .utf8).hasSuffix("last\n"))
    }

    @Test func endsACoreAPreviousRunLeftBehind() async throws {
        // Recorded with its own path, as a copy of the app elsewhere would have written it.
        let orphan = try await Support.runBlocking { try Support.adoptedSleep(63) }
        #expect(Support.isAlive(orphan))
        #expect(Support.parent(of: orphan) == 1)
        try Support.record(orphan, running: "/bin/sleep", as: "core.pid", in: home)
        let core = try scratch.script("core", "exit 1")
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        await #expect(throws: CoreProcessError.exitedDuringStart(status: 1, log: [])) {
            try await self.process(core: core).start(configuration: "", ports: ports)
        }

        #expect(await Support.runBlocking { Support.exits(orphan, within: 2) })
    }

    @Test func leavesAnAdoptedProcessOfAnotherExecutableAlone() async throws {
        // Its PID was recorded for another executable: the PID has been reused since.
        let stranger = try await Support.runBlocking { try Support.adoptedSleep(64) }
        defer { kill(stranger, SIGKILL) }
        #expect(Support.parent(of: stranger) == 1)
        try Support.record(stranger, running: "/bin/cat", as: "core.pid", in: home)
        let core = try scratch.script("core", "exit 1")
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        await #expect(throws: CoreProcessError.self) {
            try await self.process(core: core).start(configuration: "", ports: ports)
        }

        #expect(Support.isAlive(stranger))
    }

    @Test func leavesACoreWithALiveParentAlone() async throws {
        let owned = Process()
        owned.executableURL = URL(filePath: "/bin/sleep")
        owned.arguments = ["64"]
        try owned.run()
        defer { owned.terminate() }
        try Support.record(owned.processIdentifier, running: "/bin/sleep", as: "core.pid", in: home)
        let core = try scratch.script("core", "exit 1")
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        await #expect(throws: CoreProcessError.self) {
            try await self.process(core: core).start(configuration: "", ports: ports)
        }

        #expect(owned.isRunning)
    }

    @Test func leavesASupervisorAnotherAppOwnsAlone() async throws {
        // This process stands for the app that owns the supervisor.
        let owned = Process()
        owned.executableURL = URL(filePath: "/bin/sleep")
        owned.arguments = ["64"]
        try owned.run()
        defer { owned.terminate() }
        try Support.record(owned.processIdentifier, running: "/bin/sleep", as: "core-supervisor.pid", in: home)
        let core = try scratch.script("core", "exit 1")
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        await #expect(throws: CoreProcessError.self) {
            try await self.process(core: core).start(configuration: "", ports: ports)
        }

        #expect(owned.isRunning)
    }

    @Test func quietTCPProbeSkipsClientVersionCallsWhenControllerPortIsClosed() async throws {
        let core = try scratch.script("core", #"[ "$1" = --warm-up ] && exit 0; cat >/dev/null; exec /bin/sleep 65"#)
        try await Support.runBlocking { try Support.warmUp([core]) }
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())
        let versionCalls = OSAllocatedUnfairLock(initialState: 0)
        let process = self.process(core: core, readyTimeout: .milliseconds(250)) { _, _ in
            MockMihomoClient(versionHandler: {
                versionCalls.withLock { $0 += 1 }
                return .success(CoreVersion(version: "v0", meta: true))
            })
        }

        let error = await #expect(throws: CoreProcessError.self) {
            try await process.start(configuration: "", ports: ports)
        }

        guard case .notReady(let reason, _) = error else {
            Issue.record("expected notReady, got \(String(describing: error))")
            return
        }
        #expect(reason.contains("not accepting connections"))
        #expect(versionCalls.withLock { $0 } == 0)
    }

    @Test func loopbackIsAcceptingAndAllocateAvailablePort() async throws {
        let unused = try Support.freePort()
        #expect(!Loopback.isAccepting(unused, timeoutMilliseconds: 50))
        #expect(!Loopback.isAccepting(0, timeoutMilliseconds: 50))

        let listener = try Listener()
        #expect(Loopback.isAccepting(listener.port, timeoutMilliseconds: 100))

        let allocated = await LiveCoreProcess(
            core: scratch.url.appending(path: "missing"),
            supervisor: Support.supervisor,
            geoData: geo,
            version: "v0",
            home: home,
            makeClient: { _, _ in MockMihomoClient() }
        ).allocateAvailablePort(excluding: listener.port)
        let port = try #require(allocated)
        #expect(port > 0)
        #expect(port != listener.port)
        #expect(!Loopback.isTaken(port))
    }

    private func process(
        core: URL, supervisor: URL = Support.supervisor, home: URL? = nil, readyTimeout: Duration = .seconds(10),
        makeClient: @escaping LiveCoreProcess.MakeClient = { port, secret in
            LiveMihomoClient(port: port, secret: secret, timeout: .seconds(1))
        }
    ) -> LiveCoreProcess {
        LiveCoreProcess(
            core: core, supervisor: supervisor, geoData: geo, version: "v0", home: home ?? self.home,
            readyTimeout: readyTimeout, makeClient: makeClient
        )
    }

    private static func setModified(_ file: URL, to date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }
}
