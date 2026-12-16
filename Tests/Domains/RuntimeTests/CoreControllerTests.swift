import Dispatch
import Foundation
import Mihomo
import Profiles
import Runtime
import RuntimeLive
import Testing
import os

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct CoreControllerTests {
    @Test func startsStandbyAndVerifiesReadBack() async {
        let client = MockMihomoClient(
            configs: CoreConfigs(
                mixedPort: 7890,
                mode: "rule",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            ))
        let process = MockCoreProcess(defaultClient: client)
        let controller = CoreController(process: process)
        let settings = CoreSettings(mixedPort: 7890, controllerPort: 9090, mode: .rule)

        await controller.apply(profile: .standby, settings: settings)

        #expect(process.startCalls.count == 1)
        #expect(process.startCalls[0].ports == CorePorts(mixed: 7890, controller: 9090))
        #expect(process.startCalls[0].configuration.contains("MATCH,DIRECT"))
        #expect(client.configsCallCount == 1)
        #expect(controller.client != nil)
        #expect(controller.lastProfile == .standby)
        #expect(controller.lastSettings == settings)
        guard case .running(let info) = controller.state else {
            Issue.record("expected .running, got \(controller.state)")
            return
        }
        #expect(info.profile == .standby)
        #expect(info.ports == CorePorts(mixed: 7890, controller: 9090))
        #expect(info.mode == .rule)
        #expect(info.overrides.contains { $0.reason == .listenOnMewPort })
        #expect(info.overrides.contains { $0.reason == .defaultGeoUpdate })
    }

    @Test func startsSubscriptionAndPreservesOverrides() async {
        let process = MockCoreProcess()
        let controller = CoreController(process: process)
        let rawYAML = Data(
            """
            mixed-port: 1080
            mode: direct
            proxy-providers:
              airport:
                type: http
                url: https://example.com/sub.yaml
                interval: 3600
            rules:
              - MATCH,DIRECT
            """.utf8)
        let profile = CoreProfile.subscription(id: "sub-1", name: "Airport", rawYAML: rawYAML)
        let settings = CoreSettings(mixedPort: 7891, controllerPort: 9091, mode: .global)

        await controller.apply(profile: profile, settings: settings)

        #expect(process.startCalls.count == 1)
        #expect(process.startCalls[0].configuration.contains("profiles/sub-1/proxy-providers-"))
        #expect(controller.client != nil)
        guard case .running(let info) = controller.state else {
            Issue.record("expected .running, got \(controller.state)")
            return
        }
        #expect(info.profile == .subscription(id: "sub-1", name: "Airport"))
        #expect(info.ports == CorePorts(mixed: 7891, controller: 9091))
        #expect(info.mode == .global)
        #expect(info.overrides.contains { $0.keyPath == ["mixed-port"] && $0.original == .value("1080") })
        #expect(info.overrides.contains { $0.keyPath == ["mode"] && $0.written == "global" })
        #expect(info.overrides.contains { $0.reason == .providerCache })
    }

    @Test func rejectsSameOrZeroPortsWithoutStartingProcess() async {
        let process = MockCoreProcess()
        let controller = CoreController(process: process)

        await controller.apply(
            profile: .standby,
            settings: CoreSettings(mixedPort: 7890, controllerPort: 7890, mode: .rule)
        )
        #expect(controller.state == .failed(.samePort(7890)))
        #expect(controller.client == nil)
        #expect(process.startCalls.isEmpty)
        #expect(process.stopCount == 0)

        await controller.apply(
            profile: .standby,
            settings: CoreSettings(mixedPort: 0, controllerPort: 9090, mode: .rule)
        )
        #expect(controller.state == .failed(.invalidPort(0, use: .mixed)))
        #expect(process.startCalls.isEmpty)

        await controller.apply(
            profile: .standby,
            settings: CoreSettings(mixedPort: 7890, controllerPort: 0, mode: .rule)
        )
        #expect(controller.state == .failed(.invalidPort(0, use: .controller)))
        #expect(process.startCalls.isEmpty)
    }

    @Test func compositionFailureStopsPreviouslyRunningCore() async {
        let process = MockCoreProcess()
        let controller = CoreController(process: process)
        await controller.apply(profile: .standby, settings: CoreSettings())
        guard case .running = controller.state else {
            Issue.record("expected .running")
            return
        }

        let broken = CoreProfile.subscription(id: "bad", name: "Broken", rawYAML: Data("just a string".utf8))
        await controller.apply(profile: broken, settings: CoreSettings())

        #expect(process.startCalls.count == 1)
        #expect(process.stopCount == 1)
        #expect(controller.client == nil)
        #expect(controller.state == .failed(.compositionFailed(.rootNotMapping)))
    }

    @Test(arguments: [
        CoreProcessError.portInUse(port: 7890, use: .mixed),
        .notReady(reason: "timed out", log: ["line 1"]),
        .exitedDuringStart(status: 1, log: ["fatal error"]),
    ])
    func mapsProcessFailureToFailedState(_ error: CoreProcessError) async {
        let process = MockCoreProcess { _, _ in .failure(error) }
        let controller = CoreController(process: process)

        await controller.apply(profile: .standby, settings: CoreSettings())

        #expect(process.stopCount == 0)
        #expect(controller.client == nil)
        #expect(controller.state == .failed(.process(error)))
    }

    @Test func readBackThrowsStopsCoreAndFailsVerification() async {
        let client = MockMihomoClient { .failure(.rejected(status: 500, message: "internal error")) }
        let process = MockCoreProcess(defaultClient: client)
        let controller = CoreController(process: process)

        await controller.apply(profile: .standby, settings: CoreSettings())

        #expect(process.stopCount == 1)
        #expect(controller.client == nil)
        guard case .failed(.verificationFailed(let message)) = controller.state else {
            Issue.record("expected .verificationFailed, got \(controller.state)")
            return
        }
        #expect(message.contains("GET /configs failed"))
    }

    @Test func readBackMismatchStopsCoreAndFailsVerification() async {
        let wrongPortClient = MockMihomoClient(
            configs: CoreConfigs(
                mixedPort: 1234,
                mode: "rule",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            ))
        let process = MockCoreProcess(defaultClient: wrongPortClient)
        let controller = CoreController(process: process)

        await controller.apply(profile: .standby, settings: CoreSettings(mixedPort: 7890, controllerPort: 9090))

        #expect(process.stopCount == 1)
        #expect(controller.client == nil)
        guard case .failed(.verificationFailed(let portMessage)) = controller.state else {
            Issue.record("expected .verificationFailed, got \(controller.state)")
            return
        }
        #expect(portMessage.contains("mixed-port 1234"))

        let wrongModeClient = MockMihomoClient(
            configs: CoreConfigs(
                mixedPort: 7890,
                mode: "direct",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            ))
        process.startHandler = { _, _ in .success(wrongModeClient) }

        await controller.apply(
            profile: .standby, settings: CoreSettings(mixedPort: 7890, controllerPort: 9090, mode: .global))

        #expect(process.stopCount == 2)
        #expect(controller.client == nil)
        guard case .failed(.verificationFailed(let modeMessage)) = controller.state else {
            Issue.record("expected .verificationFailed, got \(controller.state)")
            return
        }
        #expect(modeMessage.contains("mode 'direct'"))
    }

    @Test(arguments: [
        (
            CoreConfigs(
                mixedPort: 7890,
                mode: "rule",
                logLevel: "warning",
                allowLan: true,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            ),
            "allow-lan true"
        ),
        (
            CoreConfigs(
                mixedPort: 7890,
                mode: "rule",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "0.0.0.0",
                tun: .init(enable: false)
            ),
            "bind-address '0.0.0.0'"
        ),
        (
            CoreConfigs(
                mixedPort: 7890,
                mode: "rule",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: true)
            ),
            "tun.enable true"
        ),
    ])
    func readBackSecurityMismatchStopsCoreAndFailsVerification(
        configs: CoreConfigs, expectedSubstring: String
    ) async {
        let client = MockMihomoClient(configs: configs)
        let process = MockCoreProcess(defaultClient: client)
        let controller = CoreController(process: process)

        await controller.apply(profile: .standby, settings: CoreSettings(mixedPort: 7890, controllerPort: 9090))

        #expect(process.stopCount == 1)
        #expect(controller.client == nil)
        guard case .failed(.verificationFailed(let message)) = controller.state else {
            Issue.record("expected .verificationFailed, got \(controller.state)")
            return
        }
        #expect(message.contains(expectedSubstring))
    }

    @Test func readBackAllowsCaseInsensitiveMode() async {
        let client = MockMihomoClient(
            configs: CoreConfigs(
                mixedPort: 7890,
                mode: "Rule",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            ))
        let process = MockCoreProcess(defaultClient: client)
        let controller = CoreController(process: process)

        await controller.apply(profile: .standby, settings: CoreSettings(mode: .rule))

        guard case .running(let info) = controller.state else {
            Issue.record("expected .running, got \(controller.state)")
            return
        }
        #expect(info.mode == .rule)
    }

    @Test func switchingProfileRestartsCoreWithNewConfiguration() async {
        let process = MockCoreProcess()
        let controller = CoreController(process: process)

        await controller.apply(profile: .standby, settings: CoreSettings(mixedPort: 7890, controllerPort: 9090))
        let subYAML = Data("rules:\n  - MATCH,DIRECT\n".utf8)
        await controller.apply(
            profile: .subscription(id: "sub-2", name: "Work", rawYAML: subYAML),
            settings: CoreSettings(mixedPort: 7892, controllerPort: 9092, mode: .direct)
        )

        #expect(process.startCalls.count == 2)
        guard case .running(let info) = controller.state else {
            Issue.record("expected .running, got \(controller.state)")
            return
        }
        #expect(info.profile == .subscription(id: "sub-2", name: "Work"))
        #expect(info.ports == CorePorts(mixed: 7892, controller: 9092))
        #expect(info.mode == .direct)
    }

    @Test func rapidConcurrentApplyPreventsStaleStartFromClobberingLatestState() async {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<any MihomoClient, CoreProcessError>, Never>?>(
            initialState: nil)
        let firstEntered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let staleClient = MockMihomoClient(
            configs: CoreConfigs(
                mixedPort: 7890,
                mode: "rule",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            ))
        let latestClient = MockMihomoClient(
            configs: CoreConfigs(
                mixedPort: 7895,
                mode: "global",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            ))
        let callIndex = OSAllocatedUnfairLock(initialState: 0)

        let process = MockCoreProcess { _, _ in
            let current = callIndex.withLock { count -> Int in
                count += 1
                return count
            }
            if current == 1 {
                return await withCheckedContinuation { continuation in
                    gate.withLock { $0 = continuation }
                    firstEntered.withLock { $0.take() }?.resume()
                }
            }
            return .success(latestClient)
        }
        let controller = CoreController(process: process)

        let firstTask = Task {
            await controller.apply(
                profile: .standby,
                settings: CoreSettings(mixedPort: 7890, controllerPort: 9090, mode: .rule)
            )
        }
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                firstEntered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }
        #expect(controller.state == .starting(profile: .standby, ports: CorePorts(mixed: 7890, controller: 9090)))

        let sub = CoreProfile.subscription(id: "fast", name: "Fast", rawYAML: Data("rules:\n  - MATCH,DIRECT\n".utf8))
        let secondTask = Task {
            await controller.apply(
                profile: sub,
                settings: CoreSettings(mixedPort: 7895, controllerPort: 9095, mode: .global)
            )
        }
        #expect(await Self.waitUntil { controller.lastProfile == sub })

        // Now resolve the stale first start with a client: it must NOT overwrite latest state or stop the core.
        gate.withLock { $0.take() }?.resume(returning: .success(staleClient))
        await firstTask.value
        await secondTask.value

        guard case .running(let latestInfo) = controller.state else {
            Issue.record("expected latest .running, got \(controller.state)")
            return
        }
        #expect(latestInfo.profile == .subscription(id: "fast", name: "Fast"))
        #expect(latestInfo.ports == CorePorts(mixed: 7895, controller: 9095))
        #expect(latestInfo.mode == .global)
        #expect(process.stopCount == 0)
        #expect(staleClient.configsCallCount == 0)
        #expect(latestClient.configsCallCount == 1)
        #expect(controller.state == .running(latestInfo))
    }

    @Test func stopCancelsInFlightStartAndClearsClient() async {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<any MihomoClient, CoreProcessError>, Never>?>(
            initialState: nil)
        let firstEntered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let process = MockCoreProcess { _, _ in
            await withCheckedContinuation { continuation in
                gate.withLock { $0 = continuation }
                firstEntered.withLock { $0.take() }?.resume()
            }
        }
        let controller = CoreController(process: process)

        let applyTask = Task {
            await controller.apply(profile: .standby, settings: CoreSettings())
        }
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                firstEntered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }

        let stopTask = Task {
            await controller.stop()
        }
        #expect(await Self.waitUntil { controller.state == .stopped })
        #expect(controller.state == .stopped)
        #expect(controller.client == nil)

        gate.withLock { $0.take() }?.resume(returning: .failure(.cancelled))
        await stopTask.value
        await applyTask.value

        #expect(process.stopCount == 1)
        #expect(controller.state == .stopped)
        #expect(controller.client == nil)
    }

    @Test func stopStopsProcessEvenWhenInFlightStartResolvesSuccess() async {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<any MihomoClient, CoreProcessError>, Never>?>(
            initialState: nil)
        let firstEntered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let process = MockCoreProcess { _, _ in
            await withCheckedContinuation { continuation in
                gate.withLock { $0 = continuation }
                firstEntered.withLock { $0.take() }?.resume()
            }
        }
        let controller = CoreController(process: process)

        let applyTask = Task {
            await controller.apply(profile: .standby, settings: CoreSettings())
        }
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                firstEntered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }

        let stopTask = Task {
            await controller.stop()
        }
        #expect(await Self.waitUntil { controller.state == .stopped })

        gate.withLock { $0.take() }?.resume(returning: .success(MockMihomoClient()))
        await stopTask.value
        await applyTask.value

        #expect(process.stopCount >= 1)
        #expect(controller.state == .stopped)
        #expect(controller.client == nil)
    }

    @Test func directCancellationWithoutReplacementStopsCore() async {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<any MihomoClient, CoreProcessError>, Never>?>(
            initialState: nil)
        let firstEntered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let process = MockCoreProcess { _, _ in
            await withCheckedContinuation { continuation in
                gate.withLock { $0 = continuation }
                firstEntered.withLock { $0.take() }?.resume()
            }
        }
        let controller = CoreController(process: process)

        let applyTask = Task {
            await controller.apply(profile: .standby, settings: CoreSettings())
        }
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                firstEntered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }

        applyTask.cancel()
        gate.withLock { $0.take() }?.resume(returning: .failure(.cancelled))
        await applyTask.value

        #expect(process.stopCount == 1)
        #expect(controller.state == .stopped)
        #expect(controller.client == nil)
    }

    @Test func restartReappliesLastProfileAndSettings() async {
        let shouldFail = OSAllocatedUnfairLock(initialState: true)
        let process = MockCoreProcess { _, ports in
            if shouldFail.withLock({ $0 }) {
                return .failure(.portInUse(port: ports.mixed, use: .mixed))
            }
            return .success(
                MockMihomoClient(
                    configs: CoreConfigs(
                        mixedPort: Int(ports.mixed),
                        mode: "global",
                        logLevel: "warning",
                        allowLan: false,
                        bindAddress: "127.0.0.1",
                        tun: .init(enable: false)
                    )))
        }
        let controller = CoreController(process: process)

        // Restart before any apply is a no-op.
        await controller.restart()
        #expect(process.startCalls.isEmpty)
        #expect(controller.state == .stopped)

        let settings = CoreSettings(mixedPort: 7893, controllerPort: 9093, mode: .global)
        await controller.apply(profile: .standby, settings: settings)
        #expect(controller.state == .failed(.process(.portInUse(port: 7893, use: .mixed))))

        shouldFail.withLock { $0 = false }
        await controller.restart()

        #expect(process.startCalls.count == 2)
        guard case .running(let info) = controller.state else {
            Issue.record("expected .running after restart, got \(controller.state)")
            return
        }
        #expect(info.profile == .standby)
        #expect(info.ports == CorePorts(mixed: 7893, controller: 9093))
        #expect(info.mode == .global)
    }

    @Test func runtimeBundleResolvesAppPathsAndVersion() throws {
        let scratch = try Scratch()
        let appURL = scratch.url.appending(path: "Mew.app")
        let contents = appURL.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>CFBundleIdentifier</key>
                <string>com.example.MewTest</string>
                <key>MewCoreVersion</key>
                <string>v1.19.34</string>
            </dict>
            </plist>
            """
        try Data(plist.utf8).write(to: contents.appending(path: "Info.plist"))
        let bundle = try #require(Bundle(url: appURL))
        let dataRoot = scratch.url.appending(path: "ApplicationSupport")

        let resolved = try RuntimeBundle(bundle: bundle, dataRoot: dataRoot)

        #expect(resolved.core.standardizedFileURL == contents.appending(path: "Helpers/mihomo").standardizedFileURL)
        #expect(
            resolved.supervisor.standardizedFileURL
                == contents.appending(path: "Helpers/core-supervisor").standardizedFileURL)
        #expect(resolved.geoData.standardizedFileURL == contents.appending(path: "Resources/Geo").standardizedFileURL)
        #expect(resolved.version == "v1.19.34")
        #expect(resolved.home.standardizedFileURL == dataRoot.appending(path: "Runtime").standardizedFileURL)
        #expect(
            resolved.logsDirectory.standardizedFileURL
                == dataRoot.appending(path: "Runtime/logs").standardizedFileURL)
    }

    @Test(arguments: [
        nil,
        "",
    ])
    func runtimeBundleThrowsWhenCoreVersionIsMissingOrEmpty(_ versionEntry: String?) throws {
        let scratch = try Scratch()
        let appURL = scratch.url.appending(path: "Mew.app")
        let contents = appURL.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let versionLine =
            if let versionEntry {
                "<key>MewCoreVersion</key><string>\(versionEntry)</string>"
            } else {
                ""
            }
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>CFBundleIdentifier</key>
                <string>com.example.MewTest</string>
                \(versionLine)
            </dict>
            </plist>
            """
        try Data(plist.utf8).write(to: contents.appending(path: "Info.plist"))
        let bundle = try #require(Bundle(url: appURL))
        let dataRoot = scratch.url.appending(path: "ApplicationSupport")

        #expect(throws: RuntimeBundleError.missingCoreVersion) {
            try RuntimeBundle(bundle: bundle, dataRoot: dataRoot)
        }
    }

    @Test func failStopsActiveProcessAndReportsFailure() async {
        let process = MockCoreProcess()
        let controller = CoreController(process: process)
        let storeError = ProfileStoreError.unreadable(path: "profiles/a/subscription.yaml", problem: "missing")

        await controller.fail(with: .profileReadFailed(storeError))
        #expect(controller.state == .failed(.profileReadFailed(storeError)))
        #expect(controller.client == nil)
        #expect(process.stopCount == 0)

        await controller.apply(profile: .standby, settings: CoreSettings())
        guard case .running = controller.state else {
            Issue.record("expected .running, got \(controller.state)")
            return
        }

        let corruptError = ProfileStoreError.corrupt(path: "subscriptions.json", problem: "bad json")
        await controller.fail(with: .profileReadFailed(corruptError))
        #expect(controller.state == .failed(.profileReadFailed(corruptError)))
        #expect(controller.client == nil)
        #expect(controller.streams == nil)
        #expect(process.stopCount == 1)
    }

    @Test func exposesStreamsWhenClientConformsToMihomoStreams() async {
        let streamingClient = StreamingMockClient()
        let process = MockCoreProcess { _, _ in .success(streamingClient) }
        let controller = CoreController(process: process)

        #expect(controller.streams == nil)

        await controller.apply(profile: .standby, settings: CoreSettings())
        #expect(controller.streams != nil)

        await controller.stop()
        #expect(controller.streams == nil)
    }

    @Test func setModeUpdatesRunningStateLastSettingsAndPersistsAcrossRestart() async throws {
        let client = MockMihomoClient(
            configs: CoreConfigs(
                mixedPort: 7890,
                mode: "rule",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            ))
        let process = MockCoreProcess(defaultClient: client)
        let controller = CoreController(process: process)
        await controller.apply(profile: .standby, settings: CoreSettings(mode: .rule))

        try await controller.setMode(.global)

        #expect(client.setModeCalls == ["global"])
        #expect(controller.lastSettings?.mode == .global)
        guard case .running(let info) = controller.state else {
            Issue.record("expected .running after setMode, got \(controller.state)")
            return
        }
        #expect(info.mode == .global)

        // Restart re-applies lastSettings, which now carries `.global`.
        process.startHandler = nil
        await controller.restart()
        #expect(process.startCalls.count == 2)
        #expect(process.startCalls[1].configuration.contains("mode: global"))
        guard case .running(let restarted) = controller.state else {
            Issue.record("expected .running after restart, got \(controller.state)")
            return
        }
        #expect(restarted.mode == .global)
    }

    @Test func setModeRejectsWhenCoreIsNotRunning() async {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<any MihomoClient, CoreProcessError>, Never>?>(
            initialState: nil)
        let entered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let process = MockCoreProcess { _, _ in
            await withCheckedContinuation { continuation in
                gate.withLock { $0 = continuation }
                entered.withLock { $0.take() }?.resume()
            }
        }
        let controller = CoreController(process: process)

        // Stopped
        await #expect(throws: MihomoError.unreachable("core is not running")) {
            try await controller.setMode(.global)
        }

        // Starting
        let applyTask = Task {
            await controller.apply(profile: .standby, settings: CoreSettings())
        }
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                entered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }
        await #expect(throws: MihomoError.unreachable("core is not running")) {
            try await controller.setMode(.global)
        }
        gate.withLock { $0.take() }?.resume(returning: .failure(.portInUse(port: 7890, use: .mixed)))
        await applyTask.value

        // Failed
        await #expect(throws: MihomoError.unreachable("core is not running")) {
            try await controller.setMode(.direct)
        }
    }

    @Test func setModeErrorPreservesStateAndLastSettings() async {
        let client = MockMihomoClient(
            setModeHandler: { _ in .failure(.rejected(status: 400, message: "invalid mode")) }
        )
        let process = MockCoreProcess(defaultClient: client)
        let controller = CoreController(process: process)
        await controller.apply(profile: .standby, settings: CoreSettings(mode: .rule))

        await #expect(throws: MihomoError.rejected(status: 400, message: "invalid mode")) {
            try await controller.setMode(.global)
        }

        #expect(controller.lastSettings?.mode == .rule)
        guard case .running(let info) = controller.state else {
            Issue.record("expected .running after failed setMode, got \(controller.state)")
            return
        }
        #expect(info.mode == .rule)
    }

    @Test func setModeGuardsAgainstSupersededGenerationAndConcurrentSetMode() async throws {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<Void, MihomoError>, Never>?>(initialState: nil)
        let entered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let callIndex = OSAllocatedUnfairLock(initialState: 0)
        let client = MockMihomoClient(
            setModeHandler: { _ in
                let index = callIndex.withLock { count -> Int in
                    count += 1
                    return count
                }
                if index == 1 || index == 3 {
                    return await withCheckedContinuation { continuation in
                        gate.withLock { $0 = continuation }
                        entered.withLock { $0.take() }?.resume()
                    }
                }
                return .success(())
            }
        )
        let process = MockCoreProcess(defaultClient: client)
        let controller = CoreController(process: process)
        await controller.apply(profile: .standby, settings: CoreSettings(mode: .rule))

        // 1. Concurrent newer setMode waits for in-flight older setMode to settle, then wins.
        let firstModeTask = Task { @MainActor in
            try await controller.setMode(.global)
        }
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                entered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }
        let secondModeTask = Task { @MainActor in
            try await controller.setMode(.direct)
        }
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(client.setModeCalls == ["global"])
        #expect(client.configsResult.mode == "rule")

        gate.withLock { $0.take() }?.resume(returning: .success(()))

        await #expect(throws: MihomoError.cancelled) {
            try await firstModeTask.value
        }
        try await secondModeTask.value
        #expect(client.setModeCalls == ["global", "direct"])
        #expect(client.configsResult.mode == "direct")
        #expect(controller.lastSettings?.mode == .direct)
        if case .running(let info) = controller.state {
            #expect(info.mode == .direct)
        } else {
            Issue.record("expected .running(.direct), got \(controller.state)")
        }

        // 2. Lifecycle transition (stop) supersedes an in-flight setMode.
        let stoppedModeTask = Task { @MainActor in
            try await controller.setMode(.global)
        }
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                entered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }
        let stopTask = Task {
            await controller.stop()
        }
        #expect(await Self.waitUntil { controller.state == .stopped })
        gate.withLock { $0.take() }?.resume(returning: .success(()))
        await stopTask.value

        await #expect(throws: MihomoError.cancelled) {
            try await stoppedModeTask.value
        }
        #expect(controller.state == .stopped)
    }

    @Test func setModeSupersededByApplyCancelsInFlightPatchAndDoesNotClobberNewStart() async throws {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<Void, MihomoError>, Never>?>(initialState: nil)
        let entered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let firstClient = MockMihomoClient(
            setModeHandler: { _ in
                await withCheckedContinuation { continuation in
                    gate.withLock { $0 = continuation }
                    entered.withLock { $0.take() }?.resume()
                }
            }
        )
        let secondClient = MockMihomoClient(
            configs: CoreConfigs(
                mixedPort: 7894,
                mode: "direct",
                logLevel: "warning",
                allowLan: false,
                bindAddress: "127.0.0.1",
                tun: .init(enable: false)
            ))
        let startIndex = OSAllocatedUnfairLock(initialState: 0)
        let process = MockCoreProcess { _, _ in
            let index = startIndex.withLock { count -> Int in
                count += 1
                return count
            }
            return .success(index == 1 ? firstClient : secondClient)
        }
        let controller = CoreController(process: process)
        await controller.apply(profile: .standby, settings: CoreSettings(mode: .rule))

        let modeTask = Task { @MainActor in
            try await controller.setMode(.global)
        }
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                entered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }

        let applyTask = Task {
            await controller.apply(
                profile: .standby,
                settings: CoreSettings(mixedPort: 7894, controllerPort: 9094, mode: .direct)
            )
        }
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(process.startCalls.count == 1)

        gate.withLock { $0.take() }?.resume(returning: .success(()))
        await applyTask.value

        await #expect(throws: MihomoError.cancelled) {
            try await modeTask.value
        }
        #expect(process.startCalls.count == 2)
        #expect(controller.lastSettings == CoreSettings(mixedPort: 7894, controllerPort: 9094, mode: .direct))
        guard case .running(let info) = controller.state else {
            Issue.record("expected .running, got \(controller.state)")
            return
        }
        #expect(info.ports == CorePorts(mixed: 7894, controller: 9094))
        #expect(info.mode == .direct)
    }

    @Test func setModeSupersededPatchThatLandedPreservesActualModeWhenNewerPatchFails() async {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<Void, MihomoError>, Never>?>(initialState: nil)
        let entered = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let callIndex = OSAllocatedUnfairLock(initialState: 0)
        let client = MockMihomoClient(
            setModeHandler: { _ in
                let index = callIndex.withLock { count -> Int in
                    count += 1
                    return count
                }
                if index == 1 {
                    return await withCheckedContinuation { continuation in
                        gate.withLock { $0 = continuation }
                        entered.withLock { $0.take() }?.resume()
                    }
                }
                return .failure(.rejected(status: 500, message: "controller busy"))
            }
        )
        let process = MockCoreProcess(defaultClient: client)
        let controller = CoreController(process: process)
        await controller.apply(profile: .standby, settings: CoreSettings(mode: .rule))

        let firstModeTask = Task { @MainActor in
            try await controller.setMode(.global)
        }
        await withCheckedContinuation { continuation in
            let shouldWait = gate.withLock { $0 == nil }
            if shouldWait {
                entered.withLock { $0 = continuation }
            } else {
                continuation.resume()
            }
        }

        let secondModeTask = Task { @MainActor in
            try await controller.setMode(.direct)
        }
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(client.setModeCalls == ["global"])

        // Older PATCH lands on the core; newer PATCH then fails.
        gate.withLock { $0.take() }?.resume(returning: .success(()))

        await #expect(throws: MihomoError.cancelled) {
            try await firstModeTask.value
        }
        await #expect(throws: MihomoError.rejected(status: 500, message: "controller busy")) {
            try await secondModeTask.value
        }

        #expect(client.setModeCalls == ["global", "direct"])
        #expect(client.configsResult.mode == "global")
        #expect(controller.lastSettings?.mode == .global)
        guard case .running(let info) = controller.state else {
            Issue.record("expected .running(.global), got \(controller.state)")
            return
        }
        #expect(info.mode == .global)
    }

    @Test func setModePreCancelledCallerDoesNotIssuePatch() async {
        let client = MockMihomoClient()
        let process = MockCoreProcess(defaultClient: client)
        let controller = CoreController(process: process)
        await controller.apply(profile: .standby, settings: CoreSettings(mode: .rule))

        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try await controller.setMode(.global)
        }

        await #expect(throws: MihomoError.cancelled) {
            try await task.value
        }
        #expect(client.setModeCalls.isEmpty)
        #expect(controller.lastSettings?.mode == .rule)
    }

    @Test func applyPropagatesUsesFakeIPFromComposedSubscription() async {
        let controller = CoreController(process: MockCoreProcess())
        let fakeIPYAML = Data("dns:\n  enable: true\n  enhanced-mode: fake-ip\nrules:\n  - MATCH,DIRECT\n".utf8)
        await controller.apply(
            profile: .subscription(id: "fake", name: "FakeIP", rawYAML: fakeIPYAML),
            settings: CoreSettings()
        )
        guard case .running(let fakeInfo) = controller.state else {
            Issue.record("expected .running, got \(controller.state)")
            return
        }
        #expect(fakeInfo.usesFakeIP)

        await controller.apply(profile: .standby, settings: CoreSettings())
        guard case .running(let standbyInfo) = controller.state else {
            Issue.record("expected .running, got \(controller.state)")
            return
        }
        #expect(!standbyInfo.usesFakeIP)
    }

    @Test func tunSettingsComposesTUNAndVerifiesEnabledAndPreservesAcrossModeChange() async throws {
        let process = MockCoreProcess()
        let controller = CoreController(process: process)
        let tun = TUNSettings(enabled: true, routeExcludeAddresses: ["100.64.0.0/10"])

        await controller.apply(
            profile: .standby,
            settings: CoreSettings(mixedPort: 7890, controllerPort: 9090, mode: .rule, tun: tun)
        )

        guard case .running(let info) = controller.state else {
            Issue.record("expected .running with TUN enabled, got \(controller.state)")
            return
        }
        #expect(info.tunEnabled)
        #expect(process.startCalls.last?.configuration.contains("100.64.0.0/10") == true)

        try await controller.setMode(.global)
        guard case .running(let afterMode) = controller.state else {
            Issue.record("expected .running after mode switch, got \(controller.state)")
            return
        }
        #expect(afterMode.mode == .global)
        #expect(afterMode.tunEnabled)
    }

    @Test func verificationFailsWhenCoreReportsTUNDisabledWhileExpectedEnabled() async {
        let process = MockCoreProcess(
            defaultClient: MockMihomoClient(
                configs: CoreConfigs(
                    mixedPort: 7890,
                    mode: "rule",
                    logLevel: "warning",
                    allowLan: false,
                    bindAddress: "127.0.0.1",
                    tun: .init(enable: false)
                )
            )
        )
        let controller = CoreController(process: process)

        await controller.apply(
            profile: .standby,
            settings: CoreSettings(tun: TUNSettings(enabled: true))
        )

        guard case .failed(.verificationFailed(let reason)) = controller.state else {
            Issue.record("expected .verificationFailed, got \(controller.state)")
            return
        }
        #expect(reason.contains("tun.enable"))
        #expect(process.stopCount == 1)
    }

    @Test func autoAllocatesControllerPortAndPreservesAcrossReload() async {
        let allocatedCount = OSAllocatedUnfairLock(initialState: 0)
        let process = MockCoreProcess(allocatePortHandler: { excluding in
            let count = allocatedCount.withLock { current -> Int in
                current += 1
                return current
            }
            let candidate: UInt16 = count == 1 ? 51234 : 51235
            return candidate == excluding ? candidate + 1 : candidate
        })
        let controller = CoreController(process: process)

        await controller.apply(profile: .standby, settings: CoreSettings(mixedPort: 7890, controllerPort: nil))

        #expect(allocatedCount.withLock { $0 } == 1)
        #expect(process.startCalls.count == 1)
        #expect(process.startCalls[0].ports == CorePorts(mixed: 7890, controller: 51234))
        #expect(process.startCalls[0].configuration.contains("external-controller: 127.0.0.1:51234"))
        #expect(controller.lastSettings == CoreSettings(mixedPort: 7890, controllerPort: nil))
        guard case .running(let standbyInfo) = controller.state else {
            Issue.record("expected .running, got \(controller.state)")
            return
        }
        #expect(standbyInfo.ports == CorePorts(mixed: 7890, controller: 51234))

        // Reloading while running with Auto preserves the resolved controller port without re-allocating.
        let subYAML = Data("rules:\n  - MATCH,DIRECT\n".utf8)
        await controller.apply(
            profile: .subscription(id: "sub-1", name: "Sub", rawYAML: subYAML),
            settings: CoreSettings(mixedPort: 7890, controllerPort: nil, tun: TUNSettings(enabled: true))
        )

        #expect(allocatedCount.withLock { $0 } == 1)
        #expect(process.startCalls.count == 2)
        #expect(process.startCalls[1].ports == CorePorts(mixed: 7890, controller: 51234))
        guard case .running(let subInfo) = controller.state else {
            Issue.record("expected .running after reload, got \(controller.state)")
            return
        }
        #expect(subInfo.ports == CorePorts(mixed: 7890, controller: 51234))
        #expect(subInfo.tunEnabled)
    }

    @Test func autoControllerPortAllocationFailureSurfacesLaunchFailed() async {
        let process = MockCoreProcess(allocatePortHandler: { _ in nil })
        let controller = CoreController(process: process)

        await controller.apply(profile: .standby, settings: CoreSettings(mixedPort: 7890, controllerPort: nil))

        #expect(process.startCalls.isEmpty)
        #expect(controller.state == .failed(.process(.launchFailed("cannot allocate an available controller port"))))
    }

    @Test func autoControllerPortRetriesOnceOnTransientPortInUse() async {
        let nextPort = OSAllocatedUnfairLock<UInt16>(initialState: 52000)
        let process = MockCoreProcess(
            startHandler: { _, ports in
                if ports.controller == 52001 {
                    return .failure(.portInUse(port: 52001, use: .controller))
                }
                return .success(
                    MockMihomoClient(
                        configs: CoreConfigs(
                            mixedPort: Int(ports.mixed),
                            mode: "rule",
                            logLevel: "warning",
                            allowLan: false,
                            bindAddress: "127.0.0.1",
                            tun: .init(enable: false)
                        )))
            },
            allocatePortHandler: { _ in
                nextPort.withLock { current -> UInt16 in
                    current += 1
                    return current
                }
            }
        )
        let controller = CoreController(process: process)

        await controller.apply(profile: .standby, settings: CoreSettings(mixedPort: 7890, controllerPort: nil))

        #expect(process.startCalls.count == 2)
        #expect(process.startCalls[0].ports == CorePorts(mixed: 7890, controller: 52001))
        #expect(process.startCalls[1].ports == CorePorts(mixed: 7890, controller: 52002))
        guard case .running(let info) = controller.state else {
            Issue.record("expected .running after retry, got \(controller.state)")
            return
        }
        #expect(info.ports == CorePorts(mixed: 7890, controller: 52002))

        // Exhausting the single retry surfaces the second .portInUse failure; explicit port never retries.
        let alwaysInUseProcess = MockCoreProcess(
            startHandler: { _, ports in .failure(.portInUse(port: ports.controller, use: .controller)) },
            allocatePortHandler: { _ in 53000 }
        )
        let failingController = CoreController(process: alwaysInUseProcess)
        await failingController.apply(profile: .standby, settings: CoreSettings(mixedPort: 7890, controllerPort: nil))
        #expect(alwaysInUseProcess.startCalls.count == 2)
        #expect(failingController.state == .failed(.process(.portInUse(port: 53000, use: .controller))))

        let fixedController = CoreController(process: alwaysInUseProcess)
        await fixedController.apply(profile: .standby, settings: CoreSettings(mixedPort: 7890, controllerPort: 9099))
        #expect(alwaysInUseProcess.startCalls.count == 3)
        #expect(fixedController.state == .failed(.process(.portInUse(port: 9099, use: .controller))))
    }

    private static func waitUntil(
        withinSeconds seconds: Int = 5,
        condition: () -> Bool
    ) async -> Bool {
        if condition() { return true }
        await Task.yield()
        if condition() { return true }
        let deadline = DispatchTime.now() + .seconds(seconds)
        while !condition(), DispatchTime.now() < deadline {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(5)) {
                    continuation.resume()
                }
            }
        }
        return condition()
    }
}

