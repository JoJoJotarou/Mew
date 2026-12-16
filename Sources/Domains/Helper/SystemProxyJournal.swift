import Darwin
import Foundation

/// Proxy configuration for a single protocol (HTTP, HTTPS, or SOCKS) on a macOS network service.
public struct ProtocolProxySetting: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var host: String?
    public var port: Int?

    public static let disabled = ProtocolProxySetting(enabled: false, host: nil, port: nil)

    public init(enabled: Bool = false, host: String? = nil, port: Int? = nil) {
        self.enabled = enabled
        self.host = host
        self.port = port
    }
}

/// Snapshot of the proxy fields Mew manages on a single macOS `SCNetworkService`.
public struct ServiceProxyState: Codable, Sendable, Equatable {
    public var http: ProtocolProxySetting
    public var https: ProtocolProxySetting
    public var socks: ProtocolProxySetting
    /// `nil` when `kSCPropNetProxiesExceptionsList` was absent from the service dictionary.
    public var bypassDomains: [String]?
    /// Preserves the original `kSCPropNetProxiesExcludeSimpleHostnames` key presence and value.
    public var excludeSimpleHostnames: Bool?
    /// Preserves the original `kSCPropNetProxiesProxyAutoConfigEnable` key presence and value.
    public var autoConfigEnabled: Bool?
    /// Preserves the original `kSCPropNetProxiesProxyAutoDiscoveryEnable` key presence and value.
    public var autoDiscoveryEnabled: Bool?

    public init(
        http: ProtocolProxySetting = .disabled,
        https: ProtocolProxySetting = .disabled,
        socks: ProtocolProxySetting = .disabled,
        bypassDomains: [String]? = nil,
        excludeSimpleHostnames: Bool? = nil,
        autoConfigEnabled: Bool? = nil,
        autoDiscoveryEnabled: Bool? = nil
    ) {
        self.http = http
        self.https = https
        self.socks = socks
        self.bypassDomains = bypassDomains
        self.excludeSimpleHostnames = excludeSimpleHostnames
        self.autoConfigEnabled = autoConfigEnabled
        self.autoDiscoveryEnabled = autoDiscoveryEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case http
        case https
        case socks
        case bypassDomains
        case excludeSimpleHostnames
        case autoConfigEnabled
        case autoDiscoveryEnabled
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.http = try container.decode(ProtocolProxySetting.self, forKey: .http)
        self.https = try container.decode(ProtocolProxySetting.self, forKey: .https)
        self.socks = try container.decode(ProtocolProxySetting.self, forKey: .socks)
        self.bypassDomains = try container.decodeIfPresent([String].self, forKey: .bypassDomains)
        self.excludeSimpleHostnames = try container.decodeIfPresent(Bool.self, forKey: .excludeSimpleHostnames)
        self.autoConfigEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoConfigEnabled)
        self.autoDiscoveryEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoDiscoveryEnabled)
    }
}

/// Per-service recovery record pairing the true pre-Mew snapshot with the settings Mew applied.
public struct ServiceProxyJournalEntry: Codable, Sendable, Equatable {
    public static let maxPreviousAppliedCount = 8

    public var serviceID: String
    public var original: ServiceProxyState
    public var applied: ServiceProxyState
    /// Prior Mew-applied states retained across re-apply transitions so a crash between
    /// writing the updated journal and committing `SCPreferences` still restores `original`.
    public var previousApplied: [ServiceProxyState]

    public var allAppliedStates: [ServiceProxyState] {
        [applied] + previousApplied
    }

    public init(
        serviceID: String,
        original: ServiceProxyState,
        applied: ServiceProxyState,
        previousApplied: [ServiceProxyState] = []
    ) {
        self.serviceID = serviceID
        self.original = original
        self.applied = applied
        self.previousApplied = previousApplied
    }

    private enum CodingKeys: String, CodingKey {
        case serviceID
        case original
        case applied
        case previousApplied
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.serviceID = try container.decode(String.self, forKey: .serviceID)
        self.original = try container.decode(ServiceProxyState.self, forKey: .original)
        self.applied = try container.decode(ServiceProxyState.self, forKey: .applied)
        self.previousApplied =
            try container.decodeIfPresent([ServiceProxyState].self, forKey: .previousApplied) ?? []
    }
}

