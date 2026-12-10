import Foundation
import Helper
import Runtime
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
    private nonisolated let connectionState = OSAllocatedUnfairLock(uncheckedState: ConnectionState())

    /// Production initializer targeting the privileged LaunchDaemon Mach service.
    public init(
        machServiceName: String = HelperIdentity.machServiceName,
        daemonManager: any DaemonServiceManaging = SMAppServiceDaemonManager(),
        requestTimeout: Duration = .seconds(15)
    ) {
        self.target = .machService(machServiceName)
        self.daemonManager = daemonManager
        self.requestTimeout = requestTimeout
    }

    /// Test initializer targeting an anonymous `NSXPCListener.anonymous().endpoint`.
    public init(
        endpoint: NSXPCListenerEndpoint,
        daemonManager: any DaemonServiceManaging,
        requestTimeout: Duration = .seconds(15)
    ) {
        self.target = .endpoint(endpoint)
        self.daemonManager = daemonManager
        self.requestTimeout = requestTimeout
    }

    public func registrationStatus() async -> HelperRegistrationStatus {
        daemonManager.status
    }

    public func register() async throws(HelperClientError) {
        let preStatus = daemonManager.status
        Log.runtime.info("SMAppService.register() starting (status=\(String(describing: preStatus), privacy: .public))")
        do {
            try daemonManager.register()
            let postStatus = daemonManager.status
            Log.runtime.info(
                "SMAppService.register() finished (before=\(String(describing: preStatus), privacy: .public), after=\(String(describing: postStatus), privacy: .public))"
            )
        } catch let error as HelperClientError {
            throw error
        } catch {
            let nsError = error as NSError
            let postStatus = daemonManager.status
            Log.runtime.warning(
                "SMAppService.register() failed (before=\(String(describing: preStatus), privacy: .public), after=\(String(describing: postStatus), privacy: .public)): domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) description=\(nsError.localizedDescription, privacy: .private)"
            )
            if postStatus == .requiresApproval {
                throw .notApproved
            }
            if isServiceManagementError(nsError, code: kSMErrorAlreadyRegistered), postStatus == .enabled {
                Log.runtime.info(
                    "SMAppService.register() reported already registered with status=enabled; proceeding"
                )
                return
            }
            throw .unavailable
        }
    }

    public func unregister() async throws(HelperClientError) {
        beginUnregisteringAndInvalidate()
        defer { finishUnregistering() }
        let beforeStatus = daemonManager.status
        Log.runtime.info(
            "SMAppService.unregister() starting (status=\(String(describing: beforeStatus), privacy: .public))"
        )
        do {
            try await daemonManager.unregister()
            let afterStatus = daemonManager.status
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
                "SMAppService.unregister() failed (before=\(String(describing: beforeStatus), privacy: .public)): domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) description=\(nsError.localizedDescription, privacy: .private)"
            )
            throw .unavailable
        }
    }

    public func ping() async throws(HelperClientError) -> HelperPingInfo {
        let replyData = try await performXPC { proxy, reply in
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
        daemonManager.openSystemSettingsLoginItems()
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
            let connection: NSXPCConnection =
                switch target {
                case .machService(let name):
                    NSXPCConnection(machServiceName: name, options: .privileged)
                case .endpoint(let endpoint):
                    NSXPCConnection(listenerEndpoint: endpoint)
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
        for notify in invalidators {
            notify()
        }
        dropped?.invalidate()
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
        invoke: @escaping @Sendable (any HelperXPCProtocol, @escaping @Sendable (Data) -> Void) -> Void
    ) async throws(HelperClientError) -> Data {
        guard let (connection, generation) = getOrCreateConnection() else {
            throw .connectionInterrupted
        }
        let callID = UUID()
        let timeout = requestTimeout

        let result: Result<Data, HelperClientError> = await withCheckedContinuation { continuation in
            let slot = OSAllocatedUnfairLock<CheckedContinuation<Result<Data, HelperClientError>, Never>?>(
                initialState: continuation
            )
            let timeoutTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

            let finish: @Sendable (Result<Data, HelperClientError>) -> Void = { [weak self] outcome in
                let pending = slot.withLock { current -> CheckedContinuation<Result<Data, HelperClientError>, Never>? in
                    let value = current
                    current = nil
                    return value
                }
                guard let pending else { return }
                timeoutTask.withLock { task in
                    task?.cancel()
                    task = nil
                }
                self?.clearPendingCall(id: callID)
                pending.resume(returning: outcome)
            }

            guard
                registerPendingCall(
                    id: callID, generation: generation,
                    cancel: {
                        finish(.failure(.connectionInterrupted))
                    })
            else {
                finish(.failure(.connectionInterrupted))
                return
            }

            let timer = Task {
                do {
                    try await Task.sleep(for: timeout)
                    finish(.failure(.connectionInterrupted))
                } catch {
                    // Cancelled when reply arrived before timeout.
                }
            }
            let alreadyCompleted = slot.withLock { $0 == nil }
            if alreadyCompleted {
                timer.cancel()
            } else {
                timeoutTask.withLock { $0 = timer }
            }

            guard
                let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                    Log.runtime.warning("Helper XPC error: \(error, privacy: .public)")
                    finish(.failure(.connectionInterrupted))
                }) as? any HelperXPCProtocol
            else {
                finish(.failure(.unavailable))
                return
            }

            invoke(proxy) { data in
                finish(.success(data))
            }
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
}