private final class StreamingMockClient: MihomoClient, MihomoStreams, Sendable {
    private let base = MockMihomoClient()
    private let mockStreams = MockMihomoStreams()

    func version() async throws(MihomoError) -> CoreVersion { try await base.version() }
    func select(_ proxy: String, in group: String) async throws(MihomoError) { try await base.select(proxy, in: group) }
    func unpin(group: String) async throws(MihomoError) { try await base.unpin(group: group) }
    func configs() async throws(MihomoError) -> CoreConfigs { try await base.configs() }
    func setMode(_ mode: String) async throws(MihomoError) { try await base.setMode(mode) }
    func setTUNEnabled(_ enabled: Bool) async throws(MihomoError) { try await base.setTUNEnabled(enabled) }
    func proxies() async throws(MihomoError) -> ProxySnapshot { try await base.proxies() }
    func proxy(named name: String) async throws(MihomoError) -> ProxyNode { try await base.proxy(named: name) }
    func rules() async throws(MihomoError) -> RuleList { try await base.rules() }
    func connections() async throws(MihomoError) -> ConnectionSnapshot { try await base.connections() }
    func proxyProviders() async throws(MihomoError) -> ProxyProviderList { try await base.proxyProviders() }
    func ruleProviders() async throws(MihomoError) -> RuleProviderList { try await base.ruleProviders() }
    func delay(of proxy: String, url: String, timeout: Duration) async throws(MihomoError) -> ProxyDelay {
        try await base.delay(of: proxy, url: url, timeout: timeout)
    }
    func groupDelay(of group: String, url: String, timeout: Duration) async throws(MihomoError) -> GroupDelays {
        try await base.groupDelay(of: group, url: url, timeout: timeout)
    }
    func loadConfiguration(_ yaml: String, timeout: Duration) async throws(MihomoError) {
        try await base.loadConfiguration(yaml, timeout: timeout)
    }
    func closeAllConnections() async throws(MihomoError) { try await base.closeAllConnections() }
    func updateGeoData() async throws(MihomoError) { try await base.updateGeoData() }
    func updateRuleProvider(named name: String) async throws(MihomoError) {
        try await base.updateRuleProvider(named: name)
    }
    func updateProxyProvider(named name: String) async throws(MihomoError) {
        try await base.updateProxyProvider(named: name)
    }
    func flushDNSCache() async throws(MihomoError) { try await base.flushDNSCache() }
    func flushFakeIPCache() async throws(MihomoError) { try await base.flushFakeIPCache() }

    func traffic() -> MihomoStream<TrafficSample> { mockStreams.traffic() }
    func memory() -> MihomoStream<MemorySample> { mockStreams.memory() }
    func connections(interval: Duration) -> MihomoStream<ConnectionSnapshot> {
        mockStreams.connections(interval: interval)
    }
    func logs(level: LogMessage.Level) -> MihomoStream<LogMessage> { mockStreams.logs(level: level) }
}
