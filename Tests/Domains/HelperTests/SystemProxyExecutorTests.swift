import Darwin
import Foundation
import Helper
import SystemConfiguration
import Testing
import os

final class SystemProxyExecutorTests {
    private let tempRoot: URL
    private let journalURL: URL

    init() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mew-system-proxy-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        journalURL = tempRoot.appendingPathComponent("state/system-proxy-journal.json", isDirectory: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    @Test func enableAndRestoreRoundTripFromNoProxyWritesJournalFirst() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let backend = MockSystemProxyBackend(services: [
            MockService(id: "wifi", name: "Wi-Fi", enabled: true, rawProxies: [:]),
            MockService(id: "eth", name: "Ethernet", enabled: true, rawProxies: [:]),
            MockService(id: "bt", name: "Bluetooth PAN", enabled: false, rawProxies: [:]),
        ])

        let journalExistedBeforeFirstWrite = OSAllocatedUnfairLock(initialState: false)
        let capturedJournalURL = journalURL
        backend.onWrite = {
            if FileManager.default.fileExists(atPath: capturedJournalURL.path) {
                journalExistedBeforeFirstWrite.withLock { $0 = true }
            }
        }

        let executor = SystemProxyExecutor(backend: backend, journalStore: store)
        let request = SetSystemProxyRequest(
            host: "127.0.0.1",
            mixedPort: 7890,
            bypassDomains: ["localhost", "127.0.0.1", "*.local"]
        )

        let applyResponse = await executor.setSystemProxy(request)
        #expect(applyResponse == .ok(HelperAck()))
        #expect(journalExistedBeforeFirstWrite.withLock { $0 } == true)

        let expectedApplied = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            https: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            socks: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            bypassDomains: ["localhost", "127.0.0.1", "*.local"],
            excludeSimpleHostnames: true,
            autoConfigEnabled: false,
            autoDiscoveryEnabled: false
        )
        #expect(backend.state(for: "wifi") == expectedApplied)
        #expect(backend.state(for: "eth") == expectedApplied)
        // Disabled service must not be touched.
        #expect(backend.state(for: "bt") == ServiceProxyState())

        let persisted = try #require(try store.read())
        #expect(persisted.version == SystemProxyJournal.currentVersion)
        #expect(persisted.entries.count == 2)

