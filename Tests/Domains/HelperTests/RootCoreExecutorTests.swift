import CryptoKit
import Darwin
import Dispatch
import Foundation
import Helper
import Testing
import os

private final class NoOpSystemProxyBackend: SystemProxyBackend {
    private final class Session: SystemProxySession {
        func enabledServices() throws(SystemProxyBackendError) -> [SystemProxyServiceRecord] { [] }
        func readProxies(serviceID: String) throws(SystemProxyBackendError) -> ServiceProxyState? { nil }
        func writeProxies(serviceID: String, state: ServiceProxyState) throws(SystemProxyBackendError) {}
        func commitAndApply() throws(SystemProxyBackendError) {}
    }

    func withLockedSession<T: Sendable>(
        _ body: @Sendable (any SystemProxySession) throws(SystemProxyBackendError) -> T
    ) throws(SystemProxyBackendError) -> T {
        try body(Session())
    }
}

private final class NoOpEphemeralDNSBackend: EphemeralDNSBackend {
    func publishDNS(key: String, payload: EphemeralDNSPayload) throws(EphemeralDNSError) {}
    func clearDNS(key: String) throws(EphemeralDNSError) {}
}

private struct AllowAllAuthorizer: ConnectionAuthorizing {
    func authorize(_ connection: NSXPCConnection) -> Result<Void, CallerRejection> {
        .success(())
    }
}

private enum XPCRoundTripError: Error {
    case invalidProxy
}

@Suite(.timeLimit(.minutes(1)))
final class RootCoreExecutorTests {
    private let tempRoot: URL
    private let appBundle: URL
    private let helpersDir: URL
    private let baseDir: URL
    private let layout: HelperPaths.Layout
    private let validSecret = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    /// Verifier configured for unsigned shell-script test fixtures (`requireValidCodeSignature: false`).
    private var scriptFixtureVerifier: BinaryIntegrityVerifier {
        BinaryIntegrityVerifier(requireValidCodeSignature: false)
    }

    init() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mew-root-core-tests-\(UUID().uuidString)", isDirectory: true)
        appBundle = tempRoot.appendingPathComponent("Mew.app", isDirectory: true)
        helpersDir = appBundle.appendingPathComponent("Contents/Helpers", isDirectory: true)
        baseDir = tempRoot.appendingPathComponent("helper-root", isDirectory: true)
        layout = HelperPaths.Layout(baseDirectory: baseDir)
        try FileManager.default.createDirectory(at: helpersDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    @Test func rejectsSymlinkFIFOAndSHA256MismatchWithoutSpawning() async throws {
        let marker = tempRoot.appendingPathComponent("should-not-exist")
        let script = try makeExecutableScript(named: "mihomo", body: "touch '\(marker.path)'\n")
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        let symlink = helpersDir.appendingPathComponent("mihomo-link")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: script)

        let executor = RootCoreExecutor(
            layout: layout,
            verifier: scriptFixtureVerifier,
            portInUseProbe: { _ in false }
        )

        // 1. Symlink rejected via O_NOFOLLOW without spawning.
        let symlinkReq = StartCoreRequest(
            coreBinaryPath: symlink.path,
            coreBinarySHA256: sha,
            configData: Data("mixed-port: 27890\n".utf8),
            mixedPort: 27890,
            controllerPort: 29090,
            controllerSecret: validSecret
        )
        let symlinkResp = await executor.startCore(symlinkReq, resolvedBinaryPath: symlink.path)
        #expect(symlinkResp.error?.code == .coreFailed)
        #expect(symlinkResp.error?.message.contains("symlinkRejected") == true)
        #expect(!FileManager.default.fileExists(atPath: marker.path))

        // 2. SHA-256 mismatch rejected without spawning, leaving no staged binary behind.
        let wrongSHA = String(repeating: "0", count: 64)
        let badHashReq = StartCoreRequest(
            coreBinaryPath: script.path,
            coreBinarySHA256: wrongSHA,
            configData: Data("mixed-port: 27890\n".utf8),
            mixedPort: 27890,
            controllerPort: 29090,
            controllerSecret: validSecret
        )
        let badHashResp = await executor.startCore(badHashReq, resolvedBinaryPath: script.path)
        #expect(badHashResp.error?.code == .coreFailed)
        #expect(badHashResp.error?.message.contains("sha256Mismatch") == true)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(stagedFilesInRuntime().isEmpty)

        // 3. Non-regular file (directory) rejected by fstat S_ISREG.
        try FileManager.default.createDirectory(at: layout.runtimeDirectory, withIntermediateDirectories: true)
        let dirResult = scriptFixtureVerifier.verify(
            path: helpersDir.path,
            expectedSHA256: sha,
            stagingDirectory: layout.runtimeDirectory
        )
        #expect(dirResult == .failure(.notRegularFile))
    }

