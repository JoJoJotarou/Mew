import CryptoKit
import Darwin
import Dispatch
import Foundation
import Security
import os

/// Parsed semantic version used for anti-downgrade verification of the core binary.
public struct HelperCoreVersion: Sendable, Equatable, Comparable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withoutPrefix: Substring =
            if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
                trimmed.dropFirst()
            } else {
                trimmed[...]
            }
        let mainAndPre = withoutPrefix.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let numericPart = mainAndPre.first, !numericPart.isEmpty else { return nil }
        let components = numericPart.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(components.count) else { return nil }
        var numbers: [Int] = []
        numbers.reserveCapacity(3)
        for component in components {
            guard !component.isEmpty, component.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
                let value = Int(component)
            else {
                return nil
            }
            numbers.append(value)
        }
        self.major = numbers[0]
        self.minor = numbers[1]
        self.patch = numbers.count == 3 ? numbers[2] : 0
        if mainAndPre.count == 2 {
            let pre = String(mainAndPre[1])
            guard !pre.isEmpty else { return nil }
            self.prerelease = pre
        } else {
            self.prerelease = nil
        }
    }

    public static func < (lhs: HelperCoreVersion, rhs: HelperCoreVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (nil, .some):
            return false
        case (.some, nil):
            return true
        case (.some(let lPre), .some(let rPre)):
            return comparePrerelease(lPre, rPre)
        }
    }

    private static func comparePrerelease(_ lhs: String, _ rhs: String) -> Bool {
        let lParts = lhs.split(separator: ".", omittingEmptySubsequences: false)
        let rParts = rhs.split(separator: ".", omittingEmptySubsequences: false)
        let count = min(lParts.count, rParts.count)
        for index in 0..<count {
            let left = lParts[index]
            let right = rParts[index]
            if left == right { continue }
            if let lNum = Int(left), let rNum = Int(right) {
                return lNum < rNum
            }
            return left < right
        }
        return lParts.count < rParts.count
    }
}

public enum BinaryIntegrityError: Error, Sendable, Equatable {
    case symlinkRejected
    case openFailed(Int32)
    case statFailed(Int32)
    case notRegularFile
    case readFailed(Int32)
    case stagingFailed(Int32)
    case invalidExpectedSHA256
    case sha256Mismatch
    case invalidCodeSignature(String)
    case versionProbeTimedOut
    case versionUnavailable
    case invalidVersionFormat(String)
    case downgradeRejected(actual: String, minimum: String)
}

public struct VerifiedBinary: Sendable, Equatable {
    public let path: String
    public let sha256: String
    public let device: dev_t
    public let inode: ino_t

    public init(path: String, sha256: String, device: dev_t, inode: ino_t) {
        self.path = path
        self.sha256 = sha256
        self.device = device
        self.inode = inode
    }
}

/// Hardened pre-exec verifier and stager for the root helper's core binary.
///
/// Eliminates TOCTOU between hash verification and execution:
/// 1. Opens the source path with `O_RDONLY | O_NOFOLLOW | O_CLOEXEC` and verifies `fstat` `S_ISREG`.
/// 2. Streams the exact source bytes in a single pass into a newly created `0700` file inside the
///    root-owned `0700` staging directory (`O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC`)
///    while computing SHA-256 over the exact bytes written.
/// 3. Compares the digest in constant time against `expectedSHA256` before any execution; unlinks
///    the staged file immediately on mismatch.
/// 4. Runs `SecStaticCode` signature verification and bounded `-v` version probing strictly on the
///    staged file inside the `0700` root-owned directory.
///
/// Code-signature policy (see D1 and `App/AGENTS.md`):
/// - Developer ID builds (`!requiredTeamIdentifier.isEmpty`): enforces
///   `anchor apple generic and certificate leaf[subject.OU] = "<TEAM_ID>"`.
/// - Ad-hoc builds (`requiredTeamIdentifier.isEmpty` with `requireValidCodeSignature == true`):
///   enforces `SecStaticCodeCheckValidity(staticCode, [], nil)` on the staged binary so unsigned or
///   corrupted binaries are rejected even without a Developer ID team; the trust boundary in ad-hoc
///   mode is the app bundle itself (installed in `/Applications/Mew.app`) paired with the caller's
///   pinned CDHash.
/// - `requireValidCodeSignature == false` is intended strictly for unit tests that execute shell
///   script fixtures.
public struct BinaryIntegrityVerifier: Sendable {
    public typealias SignatureVerifier =
        @Sendable (_ path: String, _ teamIdentifier: String) -> Result<Void, BinaryIntegrityError>
    public typealias VersionProvider = @Sendable (_ path: String) -> String?

