import Dispatch
import Foundation
import Helper
import Testing
import os

struct CallerVerificationTests {
    private let sampleCDHash = Data(repeating: 0xAB, count: 20)
    private let otherCDHash = Data(repeating: 0xCD, count: 20)

    @Test func rejectsInvalidSignature() {
        let caller = CallerIdentity(
            effectiveUID: 501,
            isValidSignature: false,
            bundleIdentifier: HelperIdentity.appBundleIdentifier,
            teamIdentifier: "TEAM123456",
            isAppleGenericAnchored: true,
            cdhash: sampleCDHash
        )
        let expected = ExpectedCaller(teamIdentifier: "TEAM123456", consoleUID: 501)
        expectFailure(CallerPolicy.evaluate(caller: caller, expected: expected), .invalidSignature)
    }

    @Test func rejectsMissingOrMismatchedConsoleUser() {
        let caller = CallerIdentity(
            effectiveUID: 501,
            isValidSignature: true,
            bundleIdentifier: HelperIdentity.appBundleIdentifier,
            teamIdentifier: "TEAM123456",
            isAppleGenericAnchored: true,
            cdhash: sampleCDHash
        )

        let noConsole = ExpectedCaller(teamIdentifier: "TEAM123456", consoleUID: nil)
        expectFailure(CallerPolicy.evaluate(caller: caller, expected: noConsole), .noActiveConsoleUser)

        let otherUser = ExpectedCaller(teamIdentifier: "TEAM123456", consoleUID: 502)
        expectFailure(
            CallerPolicy.evaluate(caller: caller, expected: otherUser),
            .consoleUserMismatch(callerUID: 501, consoleUID: 502)
        )

        let rootCaller = CallerIdentity(
            effectiveUID: 0,
            isValidSignature: true,
            bundleIdentifier: HelperIdentity.appBundleIdentifier,
            teamIdentifier: "TEAM123456",
            isAppleGenericAnchored: true,
            cdhash: sampleCDHash
        )
        let activeConsole = ExpectedCaller(teamIdentifier: "TEAM123456", consoleUID: 501)
        expectFailure(
            CallerPolicy.evaluate(caller: rootCaller, expected: activeConsole),
            .consoleUserMismatch(callerUID: 0, consoleUID: 501)
        )
    }

    @Test func rejectsBundleIdentifierMismatch() {
        let caller = CallerIdentity(
            effectiveUID: 501,
            isValidSignature: true,
            bundleIdentifier: "com.evil.app",
            teamIdentifier: "TEAM123456",
            isAppleGenericAnchored: true,
            cdhash: sampleCDHash
        )
        let expected = ExpectedCaller(teamIdentifier: "TEAM123456", consoleUID: 501)
        expectFailure(
            CallerPolicy.evaluate(caller: caller, expected: expected),
            .bundleIdentifierMismatch(actual: "com.evil.app", expected: HelperIdentity.appBundleIdentifier)
        )
    }

    @Test func developerIDSignedPolicy() {
        let expected = ExpectedCaller(teamIdentifier: "TEAM123456", consoleUID: 501)

        let unanchored = CallerIdentity(
            effectiveUID: 501,
            isValidSignature: true,
            bundleIdentifier: HelperIdentity.appBundleIdentifier,
            teamIdentifier: "TEAM123456",
            isAppleGenericAnchored: false,
            cdhash: sampleCDHash
        )
        expectFailure(CallerPolicy.evaluate(caller: unanchored, expected: expected), .missingAppleGenericAnchor)

        let wrongTeam = CallerIdentity(
            effectiveUID: 501,
            isValidSignature: true,
            bundleIdentifier: HelperIdentity.appBundleIdentifier,
            teamIdentifier: "OTHER99999",
            isAppleGenericAnchored: true,
            cdhash: sampleCDHash
        )
        expectFailure(
            CallerPolicy.evaluate(caller: wrongTeam, expected: expected),
            .teamIdentifierMismatch(actual: "OTHER99999", expected: "TEAM123456")
        )

        let valid = CallerIdentity(
            effectiveUID: 501,
            isValidSignature: true,
            bundleIdentifier: HelperIdentity.appBundleIdentifier,
            teamIdentifier: "TEAM123456",
            isAppleGenericAnchored: true,
            cdhash: nil
        )
        expectOK(CallerPolicy.evaluate(caller: valid, expected: expected))
    }

