import Darwin
import Dispatch
import Foundation
import Helper
import Runtime
import Security
import ServiceManagement
import os

private func isServiceManagementError(_ nsError: NSError, code: Int) -> Bool {
    guard nsError.code == code else { return false }
    if #available(macOS 15.0, *), nsError.domain == SMAppServiceErrorDomain {
        return true
    }
    return nsError.domain == NSOSStatusErrorDomain
        || nsError.domain == "SMAppServiceErrorDomain"
        || nsError.domain == "kSMErrorDomainFramework"
        || nsError.domain == "kSMErrorDomainLaunchd"
        || nsError.domain == "kSMErrorDomainIPC"
}

/// Injectable seam over `SMAppService.daemon(plistName:)` so unit tests never touch real launchd registration.
public protocol DaemonServiceManaging: Sendable {
    var status: HelperRegistrationStatus { get }
    func register() throws
    func unregister() async throws
    func openSystemSettingsLoginItems()
}

/// Production `SMAppService` wrapper for Mew's LaunchDaemon helper.
public struct SMAppServiceDaemonManager: DaemonServiceManaging {
    public let plistName: String

    public init(plistName: String = HelperIdentity.launchDaemonPlistName) {
        self.plistName = plistName
    }

    public var status: HelperRegistrationStatus {
        let service = SMAppService.daemon(plistName: plistName)
        switch service.status {
        case .notRegistered:
            return .notRegistered
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        @unknown default:
            return .notFound
        }
    }

    public func register() throws {
        let service = SMAppService.daemon(plistName: plistName)
        try service.register()
    }

    public func unregister() async throws {
        let service = SMAppService.daemon(plistName: plistName)
        do {
            try await service.unregister()
        } catch {
            let nsError = error as NSError
            if isServiceManagementError(nsError, code: kSMErrorJobNotFound) {
                Log.runtime.info(
                    "SMAppService.unregister() job not found (already unregistered): domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
                )
                return
            }
            throw error
        }
    }