    public static let stagedBinaryPrefix = ".staged-core-"
    public static let defaultVersionProbeTimeout: Duration = .seconds(3)
    private static let maxVersionOutputBytes = 4096

    public let requiredTeamIdentifier: String
    public let requireValidCodeSignature: Bool
    public let minimumCoreVersion: String?
    public let versionProbeTimeout: Duration
    private let signatureVerifier: SignatureVerifier?
    private let versionProvider: VersionProvider?

    public init(
        requiredTeamIdentifier: String = "",
        requireValidCodeSignature: Bool = true,
        minimumCoreVersion: String? = nil,
        versionProbeTimeout: Duration = BinaryIntegrityVerifier.defaultVersionProbeTimeout,
        signatureVerifier: SignatureVerifier? = nil,
        versionProvider: VersionProvider? = nil
    ) {
        self.requiredTeamIdentifier = requiredTeamIdentifier
        self.requireValidCodeSignature = requireValidCodeSignature
        self.minimumCoreVersion = minimumCoreVersion
        self.versionProbeTimeout = versionProbeTimeout
        self.signatureVerifier = signatureVerifier
        self.versionProvider = versionProvider
    }

    /// Reads `MewCoreVersion` from `<appBundlePath>/Contents/Info.plist`, if present and non-empty.
    public static func readHostAppCoreVersion(fromAppBundlePath appBundlePath: String?) -> String? {
        guard let appBundlePath, !appBundlePath.isEmpty else { return nil }
        let plistURL = URL(fileURLWithPath: appBundlePath, isDirectory: true)
            .appendingPathComponent("Contents/Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: plistURL),
            let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
            let dict = object as? [String: Any],
            let version = dict["MewCoreVersion"] as? String,
            !version.isEmpty
        else {
            return nil
        }
        return version
    }

    /// Computes lowercase hex SHA-256 of a regular file opened with `O_NOFOLLOW | O_CLOEXEC`.
    public static func computeSHA256(atPath path: String) -> Result<String, BinaryIntegrityError> {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            return .failure(errno == ELOOP ? .symlinkRejected : .openFailed(errno))
        }
        defer { Darwin.close(fd) }

        var fdStat = stat()
        guard Darwin.fstat(fd, &fdStat) == 0 else {
            return .failure(.statFailed(errno))
        }
        guard (fdStat.st_mode & S_IFMT) == S_IFREG else {
            return .failure(.notRegularFile)
        }
        return hashFileDescriptor(fd)
    }