        let restoreResponse = await executor.restoreSystemProxy()
        #expect(restoreResponse == .ok(HelperAck()))
        #expect(backend.state(for: "wifi") == ServiceProxyState())
        #expect(backend.state(for: "eth") == ServiceProxyState())
        #expect(try store.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: journalURL.path))
    }

    @Test func enableAndRestorePreservesCorporateProxyAndUnrelatedKeys() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let originalRaw: [String: Any] = [
            kSCPropNetProxiesHTTPEnable as String: 1,
            kSCPropNetProxiesHTTPProxy as String: "corp-proxy.internal",
            kSCPropNetProxiesHTTPPort as String: 8080,
            kSCPropNetProxiesHTTPSEnable as String: 1,
            kSCPropNetProxiesHTTPSProxy as String: "corp-proxy.internal",
            kSCPropNetProxiesHTTPSPort as String: 8443,
            kSCPropNetProxiesSOCKSEnable as String: 0,
            kSCPropNetProxiesExceptionsList as String: ["*.corp.internal", "10.0.0.0/8"],
            kSCPropNetProxiesExcludeSimpleHostnames as String: 0,
            kSCPropNetProxiesProxyAutoConfigEnable as String: 1,
            kSCPropNetProxiesProxyAutoConfigURLString as String: "https://corp.internal/proxy.pac",
            kSCPropNetProxiesProxyAutoDiscoveryEnable as String: 1,
            kSCPropNetProxiesFTPEnable as String: 1,
            kSCPropNetProxiesFTPProxy as String: "ftp.corp.internal",
            kSCPropNetProxiesFTPPort as String: 2121,
        ]
        let backend = MockSystemProxyBackend(services: [
            MockService(id: "wifi", name: "Wi-Fi", enabled: true, rawProxies: originalRaw)
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        let applyResponse = await executor.setSystemProxy(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        )
        #expect(applyResponse == .ok(HelperAck()))

        // PAC and AutoDiscovery are disabled during takeover so traffic is not bypassed,
        // while PAC URL and unrelated FTP keys remain intact.
        let activeRaw = try #require(backend.rawProxies(for: "wifi"))
        #expect(activeRaw[kSCPropNetProxiesProxyAutoConfigEnable as String] as? Int == 0)
        #expect(activeRaw[kSCPropNetProxiesProxyAutoDiscoveryEnable as String] as? Int == 0)
        #expect(
            activeRaw[kSCPropNetProxiesProxyAutoConfigURLString as String] as? String
                == "https://corp.internal/proxy.pac"
        )
        #expect(activeRaw[kSCPropNetProxiesFTPEnable as String] as? Int == 1)
        #expect(activeRaw[kSCPropNetProxiesFTPProxy as String] as? String == "ftp.corp.internal")
        #expect(activeRaw[kSCPropNetProxiesFTPPort as String] as? Int == 2121)

        let restoreResponse = await executor.restoreSystemProxy()
        #expect(restoreResponse == .ok(HelperAck()))

        let restoredState = try #require(backend.state(for: "wifi"))
        #expect(restoredState.http == ProtocolProxySetting(enabled: true, host: "corp-proxy.internal", port: 8080))
        #expect(restoredState.https == ProtocolProxySetting(enabled: true, host: "corp-proxy.internal", port: 8443))
        #expect(restoredState.socks == .disabled)
        #expect(restoredState.bypassDomains == ["*.corp.internal", "10.0.0.0/8"])
        #expect(restoredState.excludeSimpleHostnames == false)
        #expect(restoredState.autoConfigEnabled == true)
        #expect(restoredState.autoDiscoveryEnabled == true)

        // PAC/AutoDiscovery are restored to original enabled state and unrelated keys remain intact.
        let restoredRaw = try #require(backend.rawProxies(for: "wifi"))
        #expect(restoredRaw[kSCPropNetProxiesProxyAutoConfigEnable as String] as? Int == 1)
        #expect(restoredRaw[kSCPropNetProxiesProxyAutoDiscoveryEnable as String] as? Int == 1)
        #expect(
            restoredRaw[kSCPropNetProxiesProxyAutoConfigURLString as String] as? String
                == "https://corp.internal/proxy.pac"
        )
        #expect(restoredRaw[kSCPropNetProxiesFTPEnable as String] as? Int == 1)
    }

    @Test func restorePreservesThirdPartySOCKSAndBypassEditsIndependently() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let originalCorporate = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "corp.example", port: 8080),
            https: .disabled,
            socks: .disabled,
            bypassDomains: ["corp.local"],
            excludeSimpleHostnames: false
        )
        let backend = MockSystemProxyBackend(services: [
            MockService(
                id: "wifi",
                name: "Wi-Fi",
                enabled: true,
                rawProxies: LiveSCPreferencesBackend.mergeServiceProxyState(originalCorporate, into: [:])
            )
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        let applyResponse = await executor.setSystemProxy(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        )
        #expect(applyResponse == .ok(HelperAck()))

        // Third-party tool edits SOCKS proxy and ExceptionsList while Mew is active.
        var externallyEdited = try #require(backend.state(for: "wifi"))
        externallyEdited.socks = ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 10808)
        externallyEdited.bypassDomains = ["localhost", "thirdparty.internal"]
        backend.mutateState(for: "wifi", to: externallyEdited)

        let restoreResponse = await executor.restoreSystemProxy()
        #expect(restoreResponse == .ok(HelperAck()))

        let restored = try #require(backend.state(for: "wifi"))
        // Unchanged HTTP, HTTPS, and excludeSimpleHostnames are restored to pre-Mew originals.
        #expect(restored.http == originalCorporate.http)
        #expect(restored.https == originalCorporate.https)
        #expect(restored.excludeSimpleHostnames == false)
        // Externally-modified SOCKS and bypassDomains are preserved verbatim (H-01).
        #expect(restored.socks == ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 10808))
        #expect(restored.bypassDomains == ["localhost", "thirdparty.internal"])
        #expect(try store.read() == nil)
    }

    @Test func reapplyPreservesTruePreMewOriginalSnapshot() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let originalWifi = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "corp.example", port: 3128),
            https: .disabled,
            socks: .disabled,
            bypassDomains: ["intranet.local"],
            excludeSimpleHostnames: false
        )
        let backend = MockSystemProxyBackend(services: [
            MockService(
                id: "wifi",
                name: "Wi-Fi",
                enabled: true,
                rawProxies: LiveSCPreferencesBackend.mergeServiceProxyState(originalWifi, into: [:])
            )
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        #expect(
            await executor.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )

        // A second service comes online before re-applying on port 7891.
        backend.addService(MockService(id: "usb", name: "USB LAN", enabled: true, rawProxies: [:]))

        #expect(
            await executor.setSystemProxy(
                SetSystemProxyRequest(
                    host: "127.0.0.1",
                    mixedPort: 7891,
                    bypassDomains: ["localhost", "127.0.0.1"]
                )
            ) == .ok(HelperAck())
        )

        let journal = try #require(try store.read())
        let wifiEntry = try #require(journal.entries.first { $0.serviceID == "wifi" })
        // True pre-Mew original is preserved, NOT 7890!
        #expect(wifiEntry.original == originalWifi)
        #expect(wifiEntry.applied.http.port == 7891)

        let usbEntry = try #require(journal.entries.first { $0.serviceID == "usb" })
        #expect(usbEntry.original == ServiceProxyState())
        #expect(usbEntry.applied.http.port == 7891)

        #expect(await executor.restoreSystemProxy() == .ok(HelperAck()))
        #expect(backend.state(for: "wifi") == originalWifi)
        #expect(backend.state(for: "usb") == ServiceProxyState())
    }

    @Test func recoverIfNeededRestoresCrashJournalAndIsIdempotent() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let applied = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            https: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            socks: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            bypassDomains: ["localhost"],
            excludeSimpleHostnames: true
        )
        let backend = MockSystemProxyBackend(services: [
            MockService(
                id: "wifi",
                name: "Wi-Fi",
                enabled: true,
                rawProxies: LiveSCPreferencesBackend.mergeServiceProxyState(applied, into: [:])
            )
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        // No journal: idempotent no-op.
        #expect(await executor.recoverIfNeeded() == .ok(HelperAck()))
        #expect(backend.commitCount == 0)

        // Simulate leftover crash journal on disk.
        let crashJournal = SystemProxyJournal(entries: [
            ServiceProxyJournalEntry(
                serviceID: "wifi",
                original: ServiceProxyState(),
                applied: applied
            )
        ])
        try store.write(crashJournal)

        #expect(await executor.recoverIfNeeded() == .ok(HelperAck()))
        #expect(backend.state(for: "wifi") == ServiceProxyState())
        #expect(try store.read() == nil)
        #expect(backend.commitCount == 1)

        // Second call is an idempotent no-op.
        #expect(await executor.recoverIfNeeded() == .ok(HelperAck()))
        #expect(backend.commitCount == 1)
    }

    @Test func restoreSkipsDeletedServiceAndRestoresRemainingServices() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let backend = MockSystemProxyBackend(services: [
            MockService(id: "wifi", name: "Wi-Fi", enabled: true, rawProxies: [:]),
            MockService(id: "usb", name: "USB LAN", enabled: true, rawProxies: [:]),
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        #expect(
            await executor.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )

        // User removes USB LAN service in System Settings while Mew is enabled.
        backend.removeService(id: "usb")

        #expect(await executor.restoreSystemProxy() == .ok(HelperAck()))
        #expect(backend.state(for: "wifi") == ServiceProxyState())
        #expect(backend.state(for: "usb") == nil)
        #expect(try store.read() == nil)
    }

    @Test func commitFailedOnInitialEnableLeavesNoPhantomJournal() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let backend = MockSystemProxyBackend(services: [
            MockService(id: "wifi", name: "Wi-Fi", enabled: true, rawProxies: [:])
        ])
        backend.nextError = .commitFailed("simulated commit failure")
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        let response = await executor.setSystemProxy(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        )
        #expect(response.error?.code == .proxyFailed)
        #expect(backend.state(for: "wifi") == ServiceProxyState())
        #expect(try store.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: journalURL.path))
    }

    @Test func commitFailedOnReapplyRetainsPreviousJournal() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let backend = MockSystemProxyBackend(services: [
            MockService(id: "wifi", name: "Wi-Fi", enabled: true, rawProxies: [:])
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        #expect(
            await executor.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )

        backend.nextError = .commitFailed("simulated commit failure on reapply")
        let reapply = await executor.setSystemProxy(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7891, bypassDomains: ["localhost"])
        )
        #expect(reapply.error?.code == .proxyFailed)

        // Journal must still describe the active 7890 state so restore works cleanly.
        let retained = try #require(try store.read())
        #expect(retained.entries.first?.applied.http.port == 7890)
        #expect(backend.state(for: "wifi")?.http.port == 7890)

        #expect(await executor.restoreSystemProxy() == .ok(HelperAck()))
        #expect(backend.state(for: "wifi") == ServiceProxyState())
    }

    @Test func applyFailedRetainsJournalForRecovery() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let backend = MockSystemProxyBackend(services: [
            MockService(id: "wifi", name: "Wi-Fi", enabled: true, rawProxies: [:])
        ])
        backend.nextError = .applyFailed("simulated apply failure after commit")
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        let response = await executor.setSystemProxy(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        )
        #expect(response.error?.code == .proxyFailed)

        // Commit succeeded before apply failed, so the journal MUST remain for recovery.
        let journal = try #require(try store.read())
        #expect(journal.entries.count == 1)
        #expect(backend.state(for: "wifi")?.http.port == 7890)

        // Recovery cleans up the committed settings and removes the journal.
        #expect(await executor.recoverIfNeeded() == .ok(HelperAck()))
        #expect(backend.state(for: "wifi") == ServiceProxyState())
        #expect(try store.read() == nil)
    }

    @Test func restoreFailureRetainsJournalUntilRetrySucceeds() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let backend = MockSystemProxyBackend(services: [
            MockService(id: "wifi", name: "Wi-Fi", enabled: true, rawProxies: [:])
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        #expect(
            await executor.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )

        backend.nextError = .commitFailed("temporary SCPreferences failure")
        let failedRestore = await executor.restoreSystemProxy()
        #expect(failedRestore.error?.code == .proxyFailed)
        #expect(try store.read() != nil)

        // Retry succeeds and removes the journal.
        #expect(await executor.restoreSystemProxy() == .ok(HelperAck()))
        #expect(backend.state(for: "wifi") == ServiceProxyState())
        #expect(try store.read() == nil)
    }

    @Test func invalidRequestIsRejectedWithoutTouchingBackendOrJournal() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let backend = MockSystemProxyBackend(services: [
            MockService(id: "wifi", name: "Wi-Fi", enabled: true, rawProxies: [:])
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        let invalidHost = await executor.setSystemProxy(
            SetSystemProxyRequest(host: "0.0.0.0", mixedPort: 7890, bypassDomains: ["localhost"])
        )
        #expect(invalidHost.error?.code == .invalidRequest)

        let invalidPort = await executor.setSystemProxy(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 0, bypassDomains: ["localhost"])
        )
        #expect(invalidPort.error?.code == .invalidRequest)

        #expect(backend.commitCount == 0)
        #expect(try store.read() == nil)
    }

    @Test func journalStoreEnforcesPermissionsSymlinkRefusalAndCorruptionRejection() throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let sample = SystemProxyJournal(entries: [
            ServiceProxyJournalEntry(
                serviceID: "wifi",
                original: ServiceProxyState(),
                applied: ServiceProxyState(
                    http: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890)
                )
            )
        ])

        try store.write(sample)
        var st = stat()
        #expect(lstat(journalURL.path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)
        #expect(try store.read() == sample)

        // Corrupt JSON is rejected on read.
        try Data("{not valid json".utf8).write(to: journalURL)
        #expect(throws: SystemProxyJournalError.decodingFailed) {
            _ = try store.read()
        }

        // Unsupported version is rejected on read & write.
        let futureJournal = SystemProxyJournal(version: 99, entries: [])
        #expect(throws: SystemProxyJournalError.unsupportedVersion(99)) {
            try store.write(futureJournal)
        }
        try Data(#"{"version":99,"entries":[]}"#.utf8).write(to: journalURL)
        #expect(throws: SystemProxyJournalError.unsupportedVersion(99)) {
            _ = try store.read()
        }

        // Oversized file (> 1 MiB) is rejected on read.
        let oversized = Data(repeating: 0x20, count: SystemProxyJournalStore.maxJournalBytes + 1)
        try oversized.write(to: journalURL)
        #expect(
            throws: SystemProxyJournalError.fileTooLarge(
                actual: SystemProxyJournalStore.maxJournalBytes + 1,
                limit: SystemProxyJournalStore.maxJournalBytes
            )
        ) {
            _ = try store.read()
        }

        // Symlinked journal file is rejected on both read and write.
        let targetFile = tempRoot.appendingPathComponent("real-target.json")
        try Data(#"{"version":1,"entries":[]}"#.utf8).write(to: targetFile)
        try FileManager.default.removeItem(at: journalURL)
        try FileManager.default.createSymbolicLink(at: journalURL, withDestinationURL: targetFile)

        #expect(throws: SystemProxyJournalError.symlinkDetected(journalURL.path)) {
            _ = try store.read()
        }
        #expect(throws: SystemProxyJournalError.symlinkDetected(journalURL.path)) {
            try store.write(sample)
        }

        // Symlinked parent directory is rejected on both read and write.
        let realDir = tempRoot.appendingPathComponent("real-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        let linkDir = tempRoot.appendingPathComponent("link-dir", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)
        let symlinkParentStore = SystemProxyJournalStore(
            journalURL: linkDir.appendingPathComponent("system-proxy-journal.json")
        )
        #expect(throws: SystemProxyJournalError.symlinkDetected(linkDir.path)) {
            _ = try symlinkParentStore.read()
        }
        #expect(throws: SystemProxyJournalError.symlinkDetected(linkDir.path)) {
            try symlinkParentStore.write(sample)
        }
    }

    @Test func scPreferencesDictionaryDecodeAndMergePreservesUnrelatedKeys() {
        let raw: [String: Any] = [
            kSCPropNetProxiesHTTPEnable as String: 1,
            kSCPropNetProxiesHTTPProxy as String: "127.0.0.1",
            kSCPropNetProxiesHTTPPort as String: 7890,
            kSCPropNetProxiesHTTPSEnable as String: NSNumber(value: 0),
            kSCPropNetProxiesHTTPSProxy as String: "old-https.local",
            kSCPropNetProxiesHTTPSPort as String: true,  // Wrong type: Bool must not decode as port 1.
            kSCPropNetProxiesSOCKSEnable as String: true,
            kSCPropNetProxiesSOCKSProxy as String: "::1",
            kSCPropNetProxiesSOCKSPort as String: NSNumber(value: 1080),
            kSCPropNetProxiesExceptionsList as String: ["localhost", "*.local"],
            kSCPropNetProxiesExcludeSimpleHostnames as String: 1,
            kSCPropNetProxiesProxyAutoConfigEnable as String: 1,
            kSCPropNetProxiesProxyAutoConfigURLString as String: "https://example.com/auto.pac",
            kSCPropNetProxiesProxyAutoDiscoveryEnable as String: 1,
            kSCPropNetProxiesFTPEnable as String: 1,
            kSCPropNetProxiesFTPProxy as String: "ftp.example.com",
            kSCPropNetProxiesFTPPort as String: 21,
        ]

        let decoded = LiveSCPreferencesBackend.decodeServiceProxyState(from: raw)
        #expect(decoded.http == ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890))
        #expect(decoded.https == ProtocolProxySetting(enabled: false, host: "old-https.local", port: nil))
        #expect(decoded.socks == ProtocolProxySetting(enabled: true, host: "::1", port: 1080))
        #expect(decoded.bypassDomains == ["localhost", "*.local"])
        #expect(decoded.excludeSimpleHostnames == true)
        #expect(decoded.autoConfigEnabled == true)
        #expect(decoded.autoDiscoveryEnabled == true)

        let clearedState = ServiceProxyState(
            http: .disabled,
            https: .disabled,
            socks: .disabled,
            bypassDomains: nil,
            excludeSimpleHostnames: nil,
            autoConfigEnabled: false,
            autoDiscoveryEnabled: nil
        )
        let merged = LiveSCPreferencesBackend.mergeServiceProxyState(clearedState, into: raw)

        #expect(merged[kSCPropNetProxiesHTTPEnable as String] as? Int == 0)
        #expect(merged[kSCPropNetProxiesHTTPProxy as String] == nil)
        #expect(merged[kSCPropNetProxiesHTTPPort as String] == nil)
        #expect(merged[kSCPropNetProxiesHTTPSEnable as String] as? Int == 0)
        #expect(merged[kSCPropNetProxiesSOCKSEnable as String] as? Int == 0)
        #expect(merged[kSCPropNetProxiesExceptionsList as String] == nil)
        #expect(merged[kSCPropNetProxiesExcludeSimpleHostnames as String] == nil)
        #expect(merged[kSCPropNetProxiesProxyAutoConfigEnable as String] as? Int == 0)
        #expect(merged[kSCPropNetProxiesProxyAutoDiscoveryEnable as String] == nil)

        // Unrelated PAC URL and FTP keys are preserved untouched.
        #expect(
            merged[kSCPropNetProxiesProxyAutoConfigURLString as String] as? String
                == "https://example.com/auto.pac"
        )
        #expect(merged[kSCPropNetProxiesFTPEnable as String] as? Int == 1)
        #expect(merged[kSCPropNetProxiesFTPProxy as String] as? String == "ftp.example.com")
        #expect(merged[kSCPropNetProxiesFTPPort as String] as? Int == 21)
    }

    @Test func reapplyCrashBetweenJournalWriteAndCommitRecoversOriginalCleanly() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let originalCorporate = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "corp.example", port: 8080),
            https: .disabled,
            socks: .disabled,
            bypassDomains: ["corp.local"],
            excludeSimpleHostnames: false
        )
        let appliedA0 = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            https: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            socks: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7890),
            bypassDomains: ["localhost"],
            excludeSimpleHostnames: true
        )
        let appliedA1 = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7891),
            https: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7891),
            socks: ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 7891),
            bypassDomains: ["localhost", "127.0.0.1"],
            excludeSimpleHostnames: true
        )

        // Simulate a crash right after writing J1 (applied: A1, previousApplied: [A0]) and before
        // SCPreferencesCommitChanges executed, so live SCPreferences still holds A0 (plus a
        // third-party SOCKS edit made externally).
        var liveState = appliedA0
        liveState.socks = ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 10808)

        let backend = MockSystemProxyBackend(services: [
            MockService(
                id: "wifi",
                name: "Wi-Fi",
                enabled: true,
                rawProxies: LiveSCPreferencesBackend.mergeServiceProxyState(liveState, into: [:])
            )
        ])
        let crashJournal = SystemProxyJournal(entries: [
            ServiceProxyJournalEntry(
                serviceID: "wifi",
                original: originalCorporate,
                applied: appliedA1,
                previousApplied: [appliedA0]
            )
        ])
        try store.write(crashJournal)

        let executor = SystemProxyExecutor(backend: backend, journalStore: store)
        #expect(await executor.recoverIfNeeded() == .ok(HelperAck()))

        let recovered = try #require(backend.state(for: "wifi"))
        // Fields matching A0 (in previousApplied) are restored to originalCorporate.
        #expect(recovered.http == originalCorporate.http)
        #expect(recovered.https == originalCorporate.https)
        #expect(recovered.bypassDomains == originalCorporate.bypassDomains)
        #expect(recovered.excludeSimpleHostnames == originalCorporate.excludeSimpleHostnames)
        // Third-party SOCKS edit matches neither A1 nor A0 and is preserved verbatim.
        #expect(recovered.socks == ProtocolProxySetting(enabled: true, host: "127.0.0.1", port: 10808))
        #expect(try store.read() == nil)
    }

    @Test func restoreTreatsReorderedExceptionsListAsMewApplied() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let originalCorporate = ServiceProxyState(
            http: .disabled,
            https: .disabled,
            socks: .disabled,
            bypassDomains: ["*.corp.internal"],
            excludeSimpleHostnames: false
        )
        let backend = MockSystemProxyBackend(services: [
            MockService(
                id: "wifi",
                name: "Wi-Fi",
                enabled: true,
                rawProxies: LiveSCPreferencesBackend.mergeServiceProxyState(originalCorporate, into: [:])
            )
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        #expect(
            await executor.setSystemProxy(
                SetSystemProxyRequest(
                    host: "127.0.0.1",
                    mixedPort: 7890,
                    bypassDomains: ["localhost", "127.0.0.1", "*.local"]
                )
            ) == .ok(HelperAck())
        )

        // Simulate macOS / System Settings persisting ExceptionsList in a different order.
        var reordered = try #require(backend.state(for: "wifi"))
        reordered.bypassDomains = ["*.local", "127.0.0.1", "localhost"]
        backend.mutateState(for: "wifi", to: reordered)

        #expect(await executor.restoreSystemProxy() == .ok(HelperAck()))
        let restored = try #require(backend.state(for: "wifi"))
        #expect(restored == originalCorporate)
    }

    @Test func temporarilyDisabledServiceRetainedAcrossReapplyAndRestoredWhenReenabled() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let originalEth = ServiceProxyState(
            http: ProtocolProxySetting(enabled: true, host: "eth-corp.local", port: 8080),
            https: .disabled,
            socks: .disabled,
            bypassDomains: ["eth.local"],
            excludeSimpleHostnames: false
        )
        let backend = MockSystemProxyBackend(services: [
            MockService(id: "wifi", name: "Wi-Fi", enabled: true, rawProxies: [:]),
            MockService(
                id: "eth",
                name: "Ethernet",
                enabled: true,
                rawProxies: LiveSCPreferencesBackend.mergeServiceProxyState(originalEth, into: [:])
            ),
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        #expect(
            await executor.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )

        // Ethernet is temporarily disabled while Mew re-applies on port 7891.
        backend.setEnabled(false, for: "eth")
        #expect(
            await executor.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7891, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )

        let journal = try #require(try store.read())
        #expect(journal.entries.contains { $0.serviceID == "eth" && $0.original == originalEth })

        // Ethernet is re-enabled before restore; both services restore cleanly to pre-Mew state.
        backend.setEnabled(true, for: "eth")
        #expect(await executor.restoreSystemProxy() == .ok(HelperAck()))
        #expect(backend.state(for: "wifi") == ServiceProxyState())
        #expect(backend.state(for: "eth") == originalEth)
        #expect(try store.read() == nil)
    }

    @Test func journalStoreRequireRootOwnershipRejectsInsecureOrSymlinkedParentDirectory() throws {
        let insecureDir = tempRoot.appendingPathComponent("insecure-state", isDirectory: true)
        try FileManager.default.createDirectory(at: insecureDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: insecureDir.path)

        let insecureJournalURL = insecureDir.appendingPathComponent("system-proxy-journal.json", isDirectory: false)
        let rootStrictStore = SystemProxyJournalStore(
            journalURL: insecureJournalURL,
            requireRootOwnership: true
        )
        let sampleJournal = SystemProxyJournal(entries: [])

        #expect(throws: SystemProxyJournalError.insecurePermissions(insecureDir.path)) {
            try rootStrictStore.write(sampleJournal)
        }
        #expect(throws: SystemProxyJournalError.insecurePermissions(insecureDir.path)) {
            _ = try rootStrictStore.read()
        }
        #expect(throws: SystemProxyJournalError.insecurePermissions(insecureDir.path)) {
            try rootStrictStore.remove()
        }

        // Symlinked parent directory is rejected with .symlinkDetected.
        let symlinkParent = tempRoot.appendingPathComponent("symlink-state", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: symlinkParent, withDestinationURL: insecureDir)
        let symlinkJournalURL = symlinkParent.appendingPathComponent("system-proxy-journal.json", isDirectory: false)
        let symlinkStore = SystemProxyJournalStore(
            journalURL: symlinkJournalURL,
            requireRootOwnership: true
        )
        #expect(throws: SystemProxyJournalError.symlinkDetected(symlinkParent.path)) {
            try symlinkStore.write(sampleJournal)
        }
        #expect(throws: SystemProxyJournalError.symlinkDetected(symlinkParent.path)) {
            _ = try symlinkStore.read()
        }
        #expect(throws: SystemProxyJournalError.symlinkDetected(symlinkParent.path)) {
            try symlinkStore.remove()
        }
    }

    @Test func pacAndAutoDiscoveryDisabledOnTakeoverPreserveThirdPartyEditsAndDecodeLegacyJournals() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let original = ServiceProxyState(
            http: .disabled,
            https: .disabled,
            socks: .disabled,
            bypassDomains: nil,
            excludeSimpleHostnames: nil,
            autoConfigEnabled: true,
            autoDiscoveryEnabled: true
        )
        let backend = MockSystemProxyBackend(services: [
            MockService(
                id: "wifi",
                name: "Wi-Fi",
                enabled: true,
                rawProxies: LiveSCPreferencesBackend.mergeServiceProxyState(original, into: [:])
            )
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        #expect(
            await executor.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )
        let active = try #require(backend.state(for: "wifi"))
        #expect(active.autoConfigEnabled == false)
        #expect(active.autoDiscoveryEnabled == false)

        // Third-party tool re-enables PAC while Mew is active; AutoDiscovery stays disabled by Mew.
        var edited = active
        edited.autoConfigEnabled = true
        backend.mutateState(for: "wifi", to: edited)

        #expect(await executor.restoreSystemProxy() == .ok(HelperAck()))
        let restored = try #require(backend.state(for: "wifi"))
        // Both end up true (PAC preserved from third-party edit, AutoDiscovery restored from original).
        #expect(restored.autoConfigEnabled == true)
        #expect(restored.autoDiscoveryEnabled == true)

        // Also test original=nil -> Mew sets false -> third-party sets true -> restore preserves true,
        // while unchanged AutoDiscovery (false) restores back to nil.
        let backend2 = MockSystemProxyBackend(services: [
            MockService(id: "eth", name: "Ethernet", enabled: true, rawProxies: [:])
        ])
        let executor2 = SystemProxyExecutor(backend: backend2, journalStore: store)
        #expect(
            await executor2.setSystemProxy(
                SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
            ) == .ok(HelperAck())
        )
        var edited2 = try #require(backend2.state(for: "eth"))
        edited2.autoConfigEnabled = true
        backend2.mutateState(for: "eth", to: edited2)

        #expect(await executor2.restoreSystemProxy() == .ok(HelperAck()))
        let restored2 = try #require(backend2.state(for: "eth"))
        #expect(restored2.autoConfigEnabled == true)
        #expect(restored2.autoDiscoveryEnabled == nil)

        // Legacy journal JSON without `autoConfigEnabled` / `autoDiscoveryEnabled` decodes cleanly with nil defaults.
        let legacyJSON = """
            {
              "version": 1,
              "entries": [
                {
                  "serviceID": "wifi",
                  "original": {
                    "http": { "enabled": false },
                    "https": { "enabled": false },
                    "socks": { "enabled": false }
                  },
                  "applied": {
                    "http": { "enabled": true, "host": "127.0.0.1", "port": 7890 },
                    "https": { "enabled": true, "host": "127.0.0.1", "port": 7890 },
                    "socks": { "enabled": true, "host": "127.0.0.1", "port": 7890 },
                    "excludeSimpleHostnames": true
                  }
                }
              ]
            }
            """
        let decoded = try JSONDecoder().decode(SystemProxyJournal.self, from: Data(legacyJSON.utf8))
        let entry = try #require(decoded.entries.first)
        #expect(entry.original.autoConfigEnabled == nil)
        #expect(entry.original.autoDiscoveryEnabled == nil)
        #expect(entry.applied.autoConfigEnabled == nil)
        #expect(entry.applied.autoDiscoveryEnabled == nil)
    }

    @Test func zeroEligibleServicesFailsWithProxyFailedAndWritesNoJournal() async throws {
        let store = SystemProxyJournalStore(journalURL: journalURL)
        let backend = MockSystemProxyBackend(services: [
            MockService(id: "bt", name: "Bluetooth PAN", enabled: false, rawProxies: [:])
        ])
        let executor = SystemProxyExecutor(backend: backend, journalStore: store)

        let response = await executor.setSystemProxy(
            SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        )
        #expect(response.error?.code == .proxyFailed)
        #expect(response.error?.message == "No eligible network services support system proxy settings")
        #expect(backend.commitCount == 0)
        #expect(try store.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: journalURL.path))
    }
}

