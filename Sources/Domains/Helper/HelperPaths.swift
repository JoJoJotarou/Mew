import Darwin
import Foundation

/// Root-owned filesystem layout and pure path-containment validation for the network helper.
public enum HelperPaths {
    public enum PathValidationError: Error, Sendable, Equatable {
        case emptyPath
        case pathTooLong
        case containsNulByte
        case containsControlCharacter
        case notAbsolute
        case containsTraversal
        case outsideRoot
        case symlinkEscape
    }

    public static let rootDirectory = URL(
        fileURLWithPath: "/Library/Application Support/\(HelperIdentity.appBundleIdentifier)",
        isDirectory: true
    )

    public static let runtimeDirectory = rootDirectory.appendingPathComponent("runtime", isDirectory: true)
    public static let stateDirectory = rootDirectory.appendingPathComponent("state", isDirectory: true)
    public static let logsDirectory = rootDirectory.appendingPathComponent("logs", isDirectory: true)
    public static let systemProxyJournalURL = stateDirectory.appendingPathComponent(
        "system-proxy-journal.json",
        isDirectory: false
    )

    /// Parameterized filesystem layout for the network helper so tests can isolate all writes
    /// inside a temporary directory and never touch `/Library/Application Support/`.
    public struct Layout: Sendable, Equatable {
        public let rootDirectory: URL
        public let runtimeDirectory: URL
        public let stateDirectory: URL
        public let logsDirectory: URL
        public let corePIDFileURL: URL
        public let forwardingMarkerURL: URL
        public let systemProxyJournalURL: URL

        public init(baseDirectory: URL = HelperPaths.rootDirectory) {
            self.rootDirectory = baseDirectory
            self.runtimeDirectory = baseDirectory.appendingPathComponent("runtime", isDirectory: true)
            self.stateDirectory = baseDirectory.appendingPathComponent("state", isDirectory: true)
            self.logsDirectory = baseDirectory.appendingPathComponent("logs", isDirectory: true)
            self.corePIDFileURL = self.runtimeDirectory.appendingPathComponent("core.pid", isDirectory: false)
            self.forwardingMarkerURL = self.stateDirectory.appendingPathComponent("core.forwarding", isDirectory: false)
            self.systemProxyJournalURL = self.stateDirectory.appendingPathComponent(
                "system-proxy-journal.json",
                isDirectory: false
            )
        }
    }

    /// Validates that `candidatePath` is an absolute path contained within `rootPath`,
    /// rejecting empty paths, NUL bytes, `..` traversal components, prefix confusion, and symlink escapes.
    ///
    /// When `allowRootItself` is `false`, `candidatePath` must resolve strictly inside `rootPath`.
    public static func validateContainedPath(
        _ candidatePath: String,
        inside rootPath: String,
        allowRootItself: Bool = true,
        resolveSymlinks: Bool = true
    ) -> Result<String, PathValidationError> {
        guard !candidatePath.isEmpty, !rootPath.isEmpty else {
            return .failure(.emptyPath)
        }
        guard candidatePath.utf8.count < Int(PATH_MAX), rootPath.utf8.count < Int(PATH_MAX) else {
            return .failure(.pathTooLong)
        }
        guard !candidatePath.utf8.contains(0), !rootPath.utf8.contains(0) else {
            return .failure(.containsNulByte)
        }
        guard !containsControlCharacter(candidatePath), !containsControlCharacter(rootPath) else {
            return .failure(.containsControlCharacter)
        }
        guard candidatePath.hasPrefix("/"), rootPath.hasPrefix("/") else {
            return .failure(.notAbsolute)
        }
        if containsParentTraversal(candidatePath) || containsParentTraversal(rootPath) {
            return .failure(.containsTraversal)
        }

        let lexicalRoot = normalizeLexical(rootPath)
        let lexicalCandidate = normalizeLexical(candidatePath)
        guard isPath(lexicalCandidate, containedIn: lexicalRoot, allowEqual: allowRootItself) else {
            return .failure(.outsideRoot)
        }

        guard resolveSymlinks else {
            return .success(lexicalCandidate)
        }

        let canonicalRoot = resolveDeepestExistingAncestor(lexicalRoot)

        // Check every intermediate component under rootPath for symlinks (including dangling ones).
        let relativeSuffix = relativeSubpath(of: lexicalCandidate, under: lexicalRoot)
        if !relativeSuffix.isEmpty {
            var current = canonicalRoot
            for component in relativeSuffix.split(separator: "/") {
                current = joinPath(current, String(component))
                var st = stat()
                if lstat(current, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
                    guard let resolved = realPath(current) else {
                        return .failure(.symlinkEscape)
                    }
                    guard isPath(resolved, containedIn: canonicalRoot, allowEqual: allowRootItself) else {
                        return .failure(.symlinkEscape)
                    }
                }
            }
        }

        let canonicalCandidate = resolveDeepestExistingAncestor(lexicalCandidate)
        guard isPath(canonicalCandidate, containedIn: canonicalRoot, allowEqual: allowRootItself) else {
            return .failure(.symlinkEscape)
        }

        return .success(canonicalCandidate)
    }

    private static func containsControlCharacter(_ path: String) -> Bool {
        path.utf8.contains { ($0 >= 0x01 && $0 <= 0x1F) || $0 == 0x7F }
    }

    private static func containsParentTraversal(_ path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    private static func normalizeLexical(_ path: String) -> String {
        var components: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            components.append(component)
        }
        return "/" + components.joined(separator: "/")
    }

    private static func isPath(_ candidate: String, containedIn root: String, allowEqual: Bool) -> Bool {
        if candidate == root {
            return allowEqual
        }
        if root == "/" {
            return candidate.hasPrefix("/")
        }
        return candidate.hasPrefix(root + "/")
    }

    private static func relativeSubpath(of candidate: String, under root: String) -> String {
        if candidate == root { return "" }
        if root == "/" {
            return String(candidate.dropFirst())
        }
        return String(candidate.dropFirst(root.count + 1))
    }

    private static func joinPath(_ base: String, _ component: String) -> String {
        if base == "/" {
            return "/" + component
        }
        return base + "/" + component
    }

    private static func realPath(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard Darwin.realpath(path, &buffer) != nil else {
            return nil
        }
        let nulIndex = buffer.firstIndex(of: 0) ?? buffer.endIndex
        let bytes = buffer[..<nulIndex].map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func resolveDeepestExistingAncestor(_ lexicalPath: String) -> String {
        if let resolved = realPath(lexicalPath) {
            return resolved
        }

        var remaining: [String] = []
        var cursor = lexicalPath
        while cursor != "/" {
            if let resolved = realPath(cursor) {
                var result = resolved
                for component in remaining.reversed() {
                    result = joinPath(result, component)
                }
                return result
            }
            let url = URL(fileURLWithPath: cursor)
            remaining.append(url.lastPathComponent)
            let parent = url.deletingLastPathComponent().path
            if parent == cursor { break }
            cursor = parent
        }
        return lexicalPath
    }
}