    /// Verifies `path` against `expectedSHA256`, code-signature policy, and minimum version by
    /// streaming the opened source fd into a fresh `0700` file inside `stagingDirectory`.
    ///
    /// On success, the caller owns the staged file at `VerifiedBinary.path` and must unlink it
    /// once the spawned process terminates (or on launch failure). On failure, the staged file is
    /// unlinked before returning.
    public func verify(
        path: String,
        expectedSHA256: String,
        stagingDirectory: URL
    ) -> Result<VerifiedBinary, BinaryIntegrityError> {
        if case .failure = HelperValidator.validateSHA256Hex(expectedSHA256) {
            return .failure(.invalidExpectedSHA256)
        }

        let srcFD = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard srcFD >= 0 else {
            return .failure(errno == ELOOP ? .symlinkRejected : .openFailed(errno))
        }
        defer { Darwin.close(srcFD) }

        var srcStat = stat()
        guard Darwin.fstat(srcFD, &srcStat) == 0 else {
            return .failure(.statFailed(errno))
        }
        guard (srcStat.st_mode & S_IFMT) == S_IFREG else {
            return .failure(.notRegularFile)
        }

        var dirStat = stat()
        guard Darwin.lstat(stagingDirectory.path, &dirStat) == 0 else {
            return .failure(.stagingFailed(errno))
        }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            return .failure(.stagingFailed(ENOTDIR))
        }
        _ = Darwin.chmod(stagingDirectory.path, 0o700)

        let stagedURL = stagingDirectory.appendingPathComponent(
            "\(Self.stagedBinaryPrefix)\(UUID().uuidString)",
            isDirectory: false
        )
        let rawStagedPath = stagedURL.path

        let dstFD = Darwin.open(rawStagedPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o700)
        guard dstFD >= 0 else {
            return .failure(.stagingFailed(errno))
        }

        var keepStagedFile = false
        defer {
            if !keepStagedFile {
                _ = Darwin.unlink(rawStagedPath)
            }
        }

        guard Darwin.fchmod(dstFD, 0o700) == 0 else {
            let code = errno
            Darwin.close(dstFD)
            return .failure(.stagingFailed(code))
        }

        let actualSHA256: String
        switch Self.streamCopyAndHash(from: srcFD, to: dstFD) {
        case .success(let digest):
            actualSHA256 = digest
        case .failure(let error):
            Darwin.close(dstFD)
            return .failure(error)
        }

        var stagedStat = stat()
        guard Darwin.fstat(dstFD, &stagedStat) == 0 else {
            let code = errno
            Darwin.close(dstFD)
            return .failure(.statFailed(code))
        }

        guard Darwin.close(dstFD) == 0 else {
            return .failure(.stagingFailed(errno))
        }

        let stagedPath = Self.canonicalPath(of: rawStagedPath) ?? rawStagedPath

        // 1. Constant-time SHA-256 verification on the exact bytes written BEFORE touching code signing or exec.
        let expectedLower = expectedSHA256.lowercased()
        guard Self.constantTimeEqual(actualSHA256, expectedLower) else {
            return .failure(.sha256Mismatch)
        }

        // 2. Code signature verification strictly on the staged binary inside 0700 stagingDirectory.
        if let signatureVerifier {
            if case .failure(let error) = signatureVerifier(stagedPath, requiredTeamIdentifier) {
                return .failure(error)
            }
        } else if !requiredTeamIdentifier.isEmpty {
            if case .failure(let error) = Self.verifyCodeSignature(
                atPath: stagedPath,
                teamIdentifier: requiredTeamIdentifier
            ) {
                return .failure(error)
            }
        } else if requireValidCodeSignature {
            if case .failure(let error) = Self.verifyAdHocCodeSignature(atPath: stagedPath) {
                return .failure(error)
            }
        }

        // 3. Anti-downgrade version probe strictly on the staged binary with bounded timeout.
        if let minimumCoreVersion, !minimumCoreVersion.isEmpty {
            guard let minimum = HelperCoreVersion(minimumCoreVersion) else {
                return .failure(.invalidVersionFormat(minimumCoreVersion))
            }
            let actualVersionString: String
            if let versionProvider {
                guard let provided = versionProvider(stagedPath) else {
                    return .failure(.versionUnavailable)
                }
                actualVersionString = provided
            } else {
                switch Self.probeMihomoVersion(atPath: stagedPath, timeout: versionProbeTimeout) {
                case .success(let version):
                    actualVersionString = version
                case .failure(let error):
                    return .failure(error)
                }
            }
            guard let actual = HelperCoreVersion(actualVersionString) else {
                return .failure(.invalidVersionFormat(actualVersionString))
            }
            guard actual >= minimum else {
                return .failure(.downgradeRejected(actual: actualVersionString, minimum: minimumCoreVersion))
            }
        }