// MARK: - In-Memory Mock Backend (never touches live SCPreferences)

private struct MockService {
    var id: String
    var name: String
    var enabled: Bool
    var rawProxies: [String: Any]
}

private final class MockSystemProxyBackend: SystemProxyBackend {
    private struct Storage {
        var services: [MockService]
        var nextError: SystemProxyBackendError?
        var onWrite: (@Sendable () -> Void)?
        var commitCount = 0
    }

    private let storage: OSAllocatedUnfairLock<Storage>

    init(services: [MockService]) {
        self.storage = OSAllocatedUnfairLock(uncheckedState: Storage(services: services))
    }

    var nextError: SystemProxyBackendError? {
        get { storage.withLockUnchecked { $0.nextError } }
        set { storage.withLockUnchecked { $0.nextError = newValue } }
    }

    var onWrite: (@Sendable () -> Void)? {
        get { storage.withLockUnchecked { $0.onWrite } }
        set { storage.withLockUnchecked { $0.onWrite = newValue } }
    }

    var commitCount: Int {
        storage.withLockUnchecked { $0.commitCount }
    }

    func state(for serviceID: String) -> ServiceProxyState? {
        storage.withLockUnchecked { current in
            guard let service = current.services.first(where: { $0.id == serviceID }) else { return nil }
            return LiveSCPreferencesBackend.decodeServiceProxyState(from: service.rawProxies)
        }
    }