/// Persistent recovery journal written before mutating macOS system proxy preferences.
public struct SystemProxyJournal: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var entries: [ServiceProxyJournalEntry]

    public init(
        version: Int = SystemProxyJournal.currentVersion,
        entries: [ServiceProxyJournalEntry]
    ) {
        self.version = version
        self.entries = entries
    }

    /// Computes the safe restored state for one service by comparing each protocol and bypass
    /// field independently against any state Mew applied (current or prior re-apply state).
    ///
    /// Any field still matching a Mew-applied state is restored to `entry.original`.
    /// Any field modified externally while Mew was active is preserved verbatim.
    public static func computeRestoredState(
        current: ServiceProxyState,
        entry: ServiceProxyJournalEntry
    ) -> ServiceProxyState {
        let appliedStates = entry.allAppliedStates
        return ServiceProxyState(
            http: appliedStates.contains { current.http == $0.http } ? entry.original.http : current.http,
            https: appliedStates.contains { current.https == $0.https } ? entry.original.https : current.https,
            socks: appliedStates.contains { current.socks == $0.socks } ? entry.original.socks : current.socks,
            bypassDomains: appliedStates.contains { bypassListsEquivalent(current.bypassDomains, $0.bypassDomains) }
                ? entry.original.bypassDomains
                : current.bypassDomains,
            excludeSimpleHostnames: appliedStates.contains {
                current.excludeSimpleHostnames == $0.excludeSimpleHostnames
            }
                ? entry.original.excludeSimpleHostnames
                : current.excludeSimpleHostnames,
            autoConfigEnabled: appliedStates.contains {
                current.autoConfigEnabled == $0.autoConfigEnabled
            }
                ? entry.original.autoConfigEnabled
                : current.autoConfigEnabled,
            autoDiscoveryEnabled: appliedStates.contains {
                current.autoDiscoveryEnabled == $0.autoDiscoveryEnabled
            }
                ? entry.original.autoDiscoveryEnabled
                : current.autoDiscoveryEnabled
        )
    }

    private static func bypassListsEquivalent(_ lhs: [String]?, _ rhs: [String]?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (let left?, let right?):
            return left.count == right.count && Set(left) == Set(right)
        default:
            return false
        }
    }
}

public enum SystemProxyJournalError: Error, Sendable, Equatable {
    case invalidPath(String)
    case symlinkDetected(String)
    case notRegularFile(String)
    case notDirectory(String)
    case insecurePermissions(String)
    case fileTooLarge(actual: Int, limit: Int)
    case unsupportedVersion(Int)
    case encodingFailed
    case decodingFailed
    case ioFailed(operation: String, errno: Int32)
}

/// Atomic, symlink-safe persistence for `SystemProxyJournal`.
public struct SystemProxyJournalStore: Sendable {
    public static let maxJournalBytes = 1024 * 1024

    public let journalURL: URL
    public let requireRootOwnership: Bool

    public init(
        journalURL: URL = HelperPaths.systemProxyJournalURL,
        requireRootOwnership: Bool = geteuid() == 0
    ) {
        self.journalURL = journalURL
        self.requireRootOwnership = requireRootOwnership
    }

    public func write(_ journal: SystemProxyJournal) throws(SystemProxyJournalError) {
        guard journal.version == SystemProxyJournal.currentVersion else {
            throw .unsupportedVersion(journal.version)
        }

        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(journal)
        } catch {
            throw .encodingFailed
        }

        guard data.count <= Self.maxJournalBytes else {
            throw .fileTooLarge(actual: data.count, limit: Self.maxJournalBytes)
        }

        let paths = try validatedPaths()
        try ensureParentDirectory(at: paths.parentPath)
        try ensureTargetIsNotSymlinkOrSpecial(at: paths.journalPath)

