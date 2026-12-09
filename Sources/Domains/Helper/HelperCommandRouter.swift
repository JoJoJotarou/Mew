import Foundation
import os

/// Composes privileged command executors behind `HelperCommandHandler`.
///
/// Wires `RootCoreExecutor`, `SystemProxyExecutor`, and `EphemeralDNSExecutor`,
/// enforcing startup recovery gating, disconnect epoch checks, unexpected core-exit
/// cleanup, shutdown gating, and the mandatory teardown order (`clearDNS` ->
/// `restoreSystemProxy` -> `stopCore`).
public final class HelperCommandRouter: HelperCommandHandler, Sendable {
    public let coreExecutor: RootCoreExecutor
    public let systemProxyExecutor: SystemProxyExecutor
    public let dnsExecutor: EphemeralDNSExecutor
    private let shuttingDown = OSAllocatedUnfairLock(initialState: false)
    private let activityEpoch = OSAllocatedUnfairLock(initialState: UInt64(0))
    private let startupRecoveryTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    public init(
        coreExecutor: RootCoreExecutor,
        systemProxyExecutor: SystemProxyExecutor,
        dnsExecutor: EphemeralDNSExecutor
    ) {
        self.coreExecutor = coreExecutor
        self.systemProxyExecutor = systemProxyExecutor
        self.dnsExecutor = dnsExecutor

        let previousUnexpectedExit = coreExecutor.currentOnUnexpectedExit
        coreExecutor.setOnUnexpectedExit { [weak self] in
            await self?.handleUnexpectedCoreExit()
            await previousUnexpectedExit?()
        }
    }

    public var isShuttingDown: Bool {
        shuttingDown.withLock { $0 }
    }

    /// Monotonic counter incremented whenever an authorized client connects or issues a mutating
    /// takeover command so queued disconnect/crash cleanups never tear down a newer session.
    public func currentActivityEpoch() -> UInt64 {
        activityEpoch.withLock { $0 }
    }

    /// Records that a new authorized XPC client has connected, invalidating any in-flight
    /// disconnect cleanup from a prior connection.
    public func noteClientConnected() {
        bumpActivityEpoch()
    }

    /// Marks the router as shutting down synchronously so any late mutating commands arriving
    /// before `HelperXPCServer.invalidate()` completes are rejected immediately.
    public func beginShutdown() {
        shuttingDown.withLock { $0 = true }
    }

    /// Starts startup crash recovery asynchronously so `main.swift` never stalls launchd's main
    /// thread while guaranteeing every command awaits completion before touching proxy/DNS/core state.
    public func beginStartupRecovery() {
        startupRecoveryTask.withLock { current in
            guard current == nil else { return }
            current = Task { [weak self] in
                guard let self else { return }
                await self.runStartupRecovery()
            }
        }
    }

    /// Runs startup crash recovery for any leftover system proxy journal.
    /// Idempotent when `beginStartupRecovery()` has already been started.
    public func recoverOnStartup() async {
        if let existing = startupRecoveryTask.withLock({ $0 }) {
            await existing.value
            return
        }
        await runStartupRecovery()
    }

    public func startCore(
        _ request: StartCoreRequest,
        resolvedBinaryPath: String
    ) async -> HelperResponse<StartCoreReply> {
        guard !isShuttingDown else {
            return .failure(code: .coreFailed, message: "Helper is shutting down")
        }
        bumpActivityEpoch()
        await waitForStartupRecovery()
        guard !isShuttingDown else {
            return .failure(code: .coreFailed, message: "Helper is shutting down")
        }
        let reply = await coreExecutor.startCore(request, resolvedBinaryPath: resolvedBinaryPath)
        if isShuttingDown {
            if reply.isSuccess {
                _ = await coreExecutor.stopCore()
            }
            return .failure(code: .coreFailed, message: "Helper is shutting down")
        }
        return reply
    }

    public func stopCore() async -> HelperResponse<HelperAck> {
        await coreExecutor.stopCore()
    }