    @Test func enforcesAdHocCodeSignatureWhenRequiredAndTeamIDIsEmpty() throws {
        try FileManager.default.createDirectory(
            at: layout.runtimeDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let script = try makeExecutableScript(named: "unsigned-mihomo", body: "exit 0\n")
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        // Default BinaryIntegrityVerifier enforces valid code signature even with empty team ID.
        let adHocEnforcingVerifier = BinaryIntegrityVerifier(
            requiredTeamIdentifier: "",
            requireValidCodeSignature: true
        )
        let result = adHocEnforcingVerifier.verify(
            path: script.path,
            expectedSHA256: sha,
            stagingDirectory: layout.runtimeDirectory
        )
        guard case .failure(.invalidCodeSignature) = result else {
            Issue.record("Expected .invalidCodeSignature for unsigned fixture, got \(result)")
            return
        }
        // Failed verification must unlink the staged file.
        #expect(stagedFilesInRuntime().isEmpty)
    }

    @Test func rejectsDowngradedVersionAndReadsHostBundleVersion() async throws {
        // SemVer ordering assertions.
        #expect(try #require(HelperCoreVersion("v1.18.9")) < #require(HelperCoreVersion("v1.19.34")))
        #expect(try #require(HelperCoreVersion("v1.19.34-alpha.1")) < #require(HelperCoreVersion("v1.19.34")))
        #expect(try #require(HelperCoreVersion("v1.19.34")) == #require(HelperCoreVersion("1.19.34")))
        #expect(HelperCoreVersion("not-a-version") == nil)
        #expect(
            BinaryIntegrityVerifier.extractVersionToken(from: "Mihomo Meta v1.19.34 darwin arm64") == "v1.19.34"
        )

        // Info.plist MewCoreVersion extraction.
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>MewCoreVersion</key><string>v1.19.34</string>
            </dict>
            </plist>
            """
        try Data(plist.utf8).write(to: appBundle.appendingPathComponent("Contents/Info.plist"))
        let bundleMinVersion = try #require(
            BinaryIntegrityVerifier.readHostAppCoreVersion(fromAppBundlePath: appBundle.path)
        )
        #expect(bundleMinVersion == "v1.19.34")

        // Downgraded core binary must be rejected before spawning.
        let marker = tempRoot.appendingPathComponent("downgrade-ran")
        let script = try makeExecutableScript(named: "mihomo", body: "touch '\(marker.path)'\n")
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        let downgradingVerifier = BinaryIntegrityVerifier(
            requireValidCodeSignature: false,
            minimumCoreVersion: bundleMinVersion,
            versionProvider: { _ in "v1.18.12" }
        )
        let executor = RootCoreExecutor(
            layout: layout,
            verifier: downgradingVerifier,
            portInUseProbe: { _ in false }
        )
        let request = StartCoreRequest(
            coreBinaryPath: script.path,
            coreBinarySHA256: sha,
            configData: Data("mixed-port: 27890\n".utf8),
            mixedPort: 27890,
            controllerPort: 29090,
            controllerSecret: validSecret
        )
        let response = await executor.startCore(request, resolvedBinaryPath: script.path)
        #expect(response.error?.code == .coreFailed)
        #expect(response.error?.message.contains("downgradeRejected") == true)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(stagedFilesInRuntime().isEmpty)

        // Matching version passes verification and stages into runtimeDirectory.
        let matchingVerifier = BinaryIntegrityVerifier(
            requireValidCodeSignature: false,
            minimumCoreVersion: bundleMinVersion,
            versionProvider: { _ in "v1.19.34" }
        )
        let verified = try matchingVerifier.verify(
            path: script.path,
            expectedSHA256: sha,
            stagingDirectory: layout.runtimeDirectory
        ).get()
        defer { _ = Darwin.unlink(verified.path) }
        #expect(verified.sha256 == sha)
        #expect(verified.path.contains(BinaryIntegrityVerifier.stagedBinaryPrefix))
    }

    @Test func versionProbeTimesOutFastOnHangingBinary() throws {
        let hangingScript = try makeExecutableScript(
            named: "mihomo-hang",
            body: "exec /bin/sleep 30\n"
        )
        let startNanos = DispatchTime.now().uptimeNanoseconds
        let result = BinaryIntegrityVerifier.probeMihomoVersion(
            atPath: hangingScript.path,
            timeout: .milliseconds(200)
        )
        let elapsedMs = (DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000

        #expect(result == .failure(.versionProbeTimedOut))
        #expect(elapsedMs < 3_000)
    }

    @Test func spawnsWithStrippedEnvExactStdinRotatingLogWorkingDirAndCleanStop() async throws {
        let stdinDump = tempRoot.appendingPathComponent("stdin.dump")
        let envDump = tempRoot.appendingPathComponent("env.dump")
        let argsDump = tempRoot.appendingPathComponent("args.dump")
        let cwdDump = tempRoot.appendingPathComponent("cwd.dump")
        let readyMarker = tempRoot.appendingPathComponent("ready.marker")

        let script = try makeExecutableScript(
            named: "mihomo",
            body: """
                printf '%s\n' "$*" > '\(argsDump.path)'
                pwd -P > '\(cwdDump.path)'
                cat > '\(stdinDump.path)'
                /usr/bin/env | /usr/bin/sort > '\(envDump.path)'
                echo "stdout-hello"
                echo "stderr-hello" >&2
                touch '\(readyMarker.path)'
                exec /bin/sleep 60
                """
        )
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()
        let configPayload = Data("mixed-port: 27891\nmode: rule\n# exact-payload\n".utf8)

        let executor = RootCoreExecutor(
            layout: layout,
            verifier: scriptFixtureVerifier,
            portInUseProbe: { _ in false },
            gracefulStopTimeout: .seconds(2)
        )
        let request = StartCoreRequest(
            coreBinaryPath: script.path,
            coreBinarySHA256: sha,
            configData: configPayload,
            mixedPort: 27891,
            controllerPort: 29091,
            controllerSecret: validSecret
        )

        let startReply = await executor.startCore(request, resolvedBinaryPath: script.path)
        let started = try #require(
            startReply.payload, "Unexpected start error: \(String(describing: startReply.error))")
        defer {
            if Self.isAlive(started.pid) {
                _ = Darwin.kill(started.pid, SIGKILL)
            }
        }

        #expect(started.forwardingMarkerPath == layout.forwardingMarkerURL.path)
        #expect(await Self.waitUntilFileAppears(readyMarker, withinSeconds: 15))
        #expect(Self.isAlive(started.pid))

        // Verify exact stdin config payload.
        let receivedStdin = try Data(contentsOf: stdinDump)
        #expect(receivedStdin == configPayload)

        // Verify arguments include `-d <coreHomePath> -f - -post-up touch '<forwardingMarkerPath>'`.
        let receivedArgs = try String(contentsOf: argsDump, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(
            receivedArgs
                == "-d \(layout.runtimeDirectory.path) -f - -post-up touch '\(layout.forwardingMarkerURL.path)'"
        )

        // Verify working directory is layout.runtimeDirectory (m5).
        let receivedCwd = try String(contentsOf: cwdDump, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedCwd = try Self.realPath(layout.runtimeDirectory)
        #expect(receivedCwd == expectedCwd)

        // Verify environment contains ONLY PATH and CLASH_OVERRIDE_SECRET (ignoring /bin/sh's own PWD/SHLVL/_).
        let envLines = try String(contentsOf: envDump, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        let filteredEnv = envLines.filter { line in
            !line.hasPrefix("PWD=") && !line.hasPrefix("SHLVL=") && !line.hasPrefix("_=")
        }
        #expect(
            Set(filteredEnv)
                == Set([
                    "PATH=/usr/bin:/bin",
                    "CLASH_OVERRIDE_SECRET=\(validSecret)",
                ])
        )

        // Verify core.pid recorded the staged executable inside runtimeDirectory (C2).
        let pidFileLines = try String(contentsOf: layout.corePIDFileURL, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        #expect(pidFileLines.count == 2)
        #expect(pidFileLines[0] == "\(started.pid)")
        let stagedPath = pidFileLines[1]
        #expect(stagedPath.hasPrefix(expectedCwd + "/" + BinaryIntegrityVerifier.stagedBinaryPrefix))
        #expect(FileManager.default.fileExists(atPath: stagedPath))

        // Replacing the original source binary after staging must NOT affect the running core,
        // and a subsequent start with the old SHA-256 must fail with sha256Mismatch (C2).
        let evilMarker = tempRoot.appendingPathComponent("evil-ran")
        try Data("#!/bin/sh\ntouch '\(evilMarker.path)'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        // Stop cleanly via terminationHandler (no polling) and verify staged binary is cleaned up.
        let stopReply = await executor.stopCore()
        #expect(stopReply.isSuccess)
        #expect(!Self.isAlive(started.pid))
        #expect(!FileManager.default.fileExists(atPath: layout.corePIDFileURL.path))
        #expect(!FileManager.default.fileExists(atPath: stagedPath))
        #expect(stagedFilesInRuntime().isEmpty)

        // Second start with the old SHA after source swap must fail and never run the swapped binary.
        let swappedReply = await executor.startCore(request, resolvedBinaryPath: script.path)
        #expect(swappedReply.error?.code == .coreFailed)
        #expect(swappedReply.error?.message.contains("sha256Mismatch") == true)
        #expect(!FileManager.default.fileExists(atPath: evilMarker.path))
        #expect(stagedFilesInRuntime().isEmpty)

        // Verify logs/ is 0750 and core.log is 0640 with both stdout & stderr (M4).
        let logsAttrs = try FileManager.default.attributesOfItem(atPath: layout.logsDirectory.path)
        let logsPerms = try #require(logsAttrs[.posixPermissions] as? Int)
        #expect((logsPerms & 0o777) == 0o750)

        let logFile = layout.logsDirectory.appendingPathComponent("core.log")
        let logContents = try String(contentsOf: logFile, encoding: .utf8)
        #expect(logContents.contains("stdout-hello"))
        #expect(logContents.contains("stderr-hello"))
        let attrs = try FileManager.default.attributesOfItem(atPath: logFile.path)
        let perms = try #require(attrs[.posixPermissions] as? Int)
        #expect((perms & 0o777) == 0o640)
    }

    @Test func timesOutCleanlyWhenChildNeverDrainsLargeStdinWithoutDeadlockingActor() async throws {
        // Child ignores stdin completely (pipe buffer fills with >128 KiB config).
        let stuckScript = try makeExecutableScript(
            named: "mihomo-no-stdin",
            body: "exec /bin/sleep 60\n"
        )
        let stuckSHA = try BinaryIntegrityVerifier.computeSHA256(atPath: stuckScript.path).get()

        let healthyMarker = tempRoot.appendingPathComponent("healthy-after-timeout")
        let healthyScript = try makeExecutableScript(
            named: "mihomo-healthy",
            body: "cat >/dev/null; touch '\(healthyMarker.path)'; exec /bin/sleep 60\n"
        )
        let healthySHA = try BinaryIntegrityVerifier.computeSHA256(atPath: healthyScript.path).get()

        let executor = RootCoreExecutor(
            layout: layout,
            verifier: scriptFixtureVerifier,
            portInUseProbe: { _ in false },
            stdinWriteTimeout: .milliseconds(250),
            gracefulStopTimeout: .milliseconds(250),
            killSettleTimeout: .seconds(1)
        )

        // >128 KiB config exceeds macOS pipe buffer capacity (64 KiB).
        let largeConfig = Data(repeating: UInt8(ascii: "a"), count: 256 * 1024)
        let stuckRequest = StartCoreRequest(
            coreBinaryPath: stuckScript.path,
            coreBinarySHA256: stuckSHA,
            configData: largeConfig,
            mixedPort: 27896,
            controllerPort: 29096,
            controllerSecret: validSecret
        )

        let startNanos = DispatchTime.now().uptimeNanoseconds
        let timeoutReply = await executor.startCore(stuckRequest, resolvedBinaryPath: stuckScript.path)
        let elapsedMs = (DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000

        #expect(timeoutReply.error?.code == .coreFailed)
        #expect(timeoutReply.error?.message.contains("Timed out writing config over stdin") == true)
        #expect(elapsedMs < 5_000)
        #expect(await executor.currentPID == nil)
        #expect(stagedFilesInRuntime().isEmpty)

        // Actor is not deadlocked: a subsequent healthy startCore succeeds immediately.
        let healthyRequest = StartCoreRequest(
            coreBinaryPath: healthyScript.path,
            coreBinarySHA256: healthySHA,
            configData: Data("mixed-port: 27896\n".utf8),
            mixedPort: 27896,
            controllerPort: 29096,
            controllerSecret: validSecret
        )
        let okReply = await executor.startCore(healthyRequest, resolvedBinaryPath: healthyScript.path)
        let started = try #require(
            okReply.payload, "Expected healthy start after timeout: \(String(describing: okReply.error))")
        defer {
            if Self.isAlive(started.pid) {
                _ = Darwin.kill(started.pid, SIGKILL)
            }
        }
        #expect(await Self.waitUntilFileAppears(healthyMarker, withinSeconds: 15))
        _ = await executor.stopCore()
    }

    @Test func refusesPrePlantedSymlinkAtCoreLog() async throws {
        let outsideTarget = tempRoot.appendingPathComponent("untouched-secret.txt")
        let sentinel = Data("sentinel-do-not-overwrite\n".utf8)
        try sentinel.write(to: outsideTarget)

        try FileManager.default.createDirectory(
            at: layout.logsDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o750]
        )
        let plantedSymlink = layout.logsDirectory.appendingPathComponent("core.log")
        try FileManager.default.createSymbolicLink(at: plantedSymlink, withDestinationURL: outsideTarget)

        let script = try makeExecutableScript(
            named: "mihomo-log-symlink",
            body: "echo injected-log; exec /bin/sleep 60\n"
        )
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        let executor = RootCoreExecutor(
            layout: layout,
            verifier: scriptFixtureVerifier,
            portInUseProbe: { _ in false }
        )
        let request = StartCoreRequest(
            coreBinaryPath: script.path,
            coreBinarySHA256: sha,
            configData: Data("mixed-port: 27897\n".utf8),
            mixedPort: 27897,
            controllerPort: 29097,
            controllerSecret: validSecret
        )

        let reply = await executor.startCore(request, resolvedBinaryPath: script.path)
        #expect(reply.error?.code == .coreFailed)
        #expect(reply.error?.message.contains("Failed to open core.log") == true)
        #expect(try Data(contentsOf: outsideTarget) == sentinel)
        #expect(stagedFilesInRuntime().isEmpty)
    }

    @Test func escalatesToSIGKILLWhenTrappingSIGTERMAndWaitsForPortRelease() async throws {
        let trappedMarker = tempRoot.appendingPathComponent("trapped.marker")
        let script = try makeExecutableScript(
            named: "mihomo-stubborn",
            body: """
                trap '' TERM
                cat >/dev/null
                touch '\(trappedMarker.path)'
                exec /bin/sleep 60
                """
        )
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        final class PortProbeState: Sendable {
            struct Data: Sendable {
                var simulatePortBusyOnStop = false
                var remainingBusyProbes = 3
                var stopProbeCount = 0
            }

            let lock = OSAllocatedUnfairLock(initialState: Data())

            func isPortInUse(_ port: UInt16) -> Bool {
                lock.withLock { state in
                    guard state.simulatePortBusyOnStop else { return false }
                    state.stopProbeCount += 1
                    if state.remainingBusyProbes > 0 {
                        state.remainingBusyProbes -= 1
                        return true
                    }
                    return false
                }
            }
        }

        let probeState = PortProbeState()
        let executor = RootCoreExecutor(
            layout: layout,
            verifier: scriptFixtureVerifier,
            portInUseProbe: { port in probeState.isPortInUse(port) },
            gracefulStopTimeout: .milliseconds(150),
            killSettleTimeout: .seconds(2),
            portReleaseTimeout: .seconds(2),
            portReleasePollInterval: .milliseconds(10)
        )

        let request = StartCoreRequest(
            coreBinaryPath: script.path,
            coreBinarySHA256: sha,
            configData: Data("mixed-port: 27892\n".utf8),
            mixedPort: 27892,
            controllerPort: 29092,
            controllerSecret: validSecret
        )
        let startReply = await executor.startCore(request, resolvedBinaryPath: script.path)
        let started = try #require(startReply.payload)
        defer {
            if Self.isAlive(started.pid) {
                _ = Darwin.kill(started.pid, SIGKILL)
            }
        }

        #expect(await Self.waitUntilFileAppears(trappedMarker, withinSeconds: 15))
        probeState.lock.withLock { $0.simulatePortBusyOnStop = true }

        let stopReply = await executor.stopCore()
        #expect(stopReply.isSuccess)
        #expect(!Self.isAlive(started.pid))
        let probeCalls = probeState.lock.withLock { $0.stopProbeCount }
        #expect(probeCalls >= 4)
    }

    @Test func copiesMissingAndOlderGeoFilesFromTrustedSourceAndRejectsSymlinkedGeoSource() async throws {
        let geoSource = appBundle.appendingPathComponent("Contents/Resources/Geo", isDirectory: true)
        try FileManager.default.createDirectory(at: geoSource, withIntermediateDirectories: true)
        let published = Date(timeIntervalSince1970: 1_800_000_000)

        for name in RootCoreExecutor.geoFiles {
            let file = geoSource.appendingPathComponent(name)
            try Data("bundled-\(name)".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: published], ofItemAtPath: file.path)
        }

        try FileManager.default.createDirectory(at: layout.runtimeDirectory, withIntermediateDirectories: true)
        let newerGeoSite = layout.runtimeDirectory.appendingPathComponent("GeoSite.dat")
        try Data("user-updated".utf8).write(to: newerGeoSite)
        try FileManager.default.setAttributes(
            [.modificationDate: published.addingTimeInterval(60)],
            ofItemAtPath: newerGeoSite.path
        )
        let olderGeoIP = layout.runtimeDirectory.appendingPathComponent("GeoIP.dat")
        try Data("stale".utf8).write(to: olderGeoIP)
        try FileManager.default.setAttributes(
            [.modificationDate: published.addingTimeInterval(-60)],
            ofItemAtPath: olderGeoIP.path
        )

        let readyMarker = tempRoot.appendingPathComponent("geo-ready")
        let script = try makeExecutableScript(
            named: "mihomo",
            body: "cat >/dev/null; touch '\(readyMarker.path)'; exec /bin/sleep 60"
        )
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        let executor = RootCoreExecutor(
            layout: layout,
            hostAppBundlePath: appBundle.path,
            requireGeoFiles: true,
            verifier: scriptFixtureVerifier,
            portInUseProbe: { _ in false }
        )
        let request = StartCoreRequest(
            coreBinaryPath: script.path,
            coreBinarySHA256: sha,
            configData: Data("mixed-port: 27893\n".utf8),
            mixedPort: 27893,
            controllerPort: 29093,
            controllerSecret: validSecret
        )
        let startReply = await executor.startCore(request, resolvedBinaryPath: script.path)
        let started = try #require(startReply.payload)
        defer {
            if Self.isAlive(started.pid) {
                _ = Darwin.kill(started.pid, SIGKILL)
            }
        }
        #expect(await Self.waitUntilFileAppears(readyMarker, withinSeconds: 15))
        _ = await executor.stopCore()

        #expect(
            try String(contentsOf: layout.runtimeDirectory.appendingPathComponent("geoip.metadb"), encoding: .utf8)
                == "bundled-geoip.metadb"
        )
        #expect(try String(contentsOf: newerGeoSite, encoding: .utf8) == "user-updated")
        #expect(try String(contentsOf: olderGeoIP, encoding: .utf8) == "bundled-GeoIP.dat")

        // Replacing a GEO source file with a symlink must be refused via O_NOFOLLOW (m6).
        let outsideFile = tempRoot.appendingPathComponent("outside-secret-geo")
        try Data("secret-geo-data".utf8).write(to: outsideFile)
        let geoIPSource = geoSource.appendingPathComponent("GeoIP.dat")
        try FileManager.default.removeItem(at: geoIPSource)
        try FileManager.default.createSymbolicLink(at: geoIPSource, withDestinationURL: outsideFile)

        let symlinkGeoReply = await executor.startCore(request, resolvedBinaryPath: script.path)
        #expect(symlinkGeoReply.error?.code == .coreFailed)
        #expect(try String(contentsOf: olderGeoIP, encoding: .utf8) == "bundled-GeoIP.dat")
    }

    @Test func commandRouterRejectsStartCoreOnceShuttingDown() async throws {
        let marker = tempRoot.appendingPathComponent("should-not-start-on-shutdown")
        let script = try makeExecutableScript(named: "mihomo", body: "touch '\(marker.path)'\n")
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: script.path).get()

        let executor = RootCoreExecutor(
            layout: layout,
            verifier: scriptFixtureVerifier,
            portInUseProbe: { _ in false }
        )
        let proxyStore = SystemProxyJournalStore(journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)
        let router = HelperCommandRouter(
            coreExecutor: executor,
            systemProxyExecutor: SystemProxyExecutor(backend: NoOpSystemProxyBackend(), journalStore: proxyStore),
            dnsExecutor: EphemeralDNSExecutor(backend: NoOpEphemeralDNSBackend())
        )
        await router.shutdown()

        let request = StartCoreRequest(
            coreBinaryPath: script.path,
            coreBinarySHA256: sha,
            configData: Data("mixed-port: 27898\n".utf8),
            mixedPort: 27898,
            controllerPort: 29098,
            controllerSecret: validSecret
        )
        let reply = await router.startCore(request, resolvedBinaryPath: script.path)
        #expect(reply.error?.code == .coreFailed)
        #expect(reply.error?.message == "Helper is shutting down")
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func anonymousXPCHelperCommandRouterRoundTripAndInvalidationCleanup() async throws {
        let readyMarker = tempRoot.appendingPathComponent("xpc-ready")
        let script = try makeExecutableScript(
            named: "mihomo",
            body: "cat >/dev/null; touch '\(readyMarker.path)'; exec /bin/sleep 60"
        )
        let resolvedAppBundle = appBundle.resolvingSymlinksInPath()
        let resolvedScript = script.resolvingSymlinksInPath()
        let sha = try BinaryIntegrityVerifier.computeSHA256(atPath: resolvedScript.path).get()

        final class AsyncSignal: Sendable {
            private struct State {
                var signaled = false
                var waiters: [CheckedContinuation<Void, Never>] = []
            }

            private let lock = OSAllocatedUnfairLock(initialState: State())

            func signal() {
                let pending = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                    state.signaled = true
                    let waiters = state.waiters
                    state.waiters.removeAll()
                    return waiters
                }
                for waiter in pending {
                    waiter.resume()
                }
            }

            func wait() async {
                let alreadySignaled = lock.withLock { $0.signaled }
                if alreadySignaled { return }
                await withCheckedContinuation { continuation in
                    let resumeNow = lock.withLock { state -> Bool in
                        if state.signaled { return true }
                        state.waiters.append(continuation)
                        return false
                    }
                    if resumeNow {
                        continuation.resume()
                    }
                }
            }
        }

        let shutdownDone = AsyncSignal()
        let executor = RootCoreExecutor(
            layout: layout,
            verifier: scriptFixtureVerifier,
            portInUseProbe: { _ in false },
            gracefulStopTimeout: .seconds(2)
        )
        let proxyStore = SystemProxyJournalStore(journalURL: layout.systemProxyJournalURL, requireRootOwnership: false)
        let router = HelperCommandRouter(
            coreExecutor: executor,
            systemProxyExecutor: SystemProxyExecutor(backend: NoOpSystemProxyBackend(), journalStore: proxyStore),
            dnsExecutor: EphemeralDNSExecutor(backend: NoOpEphemeralDNSBackend())
        )
        let server = HelperXPCServer(
            authorizer: AllowAllAuthorizer(),
            handler: router,
            hostAppBundlePath: resolvedAppBundle.path,
            onConnectionAccepted: {
                router.noteClientConnected()
            },
            onConnectionInvalidated: { shouldContinue in
                await router.cleanupAfterClientDisconnect(shouldContinue: shouldContinue)
                shutdownDone.signal()
            }
        )
        server.resume()
        defer { server.invalidate() }

        // Keep one persistent client connection open to verify invalidation triggers cleanup.
        let connection = NSXPCConnection(listenerEndpoint: server.endpoint)
        connection.remoteObjectInterface = HelperXPCInterface.make()
        connection.resume()

        let startReq = StartCoreRequest(
            coreBinaryPath: resolvedScript.path,
            coreBinarySHA256: sha,
            configData: Data("mixed-port: 27894\n".utf8),
            mixedPort: 27894,
            controllerPort: 29094,
            controllerSecret: validSecret
        )
        let encodedStart = try HelperWireCodec.encode(
            startReq,
            maxBytes: HelperWireCodec.maxStartCoreMessageBytes
        )
        let startRaw = try await Self.callXPC(on: connection) { proxy, reply in
            proxy.startCore(requestData: encodedStart, reply: reply)
        }
        let startResp = try HelperWireCodec.decode(HelperResponse<StartCoreReply>.self, from: startRaw)
        let started = try #require(startResp.payload, "startCore error: \(String(describing: startResp.error))")
        defer {
            if Self.isAlive(started.pid) {
                _ = Darwin.kill(started.pid, SIGKILL)
            }
        }
        #expect(await Self.waitUntilFileAppears(readyMarker, withinSeconds: 15))
        #expect(Self.isAlive(started.pid))

        // System proxy restore succeeds cleanly through the wired router.
        let proxyRaw = try await Self.callXPC(on: connection) { proxy, reply in
            proxy.restoreSystemProxy(reply: reply)
        }
        let proxyResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: proxyRaw)
        #expect(proxyResp.isSuccess)

        // Simulate client crash by invalidating connection -> server stops root core automatically.
        connection.invalidate()
        await shutdownDone.wait()
        #expect(await executor.currentPID == nil)
        #expect(!Self.isAlive(started.pid))
    }

    @Test func restartReusesVerifiedStagedBinaryWhenUnchangedAndReverifiesAfterChange() async throws {
        let script = try makeExecutableScript(
            named: "mihomo-reuse",
            body: """
                cat >/dev/null
                exec /bin/sleep 60
                """
        )
        let resolvedScript = try Self.realPath(script)
        let sha1 = try BinaryIntegrityVerifier.computeSHA256(atPath: resolvedScript).get()
        let sigCalls = OSAllocatedUnfairLock(initialState: 0)
        let versionCalls = OSAllocatedUnfairLock(initialState: 0)
        let verifier = BinaryIntegrityVerifier(
            requireValidCodeSignature: false,
            minimumCoreVersion: "v1.19.0",
            signatureVerifier: { _, _ in
                sigCalls.withLock { $0 += 1 }
                return .success(())
            },
            versionProvider: { _ in
                versionCalls.withLock { $0 += 1 }
                return "v1.19.34"
            }
        )
        let executor = RootCoreExecutor(
            layout: layout,
            verifier: verifier,
            portInUseProbe: { _ in false },
            gracefulStopTimeout: .seconds(2)
        )

        // 1. Initial start verifies and stages the binary once.
        let req1 = StartCoreRequest(
            coreBinaryPath: resolvedScript,
            coreBinarySHA256: sha1,
            configData: Data("mixed-port: 27898\n".utf8),
            mixedPort: 27898,
            controllerPort: 29098,
            controllerSecret: validSecret
        )
        let resp1 = await executor.startCore(req1, resolvedBinaryPath: resolvedScript)
        let started1 = try #require(resp1.payload, "start1 error: \(String(describing: resp1.error))")
        defer {
            if Self.isAlive(started1.pid) {
                _ = Darwin.kill(started1.pid, SIGKILL)
            }
        }
        #expect(sigCalls.withLock { $0 } == 1)
        #expect(versionCalls.withLock { $0 } == 1)
        let staged1 = stagedFilesInRuntime()
        #expect(staged1.count == 1)

        // 2. Reload while running with the exact same source binary reuses the staged binary.
        let req2 = StartCoreRequest(
            coreBinaryPath: resolvedScript,
            coreBinarySHA256: sha1,
            configData: Data("mixed-port: 27898\nmode: global\n".utf8),
            mixedPort: 27898,
            controllerPort: 29098,
            controllerSecret: validSecret
        )
        let resp2 = await executor.startCore(req2, resolvedBinaryPath: resolvedScript)
        let started2 = try #require(resp2.payload, "start2 error: \(String(describing: resp2.error))")
        defer {
            if Self.isAlive(started2.pid) {
                _ = Darwin.kill(started2.pid, SIGKILL)
            }
        }
        #expect(started2.pid != started1.pid)
        #expect(sigCalls.withLock { $0 } == 1)
        #expect(versionCalls.withLock { $0 } == 1)
        #expect(stagedFilesInRuntime() == staged1)

        // 3. Updating the source binary invalidates reuse and runs full verification again.
        let updated = try makeExecutableScript(
            named: "mihomo-reuse",
            body: """
                # v2
                cat >/dev/null
                exec /bin/sleep 60
                """
        )
        let resolvedUpdated = try Self.realPath(updated)
        let sha2 = try BinaryIntegrityVerifier.computeSHA256(atPath: resolvedUpdated).get()
        #expect(sha2 != sha1)
        let req3 = StartCoreRequest(
            coreBinaryPath: resolvedUpdated,
            coreBinarySHA256: sha2,
            configData: Data("mixed-port: 27898\n".utf8),
            mixedPort: 27898,
            controllerPort: 29098,
            controllerSecret: validSecret
        )
        let resp3 = await executor.startCore(req3, resolvedBinaryPath: resolvedUpdated)
        let started3 = try #require(resp3.payload, "start3 error: \(String(describing: resp3.error))")
        defer {
            if Self.isAlive(started3.pid) {
                _ = Darwin.kill(started3.pid, SIGKILL)
            }
        }
        #expect(sigCalls.withLock { $0 } == 2)
        #expect(versionCalls.withLock { $0 } == 2)
        #expect(stagedFilesInRuntime().count == 1)
        #expect(stagedFilesInRuntime() != staged1)

        // 4. Explicit stopCore() unlinks the staged binary completely.
        let stopResp = await executor.stopCore()
        #expect(stopResp.isSuccess)
        #expect(stagedFilesInRuntime().isEmpty)
    }

    // MARK: - Helpers

    private func stagedFilesInRuntime() -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: layout.runtimeDirectory.path) else {
            return []
        }
        return entries.filter { $0.hasPrefix(BinaryIntegrityVerifier.stagedBinaryPrefix) }
    }

    private func makeExecutableScript(named name: String, body: String) throws -> URL {
        let url = helpersDir.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private static func isAlive(_ pid: pid_t) -> Bool {
        Darwin.kill(pid, 0) == 0 || errno == EPERM
    }

    private static func realPath(_ url: URL) throws -> String {
        guard let resolved = Darwin.realpath(url.path, nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.free(resolved) }
        return String(cString: resolved)
    }

    private static func waitUntilFileAppears(_ file: URL, withinSeconds seconds: Int) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: waitUntilFileAppearsSync(file, withinSeconds: seconds))
            }
        }
    }

    private static func waitUntilFileAppearsSync(_ file: URL, withinSeconds seconds: Int) -> Bool {
        let dirFD = Darwin.open(file.deletingLastPathComponent().path, O_EVTONLY)
        guard dirFD >= 0 else { return false }
        defer { Darwin.close(dirFD) }
        let queue = Darwin.kqueue()
        guard queue >= 0 else { return false }
        defer { Darwin.close(queue) }

        var change = kevent(
            ident: UInt(dirFD),
            filter: Int16(EVFILT_VNODE),
            flags: UInt16(EV_ADD | EV_CLEAR),
            fflags: UInt32(NOTE_WRITE),
            data: 0,
            udata: nil
        )
        guard kevent(queue, &change, 1, nil, 0, nil) == 0 else { return false }
        while !FileManager.default.fileExists(atPath: file.path) {
            var event = kevent()
            var timeout = timespec(tv_sec: seconds, tv_nsec: 0)
            guard kevent(queue, nil, 0, &event, 1, &timeout) == 1 else { return false }
        }
        return true
    }

    private static func callXPC(
        on connection: NSXPCConnection,
        invoke: (any HelperXPCProtocol, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let slot = OSAllocatedUnfairLock<CheckedContinuation<Data, any Error>?>(initialState: continuation)
            let finish: @Sendable (Result<Data, any Error>) -> Void = { result in
                guard
                    let pending = slot.withLock({ current -> CheckedContinuation<Data, any Error>? in
                        let value = current
                        current = nil
                        return value
                    })
                else {
                    return
                }
                pending.resume(with: result)
            }
            guard
                let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                    finish(.failure(error))
                }) as? any HelperXPCProtocol
            else {
                finish(.failure(XPCRoundTripError.invalidProxy))
                return
            }
            invoke(proxy) { data in
                finish(.success(data))
            }
        }
    }
}