    @Test func adHocPolicyRequiresExactCDHashMatch() {
        let caller = CallerIdentity(
            effectiveUID: 501,
            isValidSignature: true,
            bundleIdentifier: HelperIdentity.appBundleIdentifier,
            teamIdentifier: nil,
            isAppleGenericAnchored: false,
            cdhash: sampleCDHash
        )

        let missingExpected = ExpectedCaller(teamIdentifier: "", expectedCDHash: nil, consoleUID: 501)
        expectFailure(CallerPolicy.evaluate(caller: caller, expected: missingExpected), .missingExpectedCDHash)

        let emptyExpected = ExpectedCaller(teamIdentifier: "", expectedCDHash: Data(), consoleUID: 501)
        expectFailure(CallerPolicy.evaluate(caller: caller, expected: emptyExpected), .missingExpectedCDHash)

        let mismatched = ExpectedCaller(teamIdentifier: "", expectedCDHash: otherCDHash, consoleUID: 501)
        expectFailure(CallerPolicy.evaluate(caller: caller, expected: mismatched), .cdhashMismatch)

        let matched = ExpectedCaller(teamIdentifier: "", expectedCDHash: sampleCDHash, consoleUID: 501)
        expectOK(CallerPolicy.evaluate(caller: caller, expected: matched))
    }

    @Test func resolveHostAppBundleURL() {
        let validExecutable = URL(fileURLWithPath: "/Applications/Mew.app/Contents/Helpers/network-helper")
        #expect(
            AuditTokenCallerVerifier.resolveHostAppBundleURL(fromHelperExecutableURL: validExecutable)?.path
                == "/Applications/Mew.app"
        )

        let badLocation = URL(fileURLWithPath: "/usr/local/bin/network-helper")
        #expect(AuditTokenCallerVerifier.resolveHostAppBundleURL(fromHelperExecutableURL: badLocation) == nil)