        let tempName = ".\(paths.fileName).tmp.\(UUID().uuidString)"
        let tempPath = URL(fileURLWithPath: paths.parentPath, isDirectory: true)
            .appendingPathComponent(tempName, isDirectory: false)
            .path

        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            let err = errno
            if err == ELOOP {
                throw .symlinkDetected(tempPath)
            }
            throw .ioFailed(operation: "open", errno: err)
        }

        var fdClosed = false
        var committed = false
        defer {
            if !fdClosed {
                _ = close(fd)
            }
            if !committed {
                _ = unlink(tempPath)
            }
        }

        guard fchmod(fd, 0o600) == 0 else {
            throw .ioFailed(operation: "fchmod", errno: errno)
        }

        try writeAll(data, to: fd)

        guard fsync(fd) == 0 else {
            throw .ioFailed(operation: "fsync", errno: errno)
        }

        let closeResult = close(fd)
        fdClosed = true
        guard closeResult == 0 else {
            throw .ioFailed(operation: "close", errno: errno)
        }

        try ensureTargetIsNotSymlinkOrSpecial(at: paths.journalPath)

        guard rename(tempPath, paths.journalPath) == 0 else {
            throw .ioFailed(operation: "rename", errno: errno)
        }
        committed = true

        // Best-effort parent directory fsync for crash durability.
        let dirFD = open(paths.parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dirFD >= 0 {
            _ = fsync(dirFD)
            _ = close(dirFD)
        }
    }

    public func read() throws(SystemProxyJournalError) -> SystemProxyJournal? {
        let paths = try validatedPaths()

        var parentStat = stat()
        if lstat(paths.parentPath, &parentStat) != 0 {
            let err = errno
            if err == ENOENT {
                return nil
            }
            throw .ioFailed(operation: "lstat", errno: err)
        }
        if (parentStat.st_mode & S_IFMT) == S_IFLNK {
            throw .symlinkDetected(paths.parentPath)
        }
        guard (parentStat.st_mode & S_IFMT) == S_IFDIR else {
            throw .notDirectory(paths.parentPath)
        }
        try validateParentDirectoryOwnershipAndPermissions(parentStat, at: paths.parentPath)

        try ensureTargetIsNotSymlinkOrSpecial(at: paths.journalPath)

        // Use O_NONBLOCK so a FIFO planted in the window after lstat can never block the daemon.
        let fd = open(paths.journalPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            let err = errno
            if err == ENOENT {
                return nil
            }
            if err == ELOOP {
                throw .symlinkDetected(paths.journalPath)
            }
            throw .ioFailed(operation: "open", errno: err)
        }
        defer {
            _ = close(fd)
        }

        var fileStat = stat()
        guard fstat(fd, &fileStat) == 0 else {
            throw .ioFailed(operation: "fstat", errno: errno)
        }
        guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
            throw .notRegularFile(paths.journalPath)
        }
        if requireRootOwnership && (fileStat.st_uid != 0 || (fileStat.st_mode & 0o077) != 0) {
            throw .insecurePermissions(paths.journalPath)
        }
        if fileStat.st_size > Int64(Self.maxJournalBytes) {
            throw .fileTooLarge(actual: Int(fileStat.st_size), limit: Self.maxJournalBytes)
        }

        let data = try readBounded(from: fd, limit: Self.maxJournalBytes)

        let journal: SystemProxyJournal
        do {
            journal = try JSONDecoder().decode(SystemProxyJournal.self, from: data)
        } catch {
            throw .decodingFailed
        }

        guard journal.version == SystemProxyJournal.currentVersion else {
            throw .unsupportedVersion(journal.version)
        }

        return journal
    }

    public func remove() throws(SystemProxyJournalError) {
        let paths = try validatedPaths()

        var parentStat = stat()
        if lstat(paths.parentPath, &parentStat) != 0 {
            let err = errno
            if err == ENOENT {
                return
            }
            throw .ioFailed(operation: "lstat", errno: err)
        }
        if (parentStat.st_mode & S_IFMT) == S_IFLNK {
            throw .symlinkDetected(paths.parentPath)
        }
        guard (parentStat.st_mode & S_IFMT) == S_IFDIR else {
            throw .notDirectory(paths.parentPath)
        }
        try validateParentDirectoryOwnershipAndPermissions(parentStat, at: paths.parentPath)

        if unlink(paths.journalPath) != 0 {
            let err = errno
            if err != ENOENT {
                throw .ioFailed(operation: "unlink", errno: err)
            }
        }
    }

    private struct ValidatedPaths {
        let journalPath: String
        let parentPath: String
        let fileName: String
    }

    private func validatedPaths() throws(SystemProxyJournalError) -> ValidatedPaths {
        guard journalURL.isFileURL else {
            throw .invalidPath(journalURL.absoluteString)
        }
        let journalPath = journalURL.path
        guard !journalPath.isEmpty,
            journalPath.hasPrefix("/"),
            !journalPath.utf8.contains(0)
        else {
            throw .invalidPath(journalPath)
        }
        let parentPath = journalURL.deletingLastPathComponent().path
        let fileName = journalURL.lastPathComponent
        guard !parentPath.isEmpty,
            !fileName.isEmpty,
            fileName != ".",
            fileName != "..",
            fileName != "/"
        else {
            throw .invalidPath(journalPath)
        }
        return ValidatedPaths(journalPath: journalPath, parentPath: parentPath, fileName: fileName)
    }

    private func ensureParentDirectory(at parentPath: String) throws(SystemProxyJournalError) {
        var st = stat()
        if lstat(parentPath, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw .symlinkDetected(parentPath)
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw .notDirectory(parentPath)
            }
            try validateParentDirectoryOwnershipAndPermissions(st, at: parentPath)
            return
        }

        let initialErrno = errno
        guard initialErrno == ENOENT else {
            throw .ioFailed(operation: "lstat", errno: initialErrno)
        }

        var missingComponents: [String] = []
        var cursor = parentPath
        while cursor != "/" {
            var cursorStat = stat()
            if lstat(cursor, &cursorStat) == 0 {
                if (cursorStat.st_mode & S_IFMT) == S_IFLNK {
                    throw .symlinkDetected(cursor)
                }
                guard (cursorStat.st_mode & S_IFMT) == S_IFDIR else {
                    throw .notDirectory(cursor)
                }
                break
            }
            let err = errno
            guard err == ENOENT else {
                throw .ioFailed(operation: "lstat", errno: err)
            }
            let url = URL(fileURLWithPath: cursor)
            missingComponents.append(url.lastPathComponent)
            let next = url.deletingLastPathComponent().path
            if next == cursor {
                break
            }
            cursor = next
        }

        var current = cursor
        for component in missingComponents.reversed() {
            current = current == "/" ? "/\(component)" : "\(current)/\(component)"
            if mkdir(current, 0o700) != 0 {
                let err = errno
                if err == EEXIST {
                    var existingStat = stat()
                    guard lstat(current, &existingStat) == 0 else {
                        throw .ioFailed(operation: "lstat", errno: errno)
                    }
                    if (existingStat.st_mode & S_IFMT) == S_IFLNK {
                        throw .symlinkDetected(current)
                    }
                    guard (existingStat.st_mode & S_IFMT) == S_IFDIR else {
                        throw .notDirectory(current)
                    }
                } else {
                    throw .ioFailed(operation: "mkdir", errno: err)
                }
            }
        }

        var finalStat = stat()
        guard lstat(parentPath, &finalStat) == 0 else {
            throw .ioFailed(operation: "lstat", errno: errno)
        }
        if (finalStat.st_mode & S_IFMT) == S_IFLNK {
            throw .symlinkDetected(parentPath)
        }
        guard (finalStat.st_mode & S_IFMT) == S_IFDIR else {
            throw .notDirectory(parentPath)
        }
        try validateParentDirectoryOwnershipAndPermissions(finalStat, at: parentPath)
    }

    private func validateParentDirectoryOwnershipAndPermissions(
        _ parentStat: stat,
        at parentPath: String
    ) throws(SystemProxyJournalError) {
        // Parent `state/` is shared with `core.forwarding` (0o755 so the unprivileged host app
        // can check readiness), so require root ownership and forbid group/other write bits (0o022)
        // while keeping the journal file itself strictly 0o600 (`& 0o077 == 0`).
        if requireRootOwnership && (parentStat.st_uid != 0 || (parentStat.st_mode & 0o022) != 0) {
            throw .insecurePermissions(parentPath)
        }
    }

    private func ensureTargetIsNotSymlinkOrSpecial(at path: String) throws(SystemProxyJournalError) {
        var st = stat()
        if lstat(path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw .symlinkDetected(path)
            }
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                throw .notRegularFile(path)
            }
            return
        }
        let err = errno
        if err != ENOENT {
            throw .ioFailed(operation: "lstat", errno: err)
        }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws(SystemProxyJournalError) {
        let total = data.count
        var offset = 0
        var writeErrno: Int32 = 0
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            while offset < total {
                let written = Darwin.write(fd, baseAddress.advanced(by: offset), total - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    writeErrno = errno
                    return
                }
                offset += written
            }
        }
        if writeErrno != 0 {
            throw .ioFailed(operation: "write", errno: writeErrno)
        }
    }

    private func readBounded(from fd: Int32, limit: Int) throws(SystemProxyJournalError) -> Data {
        var result = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let remainingAllowable = (limit + 1) - result.count
            let bytesToRead = min(chunk.count, remainingAllowable)
            let count = chunk.withUnsafeMutableBytes { buffer -> Int in
                guard let baseAddress = buffer.baseAddress else { return 0 }
                return Darwin.read(fd, baseAddress, bytesToRead)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw .ioFailed(operation: "read", errno: errno)
            }
            if count == 0 {
                break
            }
            result.append(contentsOf: chunk.prefix(count))
            if result.count > limit {
                throw .fileTooLarge(actual: result.count, limit: limit)
            }
        }
        return result
    }
}
