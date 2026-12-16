import Darwin
import Foundation
import os

/// Rotating `core.log` writer for the root helper (`logs/` mode `0750`, `core.log` / `core.1.log`
/// mode `0640`). Opens log files strictly with `O_NOFOLLOW | O_CLOEXEC` and `fstat` `S_ISREG`
/// verification, captures bounded recent tail lines in memory for startup diagnostics, and drains
/// via a continuation without polling.
final class HelperCoreLog: Sendable {
    static let defaultLimit: UInt64 = 5 * 1024 * 1024
    static let maxTailLines = 20

    private struct State {
        var finished = false
        var waiters: [UUID: @Sendable () -> Void] = [:]
        var recentLines: [String] = []
        var partialLine = ""
    }

    let file: URL
    private let state: OSAllocatedUnfairLock<State>

    init(directory: URL, output: FileHandle, limit: UInt64 = HelperCoreLog.defaultLimit) throws {
        try Self.ensureLogDirectory(directory)

        let file = directory.appendingPathComponent("core.log", isDirectory: false)
        let previous = directory.appendingPathComponent("core.1.log", isDirectory: false)
        let (writer, startSize) = try Self.openLogFile(file, rotating: previous, limit: limit)
        self.file = file

        let state = OSAllocatedUnfairLock(initialState: State())
        self.state = state

        Thread.detachNewThread {
            Self.copy(
                output,
                into: writer,
                initialSize: startSize,
                file: file,
                previous: previous,
                limit: limit,
                state: state
            )
            let waiters = state.withLock { current -> [@Sendable () -> Void] in
                if !current.partialLine.isEmpty {
                    Self.appendLine(current.partialLine, into: &current.recentLines)
                    current.partialLine = ""
                }
                current.finished = true
                let pending = Array(current.waiters.values)
                current.waiters.removeAll()
                return pending
            }
            for notify in waiters {
                notify()
            }
        }
    }

    var isFinished: Bool {
        state.withLock { $0.finished }
    }

    func tail(_ count: Int = HelperCoreLog.maxTailLines) -> [String] {
        state.withLock { current in
            var lines = current.recentLines
            if !current.partialLine.isEmpty {
                lines.append(current.partialLine)
            }
            return Array(lines.suffix(count))
        }
    }