        let notAppBundle = URL(fileURLWithPath: "/tmp/MewDir/Contents/Helpers/network-helper")
        #expect(AuditTokenCallerVerifier.resolveHostAppBundleURL(fromHelperExecutableURL: notAppBundle) == nil)
    }

    @Test func verifierFailsClosedWhenUnbundled() {
        let verifier = AuditTokenCallerVerifier.forHelperExecutable(
            at: URL(fileURLWithPath: "/tmp/not-an-app/network-helper"),
            consoleUIDProvider: { 501 }
        )
        #expect(verifier.hostAppBundlePath == nil)
        #expect(verifier.expectedTeamIdentifier.isEmpty)
        #expect(verifier.expectedCDHash == nil)
    }

    @Test func currentExecutableURLResolvesKernelPath() throws {
        let url = try #require(AuditTokenCallerVerifier.currentExecutableURL())
        #expect(url.path.hasPrefix("/"))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func realAdHocSignedHostBundleInspectsEnforcesBundleIDAndRevalidatesCDHash() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mew-sign-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appURL = tempRoot.appendingPathComponent("Mew.app", isDirectory: true)
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let helpersDir = appURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: helpersDir, withIntermediateDirectories: true)

        let infoPlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>CFBundleExecutable</key><string>Mew</string>
                <key>CFBundleIdentifier</key><string>\(HelperIdentity.appBundleIdentifier)</string>
                <key>CFBundlePackageType</key><string>APPL</string>
            </dict>
            </plist>
            """
        try Data(infoPlist.utf8).write(to: appURL.appendingPathComponent("Contents/Info.plist"))

        // Copy a real Mach-O binary (`/usr/bin/true`) as the dummy executable so `codesign` produces a real CDHash.
        let mainExec = macOSDir.appendingPathComponent("Mew")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: mainExec)
        let helperExec = helpersDir.appendingPathComponent("network-helper")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: helperExec)

        func runCodesign(identifier: String) async throws {
            let targetPath = appURL.path
            let terminationStatus: Int32 = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let proc = Process()
                        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                        proc.arguments = ["--force", "--sign", "-", "--identifier", identifier, targetPath]
                        try proc.run()
                        proc.waitUntilExit()
                        continuation.resume(returning: proc.terminationStatus)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            #expect(terminationStatus == 0)
        }

        // Wrong bundle identifier on host app must fail closed even when validly signed.
        try await runCodesign(identifier: "com.evil.spoof")
        let rejectedVerifier = AuditTokenCallerVerifier.forHelperExecutable(
            at: helperExec,
            consoleUIDProvider: { 501 }
        )
        #expect(rejectedVerifier.hostAppBundlePath == nil)
        #expect(rejectedVerifier.expectedCDHash == nil)

        // Matching bundle identifier succeeds and extracts a real non-empty CDHash.
        try await runCodesign(identifier: HelperIdentity.appBundleIdentifier)
        let info1 = try #require(AuditTokenCallerVerifier.inspectHostAppBundle(at: appURL))
        #expect(info1.isValidSignature)
        #expect(info1.bundleIdentifier == HelperIdentity.appBundleIdentifier)
        let cdhash1 = try #require(info1.cdhash)
        #expect(!cdhash1.isEmpty)

        let inspectCount = OSAllocatedUnfairLock(initialState: 0)
        let verifier = AuditTokenCallerVerifier.forHelperExecutable(
            at: helperExec,
            hostBundleInspector: { url in
                inspectCount.withLock { $0 += 1 }
                return AuditTokenCallerVerifier.inspectHostAppBundle(at: url)
            },
            consoleUIDProvider: { 501 }
        )
        #expect(verifier.hostAppBundlePath == appURL.resolvingSymlinksInPath().path)
        #expect(inspectCount.withLock { $0 } == 1)
        // Unchanged bundle hits stat-fingerprint cache without re-running SecStaticCodeCheckValidity.
        #expect(verifier.resolveExpectedCaller(consoleUID: 501).expectedCDHash == cdhash1)
        #expect(verifier.resolveExpectedCaller(consoleUID: 501).expectedCDHash == cdhash1)
        #expect(inspectCount.withLock { $0 } == 1)

        // Simulate a Sparkle in-place update modifying a resource and re-signing the app bundle:
        // stat-fingerprint invalidates and picks up the new CDHash without restarting the helper.
        let resourcesDir = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
        try Data("v2".utf8).write(to: resourcesDir.appendingPathComponent("v2.txt"))
        try await runCodesign(identifier: HelperIdentity.appBundleIdentifier)
        let info2 = try #require(AuditTokenCallerVerifier.inspectHostAppBundle(at: appURL))
        let cdhash2 = try #require(info2.cdhash)
        #expect(cdhash2 != cdhash1)
        #expect(verifier.resolveExpectedCaller(consoleUID: 501).expectedCDHash == cdhash2)
        #expect(inspectCount.withLock { $0 } == 2)
        // Subsequent connections hit the updated cache.
        #expect(verifier.resolveExpectedCaller(consoleUID: 501).expectedCDHash == cdhash2)
        #expect(inspectCount.withLock { $0 } == 2)

        // Team-signed bundles never re-inspect the host app bundle on disk per connection.
        let teamInspectCount = OSAllocatedUnfairLock(initialState: 0)
        let teamVerifier = AuditTokenCallerVerifier.forHelperExecutable(
            at: helperExec,
            hostBundleInspector: { url in
                teamInspectCount.withLock { $0 += 1 }
                return HostBundleSigningInfo(
                    bundlePath: url.path,
                    bundleIdentifier: HelperIdentity.appBundleIdentifier,
                    teamIdentifier: "TEAM123456",
                    cdhash: cdhash2,
                    isValidSignature: true
                )
            },
            consoleUIDProvider: { 501 }
        )
        #expect(teamInspectCount.withLock { $0 } == 1)
        #expect(teamVerifier.resolveExpectedCaller(consoleUID: 501).teamIdentifier == "TEAM123456")
        #expect(teamVerifier.resolveExpectedCaller(consoleUID: 501).teamIdentifier == "TEAM123456")
        #expect(teamInspectCount.withLock { $0 } == 1)
    }
}