        keepStagedFile = true
        return .success(
            VerifiedBinary(
                path: stagedPath,
                sha256: actualSHA256,
                device: stagedStat.st_dev,
                inode: stagedStat.st_ino
            )
        )
    }

    private static func streamCopyAndHash(from srcFD: Int32, to dstFD: Int32) -> Result<String, BinaryIntegrityError> {
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(srcFD, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(.readFailed(errno))
            }
            if count == 0 {
                break
            }
            let writeError: Int32? = buffer.withUnsafeBytes { rawBuffer -> Int32? in
                guard let base = rawBuffer.baseAddress else { return EIO }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                var writtenTotal = 0
                while writtenTotal < count {
                    let written = Darwin.write(dstFD, base.advanced(by: writtenTotal), count - writtenTotal)
                    if written < 0 {
                        if errno == EINTR { continue }
                        return errno
                    }
                    if written == 0 {
                        return EIO
                    }
                    writtenTotal += written
                }
                return nil
            }
            if let writeError {
                return .failure(.stagingFailed(writeError))
            }
        }
        let digest = hasher.finalize()
        return .success(digest.map { String(format: "%02x", $0) }.joined())
    }

    private static func hashFileDescriptor(_ fd: Int32) -> Result<String, BinaryIntegrityError> {
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(.readFailed(errno))
            }
            if count == 0 {
                break
            }
            buffer.withUnsafeBytes { rawBuffer in
                if let base = rawBuffer.baseAddress {
                    hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        let digest = hasher.finalize()
        return .success(digest.map { String(format: "%02x", $0) }.joined())
    }

    private static func canonicalPath(of path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { Darwin.free(resolved) }
        return String(cString: resolved)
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

    /// Verifies that the binary at `path` has a valid Apple-anchored code signature matching `teamIdentifier`.
    public static func verifyCodeSignature(
        atPath path: String,
        teamIdentifier: String
    ) -> Result<Void, BinaryIntegrityError> {
        guard !teamIdentifier.isEmpty,
            teamIdentifier.utf8.allSatisfy({ byte in
                (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
            })
        else {
            return .failure(.invalidCodeSignature("Invalid required team identifier"))
        }

        let url = URL(fileURLWithPath: path)
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let staticCode else {
            return .failure(.invalidCodeSignature("SecStaticCodeCreateWithPath failed (\(createStatus))"))
        }

        let requirementString = "anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
        var requirement: SecRequirement?
        let reqStatus = SecRequirementCreateWithString(requirementString as CFString, [], &requirement)
        guard reqStatus == errSecSuccess, let requirement else {
            return .failure(.invalidCodeSignature("SecRequirementCreateWithString failed (\(reqStatus))"))
        }

        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        let validityStatus = SecStaticCodeCheckValidity(staticCode, flags, requirement)
        guard validityStatus == errSecSuccess else {
            return .failure(.invalidCodeSignature("SecStaticCodeCheckValidity failed (\(validityStatus))"))
        }
        return .success(())
    }

    /// Verifies that the binary at `path` carries a structurally valid code signature (including
    /// ad-hoc signatures when `TEAM_ID` is empty; see D1 and `App/AGENTS.md`).
    public static func verifyAdHocCodeSignature(atPath path: String) -> Result<Void, BinaryIntegrityError> {
        let url = URL(fileURLWithPath: path)
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let staticCode else {
            return .failure(.invalidCodeSignature("SecStaticCodeCreateWithPath failed (\(createStatus))"))
        }

        let validityStatus = SecStaticCodeCheckValidity(staticCode, [], nil)
        guard validityStatus == errSecSuccess else {
            return .failure(.invalidCodeSignature("SecStaticCodeCheckValidity failed (\(validityStatus))"))
        }
        return .success(())
    }

    /// Queries an already SHA-256 and signature-verified mihomo binary for its reported version string (`-v`),
    /// bounded strictly by `timeout` with `SIGTERM` -> `SIGKILL` escalation and a 4096-byte output cap.
    public static func probeMihomoVersion(
        atPath path: String,
        timeout: Duration = BinaryIntegrityVerifier.defaultVersionProbeTimeout
    ) -> Result<String, BinaryIntegrityError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-v"]
        process.environment = ["PATH": "/usr/bin:/bin"]
        let outputPipe = Pipe()
        let (outputReader, outputWriter) = (outputPipe.fileHandleForReading, outputPipe.fileHandleForWriting)
        process.standardOutput = outputWriter
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let exitSemaphore = DispatchSemaphore(value: 0)
        let exitSignaled = OSAllocatedUnfairLock(initialState: false)
        process.terminationHandler = { _ in
            let shouldSignal = exitSignaled.withLock { already -> Bool in
                guard !already else { return false }
                already = true
                return true
            }
            if shouldSignal {
                exitSemaphore.signal()
            }
        }

        do {
            try process.run()
        } catch {
            try? outputWriter.close()
            try? outputReader.close()
            return .failure(.versionUnavailable)
        }
        try? outputWriter.close()

        let readDone = DispatchSemaphore(value: 0)
        let collectedOutput = OSAllocatedUnfairLock<Data>(initialState: Data())
        let maxBytes = maxVersionOutputBytes
        DispatchQueue.global(qos: .userInitiated).async {
            var collected = Data()
            var chunk = [UInt8](repeating: 0, count: 1024)
            while collected.count < maxBytes {
                let remaining = min(chunk.count, maxBytes - collected.count)
                let count = Darwin.read(outputReader.fileDescriptor, &chunk, remaining)
                if count < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if count == 0 {
                    break
                }
                collected.append(contentsOf: chunk[..<count])
            }
            try? outputReader.close()
            let snapshot = collected
            collectedOutput.withLock { $0 = snapshot }
            readDone.signal()
        }

        let waitNanos = dispatchNanoseconds(from: timeout)
        if exitSemaphore.wait(timeout: .now() + .nanoseconds(waitNanos)) == .timedOut {
            let pid = process.processIdentifier
            _ = Darwin.kill(pid, SIGTERM)
            if exitSemaphore.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
                _ = Darwin.kill(pid, SIGKILL)
                _ = exitSemaphore.wait(timeout: .now() + .seconds(1))
            }
            _ = readDone.wait(timeout: .now() + .milliseconds(200))
            return .failure(.versionProbeTimedOut)
        }

        _ = readDone.wait(timeout: .now() + .milliseconds(500))
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            return .failure(.versionUnavailable)
        }
        let data = collectedOutput.withLock { $0 }
        guard let token = extractVersionToken(from: String(decoding: data, as: UTF8.self)) else {
            return .failure(.versionUnavailable)
        }
        return .success(token)
    }

    /// Extracts the first `v<major>.<minor>[.<patch>][-<prerelease>]` token from core `-v` output.
    public static func extractVersionToken(from output: String) -> String? {
        for rawToken in output.split(whereSeparator: { $0.isWhitespace }) {
            let token = String(rawToken)
            if token.hasPrefix("v") || token.hasPrefix("V"), HelperCoreVersion(token) != nil {
                return token
            }
        }
        return nil
    }

    private static func dispatchNanoseconds(from duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        guard seconds >= 0 else { return 0 }
        let secNanos = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
        guard !secNanos.overflow else { return Int.max }
        let subNanos = UInt64(max(0, attoseconds) / 1_000_000_000)
        let total = secNanos.partialValue.addingReportingOverflow(subNanos)
        guard !total.overflow else { return Int.max }
        return Int(min(total.partialValue, UInt64(Int.max)))
    }
}