    func rawProxies(for serviceID: String) -> [String: Any]? {
        storage.withLockUnchecked { current in
            current.services.first(where: { $0.id == serviceID })?.rawProxies
        }
    }

    func mutateState(for serviceID: String, to state: ServiceProxyState) {
        storage.withLockUnchecked { current in
            guard let idx = current.services.firstIndex(where: { $0.id == serviceID }) else { return }
            current.services[idx].rawProxies = LiveSCPreferencesBackend.mergeServiceProxyState(
                state,
                into: current.services[idx].rawProxies
            )
        }
    }

    func addService(_ service: MockService) {
        storage.withLockUnchecked { current in
            current.services.append(service)
        }
    }

    func removeService(id: String) {
        storage.withLockUnchecked { current in
            current.services.removeAll { $0.id == id }
        }
    }

    func setEnabled(_ enabled: Bool, for serviceID: String) {
        storage.withLockUnchecked { current in
            guard let idx = current.services.firstIndex(where: { $0.id == serviceID }) else { return }
            current.services[idx].enabled = enabled
        }
    }

    func withLockedSession<T: Sendable>(
        _ body: @Sendable (any SystemProxySession) throws(SystemProxyBackendError) -> T
    ) throws(SystemProxyBackendError) -> T {
        let (snapshot, injectedError, writeHook) = storage.withLockUnchecked {
            current -> ([MockService], SystemProxyBackendError?, (@Sendable () -> Void)?) in
            let error = current.nextError
            current.nextError = nil
            return (current.services, error, current.onWrite)
        }

        if case .lockFailed(let message) = injectedError {
            throw .lockFailed(message)
        }

        let session = MockSession(
            stagedServices: snapshot,
            injectedError: injectedError,
            onWrite: writeHook,
            onCommit: { [storage] committedServices in
                storage.withLockUnchecked { current in
                    current.services = committedServices
                    current.commitCount += 1
                }
            }
        )
        return try body(session)
    }
}

