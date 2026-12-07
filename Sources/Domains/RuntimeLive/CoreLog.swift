import Foundation
import os

/// Copies what the core and its supervisor write to `output` into `logs/core.log`, moving a
/// file past `limit` bytes to `core.1.log` (replacing the older one) and starting a new one.
/// It reads until every writer has closed the pipe, and keeps reading when the disk refuses
/// a write, since a core whose pipe fills up stops.
final class CoreLog: Sendable {
    static let limit: UInt64 = 5 * 1024 * 1024

    private struct State {
        var finished = false
        var start: UInt64
    }

    let file: URL
    private let state: OSAllocatedUnfairLock<State>

    init(directory: URL, output: FileHandle) throws {
        let file = directory.appending(path: "core.log")
        let previous = directory.appending(path: "core.1.log")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (writer, start) = try Self.open(file, rotating: previous)
        self.file = file
        let state = OSAllocatedUnfairLock(initialState: State(start: start))
        self.state = state
        // Blocking reads for the core's whole run belong on a thread of their own, not on one
        // of the few the concurrency runtime shares.
        Thread.detachNewThread {
            Self.copy(output, into: writer, at: start, file: file, previous: previous, state: state)
            state.withLock { $0.finished = true }
        }
    }

    /// Whether the pipe has closed and every line is in the file. A process that outlives
    /// the core and inherited its output (a child the core started) keeps it from closing.
    var isFinished: Bool { state.withLock { $0.finished } }

    /// The last `count` lines this run wrote (fewer if the file was rotated during it).
    func tail(_ count: Int = 20) -> [String] {
        guard let data = FileManager.default.contents(atPath: file.path) else { return [] }
        let start = state.withLock { $0.start }
        let run = UInt64(data.count) >= start ? data.dropFirst(Int(start)) : data[...]
        let lines = String(decoding: run, as: UTF8.self).split(whereSeparator: \.isNewline)
        return lines.suffix(count).map(String.init)
    }

    private static func copy(
        _ output: FileHandle, into first: FileHandle, at start: UInt64, file: URL, previous: URL,
        state: OSAllocatedUnfairLock<State>
    ) {
        var writer = first
        var size = start
        var failing = false
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            // read(2), not FileHandle.read(upToCount:), which waits for the whole count.
            let count = read(output.fileDescriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count < 0 {
                Log.runtime.error("reading the core's output failed: errno \(errno)")
            }
            guard count > 0 else { break }
            let chunk = Data(buffer[..<count])
            do {
                try writer.write(contentsOf: chunk)
                size += UInt64(chunk.count)
                if size > limit {
                    try writer.close()
                    let (rotated, newStart) = try open(file, rotating: previous)
                    writer = rotated
                    size = newStart
                    state.withLock { $0.start = newStart }
                }
                failing = false
            } catch {
                // One entry per stretch of failures, not one per chunk.
                if !failing {
                    Log.runtime.error("writing \(file.path, privacy: .public) failed: \(error, privacy: .public)")
                }
                failing = true
            }
        }
        do {
            try writer.close()
            try output.close()
        } catch {
            Log.runtime.error("closing the core's log failed: \(error, privacy: .public)")
        }
    }

    /// Opens `file` for appending, first moving it to `previous` if it is past the limit.
    private static func open(_ file: URL, rotating previous: URL) throws -> (FileHandle, UInt64) {
        let manager = FileManager.default
        if manager.fileExists(atPath: file.path) {
            let size = try manager.attributesOfItem(atPath: file.path)[.size] as? UInt64 ?? 0
            if size > limit {
                if manager.fileExists(atPath: previous.path) { try manager.removeItem(at: previous) }
                try manager.moveItem(at: file, to: previous)
            }
        }
        if !manager.fileExists(atPath: file.path),
            !manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
        }
        let handle = try FileHandle(forWritingTo: file)
        do {
            let offset = try handle.seekToEnd()
            return (handle, offset)
        } catch {
            do {
                try handle.close()
            } catch let closing {
                Log.runtime.error("closing \(file.path, privacy: .public) failed: \(closing, privacy: .public)")
            }
            throw error
        }
    }
}
