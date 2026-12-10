import Foundation
import Mihomo
import Observation
import Profiles

/// The profile input applied to `CoreController`.
public enum CoreProfile: Equatable, Sendable {
    case standby
    case subscription(id: String, name: String, rawYAML: Data)

    /// Metadata summary without the raw YAML payload.
    public var summary: CoreProfileSummary {
        switch self {
        case .standby: .standby
        case .subscription(let id, let name, _): .subscription(id: id, name: name)
        }
    }
}

/// Summary of the active or starting profile without carrying the raw YAML data.
public enum CoreProfileSummary: Equatable, Sendable {
    case standby
    case subscription(id: String, name: String)
}

/// Mew-controlled core listener and routing settings.
public struct CoreSettings: Equatable, Sendable {
    public var mixedPort: UInt16
    /// Explicit controller port, or `nil` to auto-allocate an ephemeral loopback port.
    public var controllerPort: UInt16?
    public var mode: ProxyMode
    public var tun: TUNSettings?

    public init(
        mixedPort: UInt16 = 7890,
        controllerPort: UInt16? = nil,
        mode: ProxyMode = .rule,
        tun: TUNSettings? = nil
    ) {
        self.mixedPort = mixedPort
        self.controllerPort = controllerPort
        self.mode = mode
        self.tun = tun
    }
}

/// Snapshot of the currently running core configuration and composer overrides.
public struct CoreRunningInfo: Equatable, Sendable {
    public let profile: CoreProfileSummary
    public let ports: CorePorts
    public let mode: ProxyMode
    public let overrides: [Override]
    public let usesFakeIP: Bool
    public let tunEnabled: Bool

    public init(
        profile: CoreProfileSummary,
        ports: CorePorts,
        mode: ProxyMode,
        overrides: [Override],
        usesFakeIP: Bool = false,
        tunEnabled: Bool = false
    ) {
        self.profile = profile
        self.ports = ports
        self.mode = mode
        self.overrides = overrides
        self.usesFakeIP = usesFakeIP
        self.tunEnabled = tunEnabled
    }
}

/// Typed failure reported by `CoreController`.
public enum CoreFailure: Error, Equatable, Sendable {
    case samePort(UInt16)
    case invalidPort(UInt16, use: CoreProcessError.PortUse)
    case profileReadFailed(ProfileStoreError)
    case compositionFailed(ProfileComposerError)
    case process(CoreProcessError)
    case verificationFailed(String)
}

/// Lifecycle state of the managed mihomo core.
public enum CoreState: Equatable, Sendable {
    case stopped
    case starting(profile: CoreProfileSummary, ports: CorePorts)
    case running(CoreRunningInfo)
    case failed(CoreFailure)
}

/// Orchestrates composing runtime configuration, starting/stopping `CoreProcess`,
/// verifying read-back via `GET /configs`, and serializing state transitions with a
/// monotonic generation counter so superseded starts never clobber newer state.
@MainActor
@Observable
public final class CoreController {
    public private(set) var state: CoreState = .stopped
    public private(set) var client: (any MihomoClient)?
    /// Wiring seam for `CoreSession`: exposes WebSocket streams when the active `client` conforms to `MihomoStreams`.
    public var streams: (any MihomoStreams)? { client as? any MihomoStreams }
    public private(set) var lastSettings: CoreSettings?
    public private(set) var lastProfile: CoreProfile?
    /// Called synchronously on the main actor whenever a live mode change updates `state` and `lastSettings`.
    @ObservationIgnored public var onRunningModeChanged: (@MainActor (ProxyMode) -> Void)?

    private let process: any CoreProcess
    private var generation: UInt64 = 0
    private var modeGeneration: UInt64 = 0
    private var activeTask: Task<Void, Never>?
    private var modeTask: Task<Void, Never>?

    public init(process: any CoreProcess) {
        self.process = process
    }

