import Foundation

/// Immutable snapshot of network path reachability and active interface signature used
/// to suppress redundant `.networkChanged` notifications when path state has not changed.
public struct NetworkPathState: Sendable, Equatable {
    public let isSatisfied: Bool
    public let interfaceSignature: String

    public init(isSatisfied: Bool, interfaceSignature: String) {
        self.isSatisfied = isSatisfied
        self.interfaceSignature = interfaceSignature
    }
}

/// System sleep/wake and network path change events observed read-only by the platform layer.
public enum SystemLifecycleEvent: Sendable, Equatable {
    case willSleep
    case didWake
    case networkChanged(isSatisfied: Bool)
}

/// Observes system sleep/wake and network path transitions as an async stream of events.
public protocol SystemLifecycleMonitor: Sendable {
    var events: AsyncStream<SystemLifecycleEvent> { get }
}
