import Foundation
import Helper
import Testing

final class HelperPathsTests {
    private let tempRoot: URL

    init() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mew-helper-paths-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    @Test func canonicalDirectoryLayout() {
        #expect(HelperPaths.rootDirectory.path == "/Library/Application Support/io.github.jojojotarou.mew")
        #expect(HelperPaths.runtimeDirectory.path == "/Library/Application Support/io.github.jojojotarou.mew/runtime")
        #expect(HelperPaths.stateDirectory.path == "/Library/Application Support/io.github.jojojotarou.mew/state")
        #expect(HelperPaths.logsDirectory.path == "/Library/Application Support/io.github.jojojotarou.mew/logs")
        #expect(
            HelperPaths.systemProxyJournalURL.path
                == "/Library/Application Support/io.github.jojojotarou.mew/state/system-proxy-journal.json"
        )
    }

    @Test func lexicalValidationRejectsUnsafePaths() {
        let root = "/Library/Application Support/io.github.jojojotarou.mew"

        #expect(HelperPaths.validateContainedPath("", inside: root, resolveSymlinks: false) == .failure(.emptyPath))
        #expect(HelperPaths.validateContainedPath("/a", inside: "", resolveSymlinks: false) == .failure(.emptyPath))
        #expect(
            HelperPaths.validateContainedPath("\(root)/a\0b", inside: root, resolveSymlinks: false)
                == .failure(.containsNulByte)
        )
        #expect(
            HelperPaths.validateContainedPath("\(root)/a\nb", inside: root, resolveSymlinks: false)
                == .failure(.containsControlCharacter)
        )
        #expect(
            HelperPaths.validateContainedPath("\(root)/a\u{1B}b", inside: root, resolveSymlinks: false)
                == .failure(.containsControlCharacter)
        )
        #expect(
            HelperPaths.validateContainedPath("\(root)/a\u{7F}b", inside: root, resolveSymlinks: false)
                == .failure(.containsControlCharacter)
        )
        let overlong = "\(root)/" + String(repeating: "a", count: Int(PATH_MAX))
        #expect(
            HelperPaths.validateContainedPath(overlong, inside: root, resolveSymlinks: false)
                == .failure(.pathTooLong)
        )
        #expect(
            HelperPaths.validateContainedPath("relative/path", inside: root, resolveSymlinks: false)
                == .failure(.notAbsolute)
        )
        #expect(
            HelperPaths.validateContainedPath("\(root)/../etc/passwd", inside: root, resolveSymlinks: false)
                == .failure(.containsTraversal)
        )
        #expect(
            HelperPaths.validateContainedPath("\(root)/runtime/../state/x", inside: root, resolveSymlinks: false)
                == .failure(.containsTraversal)
        )
        #expect(
            HelperPaths.validateContainedPath("\(root)-evil/file", inside: root, resolveSymlinks: false)
                == .failure(.outsideRoot)
        )
        #expect(
            HelperPaths.validateContainedPath(root, inside: root, allowRootItself: false, resolveSymlinks: false)
                == .failure(.outsideRoot)
        )
        #expect(
            HelperPaths.validateContainedPath(root, inside: root, allowRootItself: true, resolveSymlinks: false)
                == .success(root)
        )
        #expect(
            HelperPaths.validateContainedPath(
                "\(root)//runtime/./config.yaml",
                inside: root,
                allowRootItself: false,
                resolveSymlinks: false
            ) == .success("\(root)/runtime/config.yaml")
        )
    }

    @Test func symlinkEscapeIsRejected() throws {
        let insideDir = tempRoot.appendingPathComponent("inside", isDirectory: true)
        let outsideDir = tempRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: insideDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let outsideFile = outsideDir.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: outsideFile)

        // Symlinked file pointing outside root.
        let escapedFileLink = insideDir.appendingPathComponent("escape-file")
        try FileManager.default.createSymbolicLink(at: escapedFileLink, withDestinationURL: outsideFile)
        #expect(
            HelperPaths.validateContainedPath(escapedFileLink.path, inside: insideDir.path)
                == .failure(.symlinkEscape)
        )

        // Symlinked directory pointing outside root, with non-existent child.
        let escapedDirLink = insideDir.appendingPathComponent("escape-dir")
        try FileManager.default.createSymbolicLink(at: escapedDirLink, withDestinationURL: outsideDir)
        let nestedThroughEscape = escapedDirLink.appendingPathComponent("new-file.yaml")
        #expect(
            HelperPaths.validateContainedPath(nestedThroughEscape.path, inside: insideDir.path)
                == .failure(.symlinkEscape)
        )

        // Dangling symlink pointing outside root.
        let danglingLink = insideDir.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(
            atPath: danglingLink.path,
            withDestinationPath: outsideDir.appendingPathComponent("missing").path
        )
        #expect(
            HelperPaths.validateContainedPath(danglingLink.path, inside: insideDir.path)
                == .failure(.symlinkEscape)
        )

        // Safe internal symlink pointing to a real file inside root.
        let realInternalFile = insideDir.appendingPathComponent("real.txt")
        try Data("ok".utf8).write(to: realInternalFile)
        let internalLink = insideDir.appendingPathComponent("internal-link")
        try FileManager.default.createSymbolicLink(at: internalLink, withDestinationURL: realInternalFile)
        let result = HelperPaths.validateContainedPath(internalLink.path, inside: insideDir.path)
        let resolvedPath = try result.get()
        #expect(resolvedPath.hasSuffix("/inside/real.txt"))
    }
}