    public func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Live XPC client bridging `Runtime.HelperClient` to `Helper.HelperXPCProtocol`.
///
/// Supports both production privileged Mach service connections and anonymous
/// `NSXPCListenerEndpoint` connections for isolated in-process tests.
public actor LiveHelperClient: HelperClient {
    private enum ConnectionTarget {
        case machService(String)
        case endpoint(NSXPCListenerEndpoint)
    }

    /// Invalidates its owned `NSXPCConnection` deterministically when dropped by ARC.
    private final class ConnectionHandle {
        let connection: NSXPCConnection

        init(_ connection: NSXPCConnection) {
            self.connection = connection
        }

        func invalidate() {
            connection.interruptionHandler = nil
            connection.invalidationHandler = nil
            connection.invalidate()
        }

        deinit {
            connection.interruptionHandler = nil
            connection.invalidationHandler = nil
            connection.invalidate()
        }
    }

    private struct ConnectionState {
        var activeConnection: ConnectionHandle?
        var generation: UInt64 = 0
        var pendingInvalidators: [UUID: @Sendable () -> Void] = [:]
        var unregisteringCount = 0
    }

    private let target: ConnectionTarget
    private let daemonManager: any DaemonServiceManaging
    private let requestTimeout: Duration
    private let pingTimeout: Duration
    private let codeSigningRequirement: String?
    private let serviceManagementQueue: DispatchQueue
    private nonisolated let connectionState = OSAllocatedUnfairLock(uncheckedState: ConnectionState())

    /// Production initializer targeting the privileged LaunchDaemon Mach service.
    public init(
        machServiceName: String = HelperIdentity.machServiceName,
        daemonManager: any DaemonServiceManaging = SMAppServiceDaemonManager(),
        requestTimeout: Duration = .seconds(15),
        pingTimeout: Duration = .milliseconds(800),
        codeSigningRequirement: String? = LiveHelperClient.resolveCodeSigningRequirement()
    ) {
        self.target = .machService(machServiceName)
        self.daemonManager = daemonManager
        self.requestTimeout = requestTimeout
        self.pingTimeout = pingTimeout
        self.codeSigningRequirement = codeSigningRequirement
        self.serviceManagementQueue = DispatchQueue(
            label: "io.github.jojojotarou.mew.service-management",
            qos: .userInitiated
        )
    }

    /// Test initializer targeting an anonymous `NSXPCListener.anonymous().endpoint`.
    public init(
        endpoint: NSXPCListenerEndpoint,
        daemonManager: any DaemonServiceManaging,
        requestTimeout: Duration = .seconds(15),
        pingTimeout: Duration = .milliseconds(800)
    ) {
        self.target = .endpoint(endpoint)
        self.daemonManager = daemonManager
        self.requestTimeout = requestTimeout
        self.pingTimeout = pingTimeout
        self.codeSigningRequirement = nil
        self.serviceManagementQueue = DispatchQueue(
            label: "io.github.jojojotarou.mew.service-management",
            qos: .userInitiated
        )
    }

    /// Derives a client-side `NSXPCConnection.setCodeSigningRequirement` string for the bundled
    /// `network-helper` executable inside `appBundleURL`:
    /// - Team-signed bundles: `anchor apple generic` + helper signing identifier + leaf Team ID.
    /// - Ad-hoc bundles: helper signing identifier + exact bundled helper CDHash.
    /// Returns `nil` when not running from an `.app` bundle or when signing metadata is unavailable.
    public static func resolveCodeSigningRequirement(
        forAppBundleURL appBundleURL: URL = Bundle.main.bundleURL,
        helperIdentifier: String = HelperIdentity.machServiceName
    ) -> String? {
        guard appBundleURL.pathExtension == "app" else { return nil }
        let helperURL = appBundleURL.appendingPathComponent(HelperIdentity.helperRelativePath, isDirectory: false)
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(helperURL as CFURL, [], &staticCode) == errSecSuccess,
            let staticCode
        else {
            return nil
        }
        var infoRef: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoRef) == errSecSuccess,
            let info = infoRef as? [String: Any]
        else {
            return nil
        }

        if let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String,
            !teamID.isEmpty,
            teamID.utf8.allSatisfy({ byte in
                (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
            })
        {
            var anchorReq: SecRequirement?
            if SecRequirementCreateWithString("anchor apple generic" as CFString, [], &anchorReq) == errSecSuccess,
                let anchorReq,
                SecStaticCodeCheckValidity(staticCode, [], anchorReq) == errSecSuccess
            {
                return
                    "anchor apple generic and identifier \"\(helperIdentifier)\" and certificate leaf[subject.OU] = \"\(teamID)\""
            }
        }

        if let cdhash = info[kSecCodeInfoUnique as String] as? Data, !cdhash.isEmpty {
            let hex = cdhash.map { String(format: "%02x", $0) }.joined()
            return "identifier \"\(helperIdentifier)\" and cdhash H\"\(hex)\""
        }
        return nil
    }

    public func registrationStatus() async -> HelperRegistrationStatus {
        let manager = daemonManager
        return await runOnServiceManagementQueue {
            manager.status
        }
    }

    public func register() async throws(HelperClientError) {
        let manager = daemonManager
        let (preStatus, registerError, postStatus) = await runOnServiceManagementQueue {
            () -> (HelperRegistrationStatus, (any Error)?, HelperRegistrationStatus) in
            let before = manager.status
            Log.runtime.info(
                "SMAppService.register() starting (status=\(String(describing: before), privacy: .public))"
            )
            do {
                try manager.register()
                let after = manager.status
                Log.runtime.info(
                    "SMAppService.register() finished (before=\(String(describing: before), privacy: .public), after=\(String(describing: after), privacy: .public))"
                )
                return (before, nil, after)
            } catch {
                let after = manager.status
                return (before, error, after)
            }
        }

        guard let registerError else { return }
        if let helperError = registerError as? HelperClientError {
            throw helperError
        }
        let nsError = registerError as NSError
        Log.runtime.warning(
            "SMAppService.register() failed (before=\(String(describing: preStatus), privacy: .public), after=\(String(describing: postStatus), privacy: .public)): domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) description=\(nsError.localizedDescription, privacy: .public)"
        )
        if Self.isApprovalRequiredError(nsError, preStatus: preStatus, postStatus: postStatus) {
            throw .notApproved
        }
        throw .unavailable
    }

    private static func isApprovalRequiredError(
        _ nsError: NSError,
        preStatus: HelperRegistrationStatus,
        postStatus: HelperRegistrationStatus
    ) -> Bool {
        guard postStatus == .requiresApproval else { return false }
        if preStatus != .requiresApproval {
            // `register()` itself transitioned status into `.requiresApproval`.
            return true
        }
        if isServiceManagementError(nsError, code: kSMErrorLaunchDeniedByUser)
            || isServiceManagementError(nsError, code: Int(EPERM))
            || isServiceManagementError(nsError, code: kSMErrorAlreadyRegistered)
        {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EPERM) {
            return true
        }
        return false
    }

    public func unregister() async throws(HelperClientError) {
        beginUnregisteringAndInvalidate()
        defer { finishUnregistering() }
        let manager = daemonManager
        let beforeStatus = await runOnServiceManagementQueue { manager.status }
        Log.runtime.info(
            "SMAppService.unregister() starting (status=\(String(describing: beforeStatus), privacy: .public))"
        )
        do {
            try await daemonManager.unregister()
            let afterStatus = await runOnServiceManagementQueue { manager.status }
            Log.runtime.info(
                "SMAppService.unregister() finished (before=\(String(describing: beforeStatus), privacy: .public), after=\(String(describing: afterStatus), privacy: .public))"
            )
        } catch let error as HelperClientError {
            throw error
        } catch {
            let nsError = error as NSError
            if isServiceManagementError(nsError, code: kSMErrorJobNotFound) {
                Log.runtime.info(
                    "SMAppService.unregister() job not found (before=\(String(describing: beforeStatus), privacy: .public)): domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) description=\(nsError.localizedDescription, privacy: .private)"
                )
                return
            }
            Log.runtime.warning(
                "SMAppService.unregister() failed (before=\(String(describing: beforeStatus), privacy: .public)): domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) description=\(nsError.localizedDescription, privacy: .public)"
            )
            throw .unavailable
        }
    }

    public func ping() async throws(HelperClientError) -> HelperPingInfo {
        let replyData = try await performXPC(timeout: pingTimeout) { proxy, reply in
            proxy.ping(reply: reply)
        }
        let payload: PingReply = try decodeReply(PingReply.self, from: replyData)
        return HelperPingInfo(
            protocolVersion: payload.protocolVersion,
            helperPID: payload.helperPID,
            bundleIdentifier: payload.bundleIdentifier,
            hostAppBundlePath: payload.hostAppBundlePath
        )
    }

    public func startCore(
        binaryPath: String,
        binarySHA256: String,
        configData: Data,
        ports: CorePorts,
        secret: String
    ) async throws(HelperClientError) -> HelperStartCoreInfo {
        let request = StartCoreRequest(
            coreBinaryPath: binaryPath,
            coreBinarySHA256: binarySHA256,
            configData: configData,
            mixedPort: Int(ports.mixed),
            controllerPort: Int(ports.controller),
            controllerSecret: secret
        )
        let encodedRequest: Data
        do {
            encodedRequest = try HelperWireCodec.encode(
                request,
                maxBytes: HelperWireCodec.maxStartCoreMessageBytes
            )
        } catch {
            throw .invalidResponse("Failed to encode startCore request: \(error)")
        }

        let replyData = try await performXPC { proxy, reply in
            proxy.startCore(requestData: encodedRequest, reply: reply)
        }
        let payload: StartCoreReply = try decodeReply(StartCoreReply.self, from: replyData)
        return HelperStartCoreInfo(pid: payload.pid, forwardingMarkerPath: payload.forwardingMarkerPath)
    }

    public func stopCore() async throws(HelperClientError) {
        let replyData = try await performXPC { proxy, reply in
            proxy.stopCore(reply: reply)
        }
        let _: HelperAck = try decodeReply(HelperAck.self, from: replyData)
    }

    public func setSystemProxy(
        host: String,
        mixedPort: UInt16,
        bypassDomains: [String]
    ) async throws(HelperClientError) {
        let request = SetSystemProxyRequest(
            host: host,
            mixedPort: Int(mixedPort),
            bypassDomains: bypassDomains
        )
        let encodedRequest: Data
        do {
            encodedRequest = try HelperWireCodec.encode(
                request,
                maxBytes: HelperWireCodec.maxControlMessageBytes
            )
        } catch {
            throw .invalidResponse("Failed to encode setSystemProxy request: \(error)")
        }
        let replyData = try await performXPC { proxy, reply in
            proxy.setSystemProxy(requestData: encodedRequest, reply: reply)
        }
        let _: HelperAck = try decodeReply(HelperAck.self, from: replyData)
    }

    public func restoreSystemProxy() async throws(HelperClientError) {
        let replyData = try await performXPC { proxy, reply in
            proxy.restoreSystemProxy(reply: reply)
        }
        let _: HelperAck = try decodeReply(HelperAck.self, from: replyData)
    }

    public func publishDNS(serverAddresses: [String]) async throws(HelperClientError) {
        let request = PublishDNSRequest(serverAddresses: serverAddresses)
        let encodedRequest: Data
        do {
            encodedRequest = try HelperWireCodec.encode(
                request,
                maxBytes: HelperWireCodec.maxControlMessageBytes
            )
        } catch {
            throw .invalidResponse("Failed to encode publishDNS request: \(error)")
        }
        let replyData = try await performXPC { proxy, reply in
            proxy.publishDNS(requestData: encodedRequest, reply: reply)
        }
        let _: HelperAck = try decodeReply(HelperAck.self, from: replyData)
    }

    public func clearDNS() async throws(HelperClientError) {
        let replyData = try await performXPC { proxy, reply in
            proxy.clearDNS(reply: reply)
        }
        let _: HelperAck = try decodeReply(HelperAck.self, from: replyData)
    }

    public func openLoginItemsSettings() async {
        let manager = daemonManager
        await runOnServiceManagementQueue {
            manager.openSystemSettingsLoginItems()
        }
    }

    private func runOnServiceManagementQueue<T: Sendable>(
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        let queue = serviceManagementQueue
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }

    /// Explicitly invalidates the active XPC connection and cancels any in-flight RPCs.
    public func invalidate() {
        let (dropped, invalidators) = connectionState.withLockUnchecked {
            state -> (ConnectionHandle?, [@Sendable () -> Void]) in
            state.generation &+= 1
            let connection = state.activeConnection
            state.activeConnection = nil
            let pending = Array(state.pendingInvalidators.values)
            state.pendingInvalidators.removeAll()
            return (connection, pending)
        }
        for notify in invalidators {
            notify()
        }
        dropped?.invalidate()
    }

    private func beginUnregisteringAndInvalidate() {
        let (dropped, invalidators) = connectionState.withLockUnchecked {
            state -> (ConnectionHandle?, [@Sendable () -> Void]) in
            state.unregisteringCount += 1
            state.generation &+= 1
            let connection = state.activeConnection
            state.activeConnection = nil
            let pending = Array(state.pendingInvalidators.values)
            state.pendingInvalidators.removeAll()
            return (connection, pending)
        }
        for notify in invalidators {
            notify()
        }
        dropped?.invalidate()
    }

    private func finishUnregistering() {
        connectionState.withLock { state in
            state.unregisteringCount = max(0, state.unregisteringCount - 1)
        }
    }

    // MARK: - XPC Transport

    private func getOrCreateConnection() -> (connection: NSXPCConnection, generation: UInt64)? {
        connectionState.withLockUnchecked { state -> (NSXPCConnection, UInt64)? in
            guard state.unregisteringCount == 0 else { return nil }
            if let existing = state.activeConnection {
                return (existing.connection, state.generation)
            }
            let connection: NSXPCConnection
            switch target {
            case .machService(let name):
                let machConnection = NSXPCConnection(machServiceName: name, options: .privileged)
                if let codeSigningRequirement {
                    machConnection.setCodeSigningRequirement(codeSigningRequirement)
                }
                connection = machConnection
            case .endpoint(let endpoint):
                connection = NSXPCConnection(listenerEndpoint: endpoint)
            }
            state.generation &+= 1
            let generation = state.generation
            connection.remoteObjectInterface = HelperXPCInterface.make()
            connection.interruptionHandler = { [weak self] in
                self?.handleConnectionDrop(generation: generation)
            }
            connection.invalidationHandler = { [weak self] in
                self?.handleConnectionDrop(generation: generation)
            }
            connection.resume()
            state.activeConnection = ConnectionHandle(connection)
            return (connection, generation)
        }
    }

    private nonisolated func handleConnectionDrop(generation: UInt64) {
        let (dropped, invalidators) = connectionState.withLockUnchecked {
            state -> (ConnectionHandle?, [@Sendable () -> Void]) in
            guard state.generation == generation else { return (nil, []) }
            let connection = state.activeConnection
            state.activeConnection = nil
            let pending = Array(state.pendingInvalidators.values)
            state.pendingInvalidators.removeAll()
            return (connection, pending)
        }
        dropped?.invalidate()
        for notify in invalidators {
            notify()
        }
    }

    private nonisolated func registerPendingCall(
        id: UUID,
        generation: UInt64,
        cancel: @escaping @Sendable () -> Void
    ) -> Bool {
        connectionState.withLock { state -> Bool in
            guard state.generation == generation, state.activeConnection != nil else {
                return false
            }
            state.pendingInvalidators[id] = cancel
            return true
        }
    }

    private nonisolated func clearPendingCall(id: UUID) {
        connectionState.withLock { state in
            _ = state.pendingInvalidators.removeValue(forKey: id)
        }
    }

    private func performXPC(
        timeout: Duration? = nil,
        invoke: @escaping @Sendable (any HelperXPCProtocol, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws(HelperClientError) -> Data {
        guard !Task.isCancelled else {
            throw .connectionInterrupted
        }
        guard let (connection, generation) = getOrCreateConnection() else {
            throw .connectionInterrupted
        }
        let callID = UUID()
        let effectiveTimeout = timeout ?? requestTimeout

        struct CallState {
            var continuation: CheckedContinuation<Result<Data, HelperClientError>, Never>?
            var timeoutTimer: (any DispatchSourceTimer)?
            var isFinished = false
        }
        let callState = OSAllocatedUnfairLock(uncheckedState: CallState())

        let finish: @Sendable (Result<Data, HelperClientError>, Bool) -> Void = {
            [weak self] outcome, dropConnection in
            let (pending, timer, didFinish) = callState.withLockUnchecked {
                state -> (
                    CheckedContinuation<Result<Data, HelperClientError>, Never>?,
                    (any DispatchSourceTimer)?,
                    Bool
                ) in
                guard !state.isFinished else { return (nil, nil, false) }
                state.isFinished = true
                let cont = state.continuation
                state.continuation = nil
                let existingTimer = state.timeoutTimer
                state.timeoutTimer = nil
                return (cont, existingTimer, true)
            }
            guard didFinish else { return }
            timer?.cancel()
            self?.clearPendingCall(id: callID)
            if dropConnection {
                self?.handleConnectionDrop(generation: generation)
            }
            pending?.resume(returning: outcome)
        }

        let result: Result<Data, HelperClientError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let alreadyFinished = callState.withLockUnchecked { state -> Bool in
                    if state.isFinished {
                        return true
                    }
                    state.continuation = continuation
                    return false
                }
                if alreadyFinished {
                    continuation.resume(returning: .failure(.connectionInterrupted))
                    return
                }

                guard
                    registerPendingCall(
                        id: callID, generation: generation,
                        cancel: {
                            finish(.failure(.connectionInterrupted), false)
                        })
                else {
                    finish(.failure(.connectionInterrupted), false)
                    return
                }

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
                timer.schedule(deadline: .now() + .nanoseconds(Self.dispatchNanoseconds(from: effectiveTimeout)))
                timer.setEventHandler {
                    finish(.failure(.connectionInterrupted), true)
                }
                timer.resume()
                let shouldCancelTimer = callState.withLockUnchecked { state -> Bool in
                    if state.isFinished {
                        return true
                    }
                    state.timeoutTimer = timer
                    return false
                }
                if shouldCancelTimer {
                    timer.cancel()
                    return
                }

                guard
                    let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                        Log.runtime.warning("Helper XPC error: \(error, privacy: .public)")
                        finish(.failure(.connectionInterrupted), true)
                    }) as? any HelperXPCProtocol
                else {
                    finish(.failure(.unavailable), false)
                    return
                }

                invoke(proxy) { data in
                    finish(.success(data), false)
                }
            }
        } onCancel: {
            finish(.failure(.connectionInterrupted), true)
        }

        return try result.get()
    }

    private func decodeReply<Payload: Codable & Sendable & Equatable>(
        _ payloadType: Payload.Type,
        from data: Data
    ) throws(HelperClientError) -> Payload {
        let response: HelperResponse<Payload>
        do {
            response = try HelperWireCodec.decode(HelperResponse<Payload>.self, from: data)
        } catch {
            throw .invalidResponse("Failed to decode helper response: \(error)")
        }
        if let remoteError = response.error {
            throw .remoteError(code: remoteError.code.rawValue, message: remoteError.message)
        }
        guard let payload = response.payload else {
            throw .invalidResponse("Helper response contained neither payload nor error")
        }
        return payload
    }

    private static func dispatchNanoseconds(from duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        guard seconds >= 0 else { return 0 }
        let secNanos = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
        guard !secNanos.overflow else { return Int.max }
        let subNanos = UInt64(max(0, attoseconds) / 1_000_000_000)
        let total = secNanos.partialValue.addingReportingOverflow(subNanos)
        guard !total.overflow else { return Int.max }
        return Int(min(total.partialValue, UInt64(Int.max)))
    }
}
