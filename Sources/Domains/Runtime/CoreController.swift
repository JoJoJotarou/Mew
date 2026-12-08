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
    public var controllerPort: UInt16
    public var mode: ProxyMode

    public init(mixedPort: UInt16 = 7890, controllerPort: UInt16 = 9090, mode: ProxyMode = .rule) {
        self.mixedPort = mixedPort
        self.controllerPort = controllerPort
        self.mode = mode
    }
}

/// Snapshot of the currently running core configuration and composer overrides.
public struct CoreRunningInfo: Equatable, Sendable {
    public let profile: CoreProfileSummary
    public let ports: CorePorts
    public let mode: ProxyMode
    public let overrides: [Override]

    public init(profile: CoreProfileSummary, ports: CorePorts, mode: ProxyMode, overrides: [Override]) {
        self.profile = profile
        self.ports = ports
        self.mode = mode
        self.overrides = overrides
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

    private let process: any CoreProcess
    private var generation: UInt64 = 0
    private var activeTask: Task<Void, Never>?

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
        let previousTask = activeTask
        activeTask = nil
        previousTask?.cancel()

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
                previousTask: previousTask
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

    /// Cancels any in-flight start, stops the running core if active, clears `client`, and
    /// transitions `state` to `.failed(failure)`.
    public func fail(with failure: CoreFailure) async {
        generation &+= 1
        let myGeneration = generation
        let previousTask = activeTask
        activeTask = nil
        previousTask?.cancel()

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
        let previousTask = activeTask
        activeTask = nil
        previousTask?.cancel()
        client = nil
        state = .stopped
        await previousTask?.value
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
        previousTask: Task<Void, Never>?
    ) async {
        defer {
            if generation == myGeneration {
                activeTask = nil
            }
        }

        guard generation == myGeneration else { return }
        await previousTask?.value
        guard generation == myGeneration else { return }

        if settings.mixedPort == 0 {
            await failBeforeStart(.invalidPort(0, use: .mixed), generation: myGeneration, wasActive: wasActive)
            return
        }
        if settings.controllerPort == 0 {
            await failBeforeStart(.invalidPort(0, use: .controller), generation: myGeneration, wasActive: wasActive)
            return
        }
        if settings.mixedPort == settings.controllerPort {
            await failBeforeStart(.samePort(settings.mixedPort), generation: myGeneration, wasActive: wasActive)
            return
        }

        let runtimeConfig: RuntimeConfig
        do {
            let composerSettings = ComposerSettings(
                mixedPort: Int(settings.mixedPort),
                controllerPort: Int(settings.controllerPort),
                mode: settings.mode
            )
            runtimeConfig =
                switch profile {
                case .standby:
                    try ProfileComposer.standby(settings: composerSettings)
                case .subscription(let id, _, let rawYAML):
                    try ProfileComposer.compose(subscription: rawYAML, profileID: id, settings: composerSettings)
                }
        } catch {
            await failBeforeStart(.compositionFailed(error), generation: myGeneration, wasActive: wasActive)
            return
        }

        guard generation == myGeneration else { return }
        if Task.isCancelled {
            await cancelLatest(generation: myGeneration, stopProcess: wasActive)
            return
        }

        let ports = CorePorts(mixed: settings.mixedPort, controller: settings.controllerPort)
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
                overrides: runtimeConfig.overrides
            ))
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
        if configs.tun.enable {
            return "core reported tun.enable true, expected false"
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
