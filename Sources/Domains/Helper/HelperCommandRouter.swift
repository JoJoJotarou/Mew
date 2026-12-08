import Foundation
import os

/// Composes privileged command executors behind `HelperCommandHandler`.
///
/// Wires `RootCoreExecutor` for `startCore` / `stopCore`, while keeping system proxy and DNS
/// operations explicitly `.notImplemented` until M3-04 / M3-05.
public final class HelperCommandRouter: HelperCommandHandler, Sendable {
    public let coreExecutor: RootCoreExecutor
    private let shuttingDown = OSAllocatedUnfairLock(initialState: false)

    public init(coreExecutor: RootCoreExecutor) {
        self.coreExecutor = coreExecutor
    }

    public var isShuttingDown: Bool {
        shuttingDown.withLock { $0 }
    }

    /// Marks the router as shutting down synchronously so any late `startCore` arriving before
    /// `HelperXPCServer.invalidate()` completes is rejected immediately.
    public func beginShutdown() {
        shuttingDown.withLock { $0 = true }
    }

    public func startCore(
        _ request: StartCoreRequest,
        resolvedBinaryPath: String
    ) async -> HelperResponse<StartCoreReply> {
        guard !isShuttingDown else {
            return .failure(code: .coreFailed, message: "Helper is shutting down")
        }
        return await coreExecutor.startCore(request, resolvedBinaryPath: resolvedBinaryPath)
    }

    public func stopCore() async -> HelperResponse<HelperAck> {
        await coreExecutor.stopCore()
    }

    public func setSystemProxy(_ request: SetSystemProxyRequest) async -> HelperResponse<HelperAck> {
        .failure(code: .notImplemented, message: "setSystemProxy is not implemented")
    }

    public func restoreSystemProxy() async -> HelperResponse<HelperAck> {
        .failure(code: .notImplemented, message: "restoreSystemProxy is not implemented")
    }

    public func publishDNS(_ request: PublishDNSRequest) async -> HelperResponse<HelperAck> {
        .failure(code: .notImplemented, message: "publishDNS is not implemented")
    }

    public func clearDNS() async -> HelperResponse<HelperAck> {
        .failure(code: .notImplemented, message: "clearDNS is not implemented")
    }

    /// Marks the router as shutting down and stops any active privileged child processes cleanly.
    public func shutdown() async {
        beginShutdown()
        _ = await coreExecutor.stopCore()
    }
}
