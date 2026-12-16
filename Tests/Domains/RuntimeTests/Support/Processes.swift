import Darwin
import Dispatch
import Foundation
import Testing
import os

enum Support {
    /// Runs blocking subprocess, kqueue, or pipe work off Swift's cooperative thread pool.
    static func runBlocking<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Non-throwing variant of `runBlocking(_:)` for non-throwing or typed-throws async contexts.
    static func runBlocking<T: Sendable>(
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }

    /// The `CoreSupervisor` SwiftPM builds beside this test bundle
    /// (`<bin>/AppPackagePackageTests.xctest/Contents/MacOS/<binary>`).
    static let supervisor: URL = {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let path = info.dli_fname else {
            fatalError("cannot locate the test bundle to find CoreSupervisor beside it")
        }
        return URL(filePath: String(cString: path))
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "CoreSupervisor")
    }()

    /// Whether `pid` exits within `seconds`, waiting on the kernel's exit note rather than
    /// polling. A process already gone counts as exited.
    static func exits(_ pid: pid_t, within seconds: Int) -> Bool {
        let queue = kqueue()
        guard queue >= 0 else { return false }
        defer { close(queue) }
        var change = kevent(
            ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT | EV_RECEIPT),
            fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        var receipt = kevent()
        guard kevent(queue, &change, 1, &receipt, 1, nil) == 1 else { return false }
        if receipt.data == Int(ESRCH) { return true }
        guard receipt.data == 0 else { return false }
        var event = kevent()
        var timeout = timespec(tv_sec: seconds, tv_nsec: 0)
        return kevent(queue, nil, 0, &event, 1, &timeout) == 1
    }

    /// Whether `file` exists, or appears within `seconds` of the last change to its
    /// directory, waiting on the kernel's notes of those changes rather than polling.
    static func appears(_ file: URL, within seconds: Int) -> Bool {
        let directory = open(file.deletingLastPathComponent().path, O_EVTONLY)
        guard directory >= 0 else { return false }
        defer { close(directory) }
        let queue = kqueue()
        guard queue >= 0 else { return false }
        defer { close(queue) }
        var change = kevent(
            ident: UInt(directory), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_CLEAR),
            fflags: UInt32(NOTE_WRITE), data: 0, udata: nil)
        guard kevent(queue, &change, 1, nil, 0, nil) == 0 else { return false }
        while !FileManager.default.fileExists(atPath: file.path) {
            var event = kevent()
            var timeout = timespec(tv_sec: seconds, tv_nsec: 0)
            guard kevent(queue, nil, 0, &event, 1, &timeout) == 1 else { return false }
        }
        return true
    }

    /// Starts `/bin/sleep <seconds>` from a shell that exits at once, so launchd adopts it.
    /// The real `/bin/sleep`: a copy outside the shared cache is killed by the system.
    static func adoptedSleep(_ seconds: Int) throws -> pid_t {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", "/bin/sleep \(seconds) >/dev/null 2>&1 & echo $!"]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        let pid = try #require(lines(1, from: output.fileHandleForReading).first.flatMap { pid_t($0) })
        shell.waitUntilExit()
        // $! is the forked shell, which may not have run /bin/sleep yet.
        try #require(execs(pid, "/bin/sleep", within: 5), "\(pid) never ran /bin/sleep")
        return pid
    }

    /// Whether `pid` runs `path`, or does within `seconds`, waiting on the kernel's exec note.
    static func execs(_ pid: pid_t, _ path: String, within seconds: Int) -> Bool {
        let queue = kqueue()
        guard queue >= 0 else { return false }
        defer { close(queue) }
        var change = kevent(
            ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_CLEAR),
            fflags: UInt32(NOTE_EXEC), data: 0, udata: nil)
        guard kevent(queue, &change, 1, nil, 0, nil) == 0 else { return false }
        // Read after the watch is set, so an exec in between is not missed.
        while executable(of: pid) != path {
            var event = kevent()
            var timeout = timespec(tv_sec: seconds, tv_nsec: 0)
            guard kevent(queue, nil, 0, &event, 1, &timeout) == 1 else { return false }
        }
        return true
    }

    static func executable(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    /// Writes a record as LiveCoreProcess does: the PID, then the executable's path.
    static func record(_ pid: pid_t, running executable: String, as name: String, in home: URL) throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("\(pid)\n\(executable)\n".utf8).write(to: home.appending(path: name))
    }

    /// Runs each executable once with `arguments`. macOS assesses a new executable the first
    /// time it runs, about 0.3 s each here and queued when parallel tests write many, which
    /// would otherwise come out of a short readiness timeout before a stand-in runs a line.
    static func warmUp(_ executables: [URL], arguments: [String] = ["--warm-up"]) throws {
        for executable in executables + [supervisor] {
            let process = Process()
            process.executableURL = executable
            process.arguments = executable == supervisor ? [] : arguments
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
        }
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : nil
    }

    /// A port on 127.0.0.1 no other call here has returned and nothing listens on. It comes
    /// from 20000-39999, below the ports macOS hands out on its own (49152 and up, UDP ones at
    /// random), and is probed by connecting, never by binding: a socket this process opens
    /// stays open in a child another test is starting until that child's exec finishes, which
    /// for a new script takes a moment, so a port bound here could still be held there.
    static func freePort() throws -> UInt16 {
        for _ in 0..<100 {
            let port = nextPort.withLock { next in
                defer { next = next == 39_999 ? 20_000 : next + 1 }
                return next
            }
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
            if connected { continue }
            guard errno == ECONNREFUSED else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return port
        }
        throw POSIXError(.EADDRINUSE)
    }

    private static let nextPort = OSAllocatedUnfairLock(initialState: UInt16.random(in: 20_000...39_999))

    /// Reads `handle` until it has `count` lines or ends.
    static func lines(_ count: Int, from handle: FileHandle) throws -> [String] {
        var text = ""
        var buffer = [UInt8](repeating: 0, count: 256)
        while text.count(where: { $0 == "\n" }) < count {
            // read(2) returns what has arrived; FileHandle.read(upToCount:) waits for the count.
            let read = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
            if read < 0 && errno == EINTR { continue }
            guard read >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard read > 0 else { break }
            text += String(decoding: buffer[..<read], as: UTF8.self)
        }
        return text.split(separator: "\n").map(String.init)
    }
}

/// A TCP listener on 127.0.0.1 holding a port until deinit.
final class Listener {
    let port: UInt16
    private let fd: Int32

    init() throws {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let fd = fd
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 4) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard fd >= 0, ready else {
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit { close(fd) }
}

/// A temporary directory for one test, removed in deinit.
final class Scratch {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "RuntimeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Issue.record(error, "cannot remove \(url.path)")
        }
    }

    /// Writes an executable shell script named `name`.
    func script(_ name: String, _ body: String) throws -> URL {
        let file = url.appending(path: name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }
}