    /// Validates `settings`, composes YAML for `profile`, restarts the core over stdin, and
    /// verifies `GET /configs` matches the requested mixed port, outbound mode, and loopback-only
    /// security settings.
    ///
    /// If validation or composition fails while a core is currently running or starting, the
    /// active core is stopped and `client` is cleared so traffic never silently continues
    /// under the previous profile.
    public func apply(profile: CoreProfile, settings: CoreSettings) async {
        generation &+= 1
        let myGeneration = generation
        modeGeneration &+= 1
        let previousTask = activeTask
        activeTask = nil
        previousTask?.cancel()
        let previousModeTask = modeTask
        modeTask = nil
        previousModeTask?.cancel()

        lastProfile = profile
        lastSettings = settings

        let wasActive =
            switch state {
            case .starting, .running: true
            case .stopped, .failed: client != nil || previousTask != nil
            }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runApply(
                generation: myGeneration,
                profile: profile,
                settings: settings,
                wasActive: wasActive,
                previousTask: previousTask,
                previousModeTask: previousModeTask
            )
        }
        activeTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Re-applies `lastProfile` and `lastSettings` if `apply(profile:settings:)` has been
    /// called previously.
    public func restart() async {
        guard let lastProfile, let lastSettings else { return }
        await apply(profile: lastProfile, settings: lastSettings)
    }

    /// Switches the running core's outbound mode via `PATCH /configs`, cancelling any
    /// superseded in-flight patch and waiting for it to finish before sending the next patch
    /// so wire order stays deterministic, and synchronizing `state` and `lastSettings` with
    /// the core's applied mode.
    public func setMode(_ mode: ProxyMode) async throws(MihomoError) {
        guard !Task.isCancelled else {
            throw .cancelled
        }
        guard activeTask == nil, case .running = state, let client else {
            throw .unreachable("core is not running")
        }
        let myGeneration = generation
        modeGeneration &+= 1
        let myModeGeneration = modeGeneration
        let previousModeTask = modeTask
        modeTask = nil
        previousModeTask?.cancel()

        let operation = Task<Result<Void, MihomoError>, Never> { @MainActor [weak self] in
            await previousModeTask?.value
            guard let self,
                !Task.isCancelled,
                self.generation == myGeneration,
                self.modeGeneration == myModeGeneration,
                case .running = self.state
            else {
                return .failure(.cancelled)
            }
            do throws(MihomoError) {
                try await client.setMode(mode.rawValue)
                // Record the landed mode immediately even if a newer request already bumped
                // `modeGeneration`, so a subsequent failed patch cannot leave local state stale.
                if self.generation == myGeneration {
                    self.applyRunningMode(mode)
                }
                return .success(())
            } catch {
                if !Task.isCancelled,
                    self.generation == myGeneration,
                    self.modeGeneration == myModeGeneration,
                    let configs = try? await client.configs(),
                    let synced = ProxyMode(rawValue: configs.mode.lowercased()),
                    self.generation == myGeneration,
                    self.modeGeneration == myModeGeneration
                {
                    self.applyRunningMode(synced)
                }
                return .failure(error)
            }
        }
        let trackedTask = Task<Void, Never> { @MainActor [weak self] in
            defer {
                if let self, self.generation == myGeneration, self.modeGeneration == myModeGeneration {
                    self.modeTask = nil
                }
            }
            await withTaskCancellationHandler {
                _ = await operation.value
            } onCancel: {
                operation.cancel()
            }
        }
        modeTask = trackedTask

        let result = await withTaskCancellationHandler {
            await operation.value
        } onCancel: {
            trackedTask.cancel()
        }
        try result.get()
        guard !Task.isCancelled,
            generation == myGeneration,
            modeGeneration == myModeGeneration,
            case .running = state
        else {
            throw .cancelled
        }
    }

    private func applyRunningMode(_ mode: ProxyMode) {
        guard case .running(let latest) = state else { return }
        lastSettings?.mode = mode
        state = .running(
            CoreRunningInfo(
                profile: latest.profile,
                ports: latest.ports,
                mode: mode,
                overrides: latest.overrides,
                usesFakeIP: latest.usesFakeIP,
                tunEnabled: latest.tunEnabled
            ))
        onRunningModeChanged?(mode)
    }