    /// Waits until the log pipe hits EOF or `timeout` elapses, without polling.
    func waitUntilFinished(timeout: Duration) async -> Bool {
        if isFinished { return true }
        return await withCheckedContinuation { continuation in
            let waiterID = UUID()
            let slot = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: continuation)
            let stateLock = self.state
            let timeoutTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

            let complete: @Sendable (Bool) -> Void = { completed in
                let pending = slot.withLock { current -> CheckedContinuation<Bool, Never>? in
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
                pending.resume(returning: completed)
            }

            let alreadyFinished = stateLock.withLock { current -> Bool in
                if current.finished {
                    return true
                }
                current.waiters[waiterID] = {
                    complete(true)
                }
                return false
            }

            if alreadyFinished {
                complete(true)
                return
            }

            let timer = Task {
                do {
                    try await Task.sleep(for: timeout)
                    complete(false)
                } catch {
                    // Cancelled when log drained before timeout.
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

    private static func appendLine(_ line: String, into buffer: inout [String]) {
        guard !line.isEmpty else { return }
        buffer.append(line)
        if buffer.count > maxTailLines {
            buffer.removeFirst(buffer.count - maxTailLines)
        }
    }

    private static func recordChunk(_ chunk: Data, into state: OSAllocatedUnfairLock<State>) {
        let text = String(decoding: chunk, as: UTF8.self)
        guard !text.isEmpty else { return }
        state.withLock { current in
            let combined = current.partialLine + text
            let parts = combined.split(separator: "\n", omittingEmptySubsequences: false)
            if parts.count > 1 {
                for part in parts.dropLast() {
                    let clean = part.hasSuffix("\r") ? String(part.dropLast()) : String(part)
                    appendLine(clean, into: &current.recentLines)
                }
                current.partialLine = String(parts.last ?? "")
            } else {
                current.partialLine = combined
            }
            if current.partialLine.utf8.count > 4096 {
                current.partialLine = String(current.partialLine.suffix(1024))
            }
        }
    }

    private static func copy(
        _ output: FileHandle,
        into first: FileHandle,
        initialSize: UInt64,
        file: URL,
        previous: URL,
        limit: UInt64,
        state: OSAllocatedUnfairLock<State>
    ) {
        var writer = first
        var size = initialSize
        var failing = false
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(output.fileDescriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count < 0 {
                Log.helper.error("Reading root core output failed: errno \(errno, privacy: .public)")
            }
            guard count > 0 else { break }
            let chunk = Data(buffer[..<count])
            recordChunk(chunk, into: state)
            do {
                try writer.write(contentsOf: chunk)
                size += UInt64(chunk.count)
                if size > limit {
                    try writer.close()
                    let (rotated, newSize) = try openLogFile(file, rotating: previous, limit: limit)
                    writer = rotated
                    size = newSize
                }
                failing = false
            } catch {
                if !failing {
                    Log.helper.error("Writing \(file.path, privacy: .public) failed: \(error, privacy: .public)")
                }
                failing = true
            }
        }
        try? writer.close()
        try? output.close()
    }

    private static func ensureLogDirectory(_ directory: URL) throws {
        var dirStat = stat()
        if Darwin.lstat(directory.path, &dirStat) == 0 {
            if (dirStat.st_mode & S_IFMT) == S_IFLNK {
                throw POSIXError(.ELOOP)
            }
            guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
                throw POSIXError(.ENOTDIR)
            }
        } else if errno == ENOENT {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o750]
            )
            guard Darwin.lstat(directory.path, &dirStat) == 0 else {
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
        _ = Darwin.chmod(directory.path, 0o750)
        if Darwin.geteuid() == 0, let adminGID = adminGroupID() {
            _ = Darwin.lchown(directory.path, 0, adminGID)
        }
    }

    private static func adminGroupID() -> gid_t? {
        guard let group = Darwin.getgrnam("admin") else { return nil }
        return group.pointee.gr_gid
    }

    private static func statRegularNoFollow(atPath path: String) throws -> stat? {
        var st = stat()
        if Darwin.lstat(path, &st) == 0 {
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw POSIXError(.ELOOP)
            }
            guard fileType == S_IFREG else {
                throw POSIXError(.EINVAL)
            }
            return st
        }
        if errno == ENOENT {
            return nil
        }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func openLogFile(
        _ file: URL,
        rotating previous: URL,
        limit: UInt64
    ) throws -> (FileHandle, UInt64) {
        if let existing = try statRegularNoFollow(atPath: file.path) {
            let size = UInt64(max(0, existing.st_size))
            if size > limit {
                if try statRegularNoFollow(atPath: previous.path) != nil {
                    if Darwin.unlink(previous.path) != 0 && errno != ENOENT {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
                guard Darwin.rename(file.path, previous.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                _ = Darwin.chmod(previous.path, 0o640)
                if Darwin.geteuid() == 0, let adminGID = adminGroupID() {
                    _ = Darwin.lchown(previous.path, 0, adminGID)
                }
            }
        }

        let fd = Darwin.open(file.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o640)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var fdStat = stat()
        guard Darwin.fstat(fd, &fdStat) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        guard (fdStat.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            throw POSIXError(.EINVAL)
        }
        guard Darwin.fchmod(fd, 0o640) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        if Darwin.geteuid() == 0, let adminGID = adminGroupID() {
            _ = Darwin.fchown(fd, 0, adminGID)
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return (handle, UInt64(max(0, fdStat.st_size)))
    }
}