    public func setSystemProxy(_ request: SetSystemProxyRequest) async -> HelperResponse<HelperAck> {
        guard !isShuttingDown else {
            return .failure(code: .proxyFailed, message: "Helper is shutting down")
        }
        bumpActivityEpoch()
        await waitForStartupRecovery()
        guard !isShuttingDown else {
            return .failure(code: .proxyFailed, message: "Helper is shutting down")
        }
        return await systemProxyExecutor.setSystemProxy(request)
    }

    public func restoreSystemProxy() async -> HelperResponse<HelperAck> {
        await waitForStartupRecovery()
        return await systemProxyExecutor.restoreSystemProxy()
    }

    public func publishDNS(_ request: PublishDNSRequest) async -> HelperResponse<HelperAck> {
        guard !isShuttingDown else {
            return .failure(code: .dnsFailed, message: "Helper is shutting down")
        }
        bumpActivityEpoch()
        await waitForStartupRecovery()
        guard !isShuttingDown else {
            return .failure(code: .dnsFailed, message: "Helper is shutting down")
        }
        return await dnsExecutor.publishDNS(request)
    }

    public func clearDNS() async -> HelperResponse<HelperAck> {
        await waitForStartupRecovery()
        return await dnsExecutor.clearDNS()
    }

    /// Cleans up active takeover state when the last XPC client disconnects without permanently
    /// shutting down the daemon, following the mandatory safe order:
    /// 1. Clear ephemeral DNS (`SCDynamicStore`)
    /// 2. Restore system proxy (`SCPreferences`)
    /// 3. Stop root core process
    ///
    /// Aborts immediately before any step if the helper begins shutting down, `shouldContinue()`
    /// becomes `false`, or a newer client connection/command advances `activityEpoch`.
    public func cleanupAfterClientDisconnect(
        shouldContinue: @escaping @Sendable () -> Bool = { true }
    ) async {
        let epoch = currentActivityEpoch()
        await waitForStartupRecovery()
        guard !isShuttingDown, shouldContinue(), currentActivityEpoch() == epoch else { return }
        _ = await dnsExecutor.clearDNS()
        guard !isShuttingDown, shouldContinue(), currentActivityEpoch() == epoch else { return }
        _ = await systemProxyExecutor.restoreSystemProxy()
        guard !isShuttingDown, shouldContinue(), currentActivityEpoch() == epoch else { return }
        _ = await coreExecutor.stopCore()
    }

    /// Marks the router as shutting down and tears down DNS, system proxy, and core in safe order.
    public func shutdown() async {
        beginShutdown()
        await waitForStartupRecovery()
        _ = await dnsExecutor.clearDNS()
        _ = await systemProxyExecutor.restoreSystemProxy()
        _ = await coreExecutor.stopCore()
    }

    // MARK: - Internal

    private func bumpActivityEpoch() {
        activityEpoch.withLock { $0 &+= 1 }
    }

    private func runStartupRecovery() async {
        await coreExecutor.recoverOnStartup()
        let response = await systemProxyExecutor.recoverIfNeeded()
        if let error = response.error {
            Log.helper.warning(
                "Startup system proxy crash recovery failed [\(error.code.rawValue, privacy: .public)]: \(error.message, privacy: .public)"
            )
        }
    }

    private func waitForStartupRecovery() async {
        guard let task = startupRecoveryTask.withLock({ $0 }) else { return }
        await task.value
    }

    private func handleUnexpectedCoreExit() async {
        let epoch = currentActivityEpoch()
        await waitForStartupRecovery()
        guard !isShuttingDown, currentActivityEpoch() == epoch else { return }
        Log.helper.warning("Root core exited unexpectedly; clearing ephemeral DNS and restoring system proxy")
        _ = await dnsExecutor.clearDNS()
        guard !isShuttingDown, currentActivityEpoch() == epoch else { return }
        _ = await systemProxyExecutor.restoreSystemProxy()
    }
}