    /// Cancels any in-flight start, stops the running core if active, clears `client`, and
    /// transitions `state` to `.failed(failure)`.
    public func fail(with failure: CoreFailure) async {
        generation &+= 1
        let myGeneration = generation
        modeGeneration &+= 1
        let previousTask = activeTask
        activeTask = nil
        previousTask?.cancel()
        let previousModeTask = modeTask
        modeTask = nil
        previousModeTask?.cancel()

        lastProfile = nil
        lastSettings = nil

        let wasActive =
            switch state {
            case .starting, .running: true
            case .stopped, .failed: client != nil
            }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if generation == myGeneration {
                    activeTask = nil
                }
            }
            await previousTask?.value
            await previousModeTask?.value
            await self.failBeforeStart(failure, generation: myGeneration, wasActive: wasActive)
        }
        activeTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Cancels any in-flight start, stops the running core, clears `client`, and resets
    /// `state` to `.stopped`.
    public func stop() async {
        generation &+= 1
        let myGeneration = generation
        modeGeneration &+= 1
        let previousTask = activeTask
        activeTask = nil
        previousTask?.cancel()
        let previousModeTask = modeTask
        modeTask = nil
        previousModeTask?.cancel()
        client = nil
        state = .stopped
        await previousTask?.value
        await previousModeTask?.value
        guard generation == myGeneration else { return }
        await process.stop()
        if generation == myGeneration {
            client = nil
            state = .stopped
        }
    }

    private func runApply(
        generation myGeneration: UInt64,
        profile: CoreProfile,
        settings: CoreSettings,
        wasActive: Bool,
        previousTask: Task<Void, Never>?,
        previousModeTask: Task<Void, Never>?
    ) async {
        defer {
            if generation == myGeneration {
                activeTask = nil
            }
        }

        guard generation == myGeneration else { return }
        await previousTask?.value
        await previousModeTask?.value
        guard generation == myGeneration else { return }

        if settings.mixedPort == 0 {
            await failBeforeStart(.invalidPort(0, use: .mixed), generation: myGeneration, wasActive: wasActive)
            return
        }
        if let fixedControllerPort = settings.controllerPort {
            if fixedControllerPort == 0 {
                await failBeforeStart(.invalidPort(0, use: .controller), generation: myGeneration, wasActive: wasActive)
                return
            }
            if settings.mixedPort == fixedControllerPort {
                await failBeforeStart(.samePort(settings.mixedPort), generation: myGeneration, wasActive: wasActive)
                return
            }
        }

        let isAutoControllerPort = settings.controllerPort == nil
        var resolvedControllerPort: UInt16
        if let fixedControllerPort = settings.controllerPort {
            resolvedControllerPort = fixedControllerPort
        } else if case .running(let running) = state,
            running.ports.controller != 0,
            running.ports.controller != settings.mixedPort
        {
            resolvedControllerPort = running.ports.controller
        } else {
            let allocated = await process.allocateAvailablePort(excluding: settings.mixedPort)
            guard generation == myGeneration else { return }
            if Task.isCancelled {
                await cancelLatest(generation: myGeneration, stopProcess: wasActive)
                return
            }
            guard let allocated, allocated != 0, allocated != settings.mixedPort else {
                await failBeforeStart(
                    .process(.launchFailed("cannot allocate an available controller port")),
                    generation: myGeneration,
                    wasActive: wasActive
                )
                return
            }
            resolvedControllerPort = allocated
        }

        var runtimeConfig: RuntimeConfig
        do throws(ProfileComposerError) {
            runtimeConfig = try Self.composeConfig(
                profile: profile,
                settings: settings,
                controllerPort: resolvedControllerPort
            )
        } catch {
            await failBeforeStart(.compositionFailed(error), generation: myGeneration, wasActive: wasActive)
            return
        }

        guard generation == myGeneration else { return }
        if Task.isCancelled {
            await cancelLatest(generation: myGeneration, stopProcess: wasActive)
            return
        }

        var ports = CorePorts(mixed: settings.mixedPort, controller: resolvedControllerPort)
        let summary = profile.summary
        client = nil
        state = .starting(profile: summary, ports: ports)

        let startedClient: any MihomoClient
        do {
            let yaml = String(decoding: runtimeConfig.yaml, as: UTF8.self)
            startedClient = try await process.start(configuration: yaml, ports: ports)
        } catch .cancelled {
            guard generation == myGeneration else { return }
            await cancelLatest(generation: myGeneration, stopProcess: true)
            return
        } catch .portInUse(port: _, use: .controller) where isAutoControllerPort {
            guard generation == myGeneration else { return }
            if Task.isCancelled {
                await cancelLatest(generation: myGeneration, stopProcess: true)
                return
            }
            guard let retryPort = await process.allocateAvailablePort(excluding: settings.mixedPort),
                retryPort != 0,
                retryPort != settings.mixedPort
            else {
                guard generation == myGeneration else { return }
                if Task.isCancelled {
                    await cancelLatest(generation: myGeneration, stopProcess: true)
                    return
                }
                client = nil
                state = .failed(.process(.launchFailed("cannot allocate an available controller port")))
                return
            }
            guard generation == myGeneration else { return }
            if Task.isCancelled {
                await cancelLatest(generation: myGeneration, stopProcess: true)
                return
            }
            do throws(ProfileComposerError) {
                runtimeConfig = try Self.composeConfig(
                    profile: profile,
                    settings: settings,
                    controllerPort: retryPort
                )
            } catch {
                await failBeforeStart(.compositionFailed(error), generation: myGeneration, wasActive: true)
                return
            }
            ports = CorePorts(mixed: settings.mixedPort, controller: retryPort)
            state = .starting(profile: summary, ports: ports)
            do {
                let retryYAML = String(decoding: runtimeConfig.yaml, as: UTF8.self)
                startedClient = try await process.start(configuration: retryYAML, ports: ports)
            } catch .cancelled {
                guard generation == myGeneration else { return }
                await cancelLatest(generation: myGeneration, stopProcess: true)
                return
            } catch {
                guard generation == myGeneration else { return }
                client = nil
                state = .failed(.process(error))
                return
            }
        } catch {
            guard generation == myGeneration else { return }
            client = nil
            state = .failed(.process(error))
            return
        }

        guard generation == myGeneration else { return }
        if Task.isCancelled {
            await cancelLatest(generation: myGeneration, stopProcess: true)
            return
        }

        let configs: CoreConfigs
        do {
            configs = try await startedClient.configs()
        } catch .cancelled {
            guard generation == myGeneration else { return }
            await cancelLatest(generation: myGeneration, stopProcess: true)
            return
        } catch {
            guard generation == myGeneration else { return }
            if Task.isCancelled {
                await cancelLatest(generation: myGeneration, stopProcess: true)
                return
            }
            await process.stop()
            guard generation == myGeneration else { return }
            client = nil
            state = .failed(.verificationFailed("GET /configs failed: \(error)"))
            return
        }

        guard generation == myGeneration else { return }
        if Task.isCancelled {
            await cancelLatest(generation: myGeneration, stopProcess: true)
            return
        }

        if let mismatch = Self.verificationMismatch(configs: configs, expected: settings) {
            await process.stop()
            guard generation == myGeneration else { return }
            client = nil
            state = .failed(.verificationFailed(mismatch))
            return
        }

        client = startedClient
        state = .running(
            CoreRunningInfo(
                profile: summary,
                ports: ports,
                mode: settings.mode,
                overrides: runtimeConfig.overrides,
                usesFakeIP: runtimeConfig.usesFakeIP,
                tunEnabled: settings.tun?.enabled ?? false
            ))
    }

    private static func composeConfig(
        profile: CoreProfile,
        settings: CoreSettings,
        controllerPort: UInt16
    ) throws(ProfileComposerError) -> RuntimeConfig {
        let composerSettings = ComposerSettings(
            mixedPort: Int(settings.mixedPort),
            controllerPort: Int(controllerPort),
            mode: settings.mode,
            tun: settings.tun
        )
        return switch profile {
        case .standby:
            try ProfileComposer.standby(settings: composerSettings)
        case .subscription(let id, _, let rawYAML):
            try ProfileComposer.compose(subscription: rawYAML, profileID: id, settings: composerSettings)
        }
    }

    private static func verificationMismatch(configs: CoreConfigs, expected settings: CoreSettings) -> String? {
        if configs.mixedPort != Int(settings.mixedPort) {
            return "core reported mixed-port \(configs.mixedPort), expected \(settings.mixedPort)"
        }
        if configs.mode.lowercased() != settings.mode.rawValue {
            return "core reported mode '\(configs.mode)', expected '\(settings.mode.rawValue)'"
        }
        if configs.allowLan {
            return "core reported allow-lan true, expected false"
        }
        if configs.bindAddress != "127.0.0.1" {
            return "core reported bind-address '\(configs.bindAddress)', expected '127.0.0.1'"
        }
        let expectedTUNEnabled = settings.tun?.enabled ?? false
        if configs.tun.enable != expectedTUNEnabled {
            return "core reported tun.enable \(configs.tun.enable), expected \(expectedTUNEnabled)"
        }
        return nil
    }

    private func failBeforeStart(_ failure: CoreFailure, generation myGeneration: UInt64, wasActive: Bool) async {
        guard generation == myGeneration else { return }
        client = nil
        if wasActive {
            await process.stop()
            guard generation == myGeneration else { return }
        }
        if Task.isCancelled {
            state = .stopped
            return
        }
        state = .failed(failure)
    }

    private func cancelLatest(generation myGeneration: UInt64, stopProcess: Bool) async {
        guard generation == myGeneration else { return }
        client = nil
        if stopProcess {
            await process.stop()
            guard generation == myGeneration else { return }
        }
        client = nil
        state = .stopped
    }
}
