import Mihomo

/// The mihomo core as a process of this user: one at a time, fed a whole configuration on
/// start. The configuration must set the mixed and controller ports `start` is given.
public protocol CoreProcess: Sendable {
    /// Starts the core with `configuration` and returns a client for its controller once the
    /// core is ready: it reports the expected version, answers `GET /configs`, its mixed port
    /// completes a SOCKS5 handshake, and it forwards traffic, which it does only once it has
    /// loaded the configuration's providers. A running core is stopped first. Every start has a
    /// new controller secret. A start that fails leaves no process behind.
    func start(configuration: String, ports: CorePorts) async throws(CoreProcessError) -> any MihomoClient

    /// Starts the core with `configuration`, requiring the privileged root helper when
    /// `requiresPrivilegedCore` is `true` (e.g. when TUN Mode is enabled). A privileged start
    /// fails if the helper cannot be used.
    func start(
        configuration: String,
        ports: CorePorts,
        requiresPrivilegedCore: Bool
    ) async throws(CoreProcessError) -> any MihomoClient

    /// Ends the running core, if any, and returns once it has exited.
    func stop() async

    /// Allocates an available ephemeral TCP port on 127.0.0.1 other than `excluding`.
    func allocateAvailablePort(excluding: UInt16) async -> UInt16?
}

extension CoreProcess {
    public func start(
        configuration: String,
        ports: CorePorts,
        requiresPrivilegedCore: Bool
    ) async throws(CoreProcessError) -> any MihomoClient {
        guard !requiresPrivilegedCore else { throw .helperUnavailable(.unavailable) }
        return try await start(configuration: configuration, ports: ports)
    }

    public func allocateAvailablePort(excluding: UInt16) async -> UInt16? {
        nil
    }
}

/// The ports a configuration makes the core listen on, all on 127.0.0.1.
public struct CorePorts: Equatable, Sendable {
    public let mixed: UInt16
    public let controller: UInt16

    public init(mixed: UInt16, controller: UInt16) {
        self.mixed = mixed
        self.controller = controller
    }
}

public enum CoreProcessError: Error, Equatable {
    /// What a port is for, so the user knows which setting to change.
    public enum PortUse: Equatable, Sendable {
        case mixed
        case controller
    }

    /// What is missing from the app.
    public enum Part: Equatable, Sendable {
        case core
        case supervisor
        /// One of the bundled GEO data files.
        case geoData
    }

    /// Another program holds the port on 127.0.0.1; nothing was started.
    case portInUse(port: UInt16, use: PortUse)
    /// The app lacks a file it runs the core with; nothing was started.
    case missing(Part, path: String)
    /// The core could not be launched, or its home not prepared, with the system's reason.
    case launchFailed(String)
    /// A privileged start could not use the helper; no unprivileged core was started.
    case helperUnavailable(HelperClientError)
    /// The core did not become ready in time and was stopped. `reason` is the last check that
    /// failed; `log` the core's last lines.
    case notReady(reason: String, log: [String])
    /// The core exited before it was ready, with its exit status (128 + signal for a signal)
    /// and its last lines.
    case exitedDuringStart(status: Int32, log: [String])
    /// The caller's task was cancelled during the start; the core was stopped.
    case cancelled
}
