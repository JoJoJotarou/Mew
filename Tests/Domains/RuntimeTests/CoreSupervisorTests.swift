import Darwin
import Foundation
import Testing

/// `core-supervisor` with stand-in cores: shell scripts and `/bin/sleep`.
@Suite(.timeLimit(.minutes(1)))
final class CoreSupervisorTests {
    private let scratch: Scratch

    init() throws {
        scratch = try Scratch()
    }

    @Test func endsTheChildWhenItsParentIsKilled() async throws {
        try await Support.runBlocking {
            // The shell stands for the app: it starts the supervisor, which starts a shell that
            // prints its PID and becomes `sleep`.
            let app = Process()
            app.executableURL = URL(filePath: "/bin/sh")
            app.arguments = [
                "-c", #""$0" /bin/sh -c 'echo core $$; exec /bin/sleep 61' & echo supervisor $!; wait"#,
                Support.supervisor.path,
            ]
            let output = Pipe()
            app.standardOutput = output
            try app.run()
            let pids = try Dictionary(
                uniqueKeysWithValues: Support.lines(2, from: output.fileHandleForReading).map { line in
                    let parts = line.split(separator: " ")
                    return (String(parts[0]), try #require(pid_t(String(parts[1]))))
                })
            let core = try #require(pids["core"])
            let supervisor = try #require(pids["supervisor"])
            #expect(Support.isAlive(core))

            kill(app.processIdentifier, SIGKILL)
            app.waitUntilExit()

            #expect(Support.exits(core, within: 2), "sleep \(core) outlived its owner by 2 s")
            #expect(Support.exits(supervisor, within: 2))
        }
    }

    @Test func startsNothingWhenItsParentIsAlreadyGone() async throws {
        let marker = scratch.url.appending(path: "started")
        try await Support.runBlocking {
            // The subshell exits at once, so launchd has adopted the shell that, 0.3 s later,
            // becomes the supervisor; it prints its PID first.
            let launcher = Process()
            launcher.executableURL = URL(filePath: "/bin/sh")
            launcher.arguments = [
                "-c", #"( /bin/sh -c 'echo $$; sleep 0.3; exec "$0" /usr/bin/touch "$1"' "$0" "$1" & )"#,
                Support.supervisor.path, marker.path,
            ]
            let output = Pipe()
            launcher.standardOutput = output
            try launcher.run()
            let supervisor = try #require(
                Support.lines(1, from: output.fileHandleForReading).first.flatMap { pid_t($0) })
            launcher.waitUntilExit()

            #expect(Support.exits(supervisor, within: 5))
            #expect(!FileManager.default.fileExists(atPath: marker.path))
        }
    }

    @Test func termReachesTheChildFirst() async throws {
        let marker = scratch.url.appending(path: "marker")
        // Exits 0.3 s after TERM: a supervisor that killed it sooner would exit 137.
        let core = try scratch.script(
            "core.sh",
            #"trap 'echo term > "$1"; sleep 0.3; exit 0' TERM; echo ready; while :; do sleep 0.1; done"#)
        try await Support.runBlocking {
            let (supervisor, output, _) = try Self.supervise(core, marker.path)

            supervisor.terminate()
            supervisor.waitUntilExit()

            #expect(output == ["ready"])
            #expect(supervisor.terminationReason == .exit)
            #expect(supervisor.terminationStatus == 0)
            #expect(try String(contentsOf: marker, encoding: .utf8) == "term\n")
        }
    }

    @Test func killsAChildThatIgnoresTerm() async throws {
        let core = try scratch.script("core.sh", "trap '' TERM; echo ready; while :; do sleep 0.1; done")
        try await Support.runBlocking {
            let (supervisor, _, errors) = try Self.supervise(core)

            supervisor.terminate()
            supervisor.waitUntilExit()

            // The supervisor itself outlived TERM and exited with the child's SIGKILL.
            #expect(supervisor.terminationReason == .exit)
            #expect(supervisor.terminationStatus == 128 + SIGKILL)
            let messages = String(decoding: errors.readDataToEndOfFile(), as: UTF8.self)
            #expect(messages.contains("1.5 s after SIGTERM; sending SIGKILL"))
        }
    }

    @Test func killsAChildThatIgnoresTermAfterTheLogLosesItsReader() async throws {
        // The app's death takes the log pipe's reader with it, before the supervisor writes
        // the message it sends with SIGKILL.
        let core = try scratch.script("core.sh", "trap '' TERM; echo $$; while :; do sleep 0.1; done")
        try await Support.runBlocking {
            let supervisor = Process()
            supervisor.executableURL = Support.supervisor
            supervisor.arguments = [core.path]
            let output = Pipe()
            let errors = Pipe()
            supervisor.standardOutput = output
            supervisor.standardError = errors
            try supervisor.run()
            let child = try #require(Support.lines(1, from: output.fileHandleForReading).first.flatMap { pid_t($0) })
            try errors.fileHandleForReading.close()

            supervisor.terminate()

            #expect(Support.exits(child, within: 5), "the stand-in core \(child) outlived its supervisor")
            supervisor.waitUntilExit()
            #expect(supervisor.terminationReason == .exit)
            #expect(supervisor.terminationStatus == 128 + SIGKILL)
            if Support.isAlive(child) { kill(child, SIGKILL) }
        }
    }

    @Test func exitsWithTheChildsStatus() async throws {
        try await Support.runBlocking {
            let supervisor = Process()
            supervisor.executableURL = Support.supervisor
            supervisor.arguments = ["/bin/sh", "-c", "exit 3"]
            try supervisor.run()
            supervisor.waitUntilExit()
            #expect(supervisor.terminationStatus == 3)
        }
    }

    @Test func refusesToRunWithoutAChild() async throws {
        try await Support.runBlocking {
            let supervisor = Process()
            supervisor.executableURL = Support.supervisor
            supervisor.standardError = FileHandle.nullDevice
            try supervisor.run()
            supervisor.waitUntilExit()
            #expect(supervisor.terminationStatus == 64)
        }
    }

    /// Starts the supervisor on `core` as this process's child and returns once the core has
    /// printed its first line.
    private static func supervise(_ core: URL, _ arguments: String...) throws -> (Process, [String], FileHandle) {
        let supervisor = Process()
        supervisor.executableURL = Support.supervisor
        supervisor.arguments = [core.path] + arguments
        let output = Pipe()
        let errors = Pipe()
        supervisor.standardOutput = output
        supervisor.standardError = errors
        try supervisor.run()
        return (supervisor, try Support.lines(1, from: output.fileHandleForReading), errors.fileHandleForReading)
    }
}