private final class MockSession: SystemProxySession {
    private var stagedServices: [MockService]
    private let injectedError: SystemProxyBackendError?
    private let onWrite: (@Sendable () -> Void)?
    private let onCommit: ([MockService]) -> Void

    init(
        stagedServices: [MockService],
        injectedError: SystemProxyBackendError?,
        onWrite: (@Sendable () -> Void)?,
        onCommit: @escaping ([MockService]) -> Void
    ) {
        self.stagedServices = stagedServices
        self.injectedError = injectedError
        self.onWrite = onWrite
        self.onCommit = onCommit
    }

    func enabledServices() throws(SystemProxyBackendError) -> [SystemProxyServiceRecord] {
        if case .readFailed(let message) = injectedError {
            throw .readFailed(message)
        }
        return stagedServices.compactMap { service in
            guard service.enabled else { return nil }
            return SystemProxyServiceRecord(
                id: service.id,
                name: service.name,
                proxies: LiveSCPreferencesBackend.decodeServiceProxyState(from: service.rawProxies)
            )
        }
    }

    func readProxies(serviceID: String) throws(SystemProxyBackendError) -> ServiceProxyState? {
        if case .readFailed(let message) = injectedError {
            throw .readFailed(message)
        }
        guard let service = stagedServices.first(where: { $0.id == serviceID }) else {
            return nil
        }
        return LiveSCPreferencesBackend.decodeServiceProxyState(from: service.rawProxies)
    }

    func writeProxies(serviceID: String, state: ServiceProxyState) throws(SystemProxyBackendError) {
        onWrite?()
        if case .writeFailed(let message) = injectedError {
            throw .writeFailed(message)
        }
        guard let idx = stagedServices.firstIndex(where: { $0.id == serviceID }) else {
            throw .writeFailed("Service \(serviceID) missing")
        }
        stagedServices[idx].rawProxies = LiveSCPreferencesBackend.mergeServiceProxyState(
            state,
            into: stagedServices[idx].rawProxies
        )
    }

    func commitAndApply() throws(SystemProxyBackendError) {
        if case .commitFailed(let message) = injectedError {
            throw .commitFailed(message)
        }
        // Commit takes effect atomically before apply.
        onCommit(stagedServices)
        if case .applyFailed(let message) = injectedError {
            throw .applyFailed(message)
        }
    }
}
