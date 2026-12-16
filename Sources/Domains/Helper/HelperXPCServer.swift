import Darwin
import Foundation
import os

/// Pluggable root-command execution surface for `HelperXPCServer`.
/// M3-03/M3-04/M3-05 swap in real core, SCPreferences, and DNS executors without touching XPC transport.
///
/// Security requirement for M3-03 (`startCore`): implementations MUST open `resolvedBinaryPath`
/// with `O_NOFOLLOW`, verify its SHA-256 against `request.coreBinarySHA256` on the opened file
/// descriptor, and verify ownership/code-signature before spawning the root process.
public protocol HelperCommandHandler: Sendable {
    func startCore(_ request: StartCoreRequest, resolvedBinaryPath: String) async -> HelperResponse<StartCoreReply>
    func stopCore() async -> HelperResponse<HelperAck>
    func setSystemProxy(_ request: SetSystemProxyRequest) async -> HelperResponse<HelperAck>
    func restoreSystemProxy() async -> HelperResponse<HelperAck>
    func publishDNS(_ request: PublishDNSRequest) async -> HelperResponse<HelperAck>
    func clearDNS() async -> HelperResponse<HelperAck>
}

/// Default handler returning `.notImplemented` for privileged operations not yet wired in.
public struct UnimplementedCommandHandler: HelperCommandHandler {
    public init() {}

    public func startCore(
        _ request: StartCoreRequest,
        resolvedBinaryPath: String
    ) async -> HelperResponse<StartCoreReply> {
        .failure(code: .notImplemented, message: "startCore is not implemented")
    }

    public func stopCore() async -> HelperResponse<HelperAck> {
        .failure(code: .notImplemented, message: "stopCore is not implemented")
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
}

/// XPC listener wrapper enforcing caller authorization and input validation before dispatching commands.
public final class HelperXPCServer {
    private enum LifecycleState {
        case idle
        case running
        case invalidated
    }

    private let listener: NSXPCListener
    private let delegate: ListenerDelegate
    private let state = OSAllocatedUnfairLock(initialState: LifecycleState.idle)

    public var endpoint: NSXPCListenerEndpoint {
        listener.endpoint
    }

    public var hasActiveConnections: Bool {
        delegate.hasActiveConnections
    }

    public func connectionEpoch() -> UInt64 {
        delegate.connectionEpoch()
    }

    public init(
        machServiceName: String,
        authorizer: any ConnectionAuthorizing,
        handler: any HelperCommandHandler = UnimplementedCommandHandler(),
        hostAppBundlePath: String? = nil,
        resolveBinarySymlinks: Bool = true,
        onConnectionAccepted: (@Sendable () -> Void)? = nil,
        onConnectionInvalidated: (@Sendable (@escaping @Sendable () -> Bool) async -> Void)? = nil
    ) {
        self.listener = NSXPCListener(machServiceName: machServiceName)
        self.delegate = ListenerDelegate(
            authorizer: authorizer,
            handler: handler,
            hostAppBundlePath: hostAppBundlePath,
            resolveBinarySymlinks: resolveBinarySymlinks,
            onConnectionAccepted: onConnectionAccepted,
            onConnectionInvalidated: onConnectionInvalidated
        )
        self.listener.delegate = self.delegate
    }

    public init(
        listener: NSXPCListener = .anonymous(),
        authorizer: any ConnectionAuthorizing,
        handler: any HelperCommandHandler = UnimplementedCommandHandler(),
        hostAppBundlePath: String? = nil,
        resolveBinarySymlinks: Bool = true,
        onConnectionAccepted: (@Sendable () -> Void)? = nil,
        onConnectionInvalidated: (@Sendable (@escaping @Sendable () -> Bool) async -> Void)? = nil
    ) {
        self.listener = listener
        self.delegate = ListenerDelegate(
            authorizer: authorizer,
            handler: handler,
            hostAppBundlePath: hostAppBundlePath,
            resolveBinarySymlinks: resolveBinarySymlinks,
            onConnectionAccepted: onConnectionAccepted,
            onConnectionInvalidated: onConnectionInvalidated
        )
        self.listener.delegate = self.delegate
    }

    public func resume() {
        let shouldResume = state.withLock { current -> Bool in
            guard current == .idle else { return false }
            current = .running
            return true
        }
        if shouldResume {
            listener.resume()
        }
    }

    public func invalidate() {
        let shouldInvalidate = state.withLock { current -> Bool in
            guard current != .invalidated else { return false }
            current = .invalidated
            return true
        }
        if shouldInvalidate {
            listener.invalidate()
            delegate.invalidateAllConnections()
        }
    }
}

private final class ListenerDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    private struct TrackedConnection {
        let connection: NSXPCConnection
        let isActive: OSAllocatedUnfairLock<Bool>
    }

    private struct ConnectionState {
        var activeCount = 0
        var epoch: UInt64 = 0
        var activeConnections: [UUID: TrackedConnection] = [:]
    }

    let authorizer: any ConnectionAuthorizing
    let handler: any HelperCommandHandler
    let hostAppBundlePath: String?
    let resolveBinarySymlinks: Bool
    let onConnectionAccepted: (@Sendable () -> Void)?
    let onConnectionInvalidated: (@Sendable (@escaping @Sendable () -> Bool) async -> Void)?
    private let commandSerializer = CommandSerializer()
    // `NSXPCConnection` is not `Sendable`; every access to `ConnectionState` is serialized by this lock.
    private let connectionState = OSAllocatedUnfairLock<ConnectionState>(uncheckedState: ConnectionState())

    init(
        authorizer: any ConnectionAuthorizing,
        handler: any HelperCommandHandler,
        hostAppBundlePath: String?,
        resolveBinarySymlinks: Bool,
        onConnectionAccepted: (@Sendable () -> Void)?,
        onConnectionInvalidated: (@Sendable (@escaping @Sendable () -> Bool) async -> Void)?
    ) {
        self.authorizer = authorizer
        self.handler = handler
        self.hostAppBundlePath = hostAppBundlePath
        self.resolveBinarySymlinks = resolveBinarySymlinks
        self.onConnectionAccepted = onConnectionAccepted
        self.onConnectionInvalidated = onConnectionInvalidated
    }

    var hasActiveConnections: Bool {
        connectionState.withLockUnchecked { $0.activeCount > 0 }
    }

    func connectionEpoch() -> UInt64 {
        connectionState.withLockUnchecked { $0.epoch }
    }

    func invalidateAllConnections() {
        let tracked = connectionState.withLockUnchecked { state -> [TrackedConnection] in
            let active = Array(state.activeConnections.values)
            state.activeConnections.removeAll()
            return active
        }
        for entry in tracked {
            entry.isActive.withLock { $0 = false }
            entry.connection.invalidate()
        }
    }

    func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        switch authorizer.authorize(newConnection) {
        case .success:
            let connectionID = UUID()
            let isActive = OSAllocatedUnfairLock(initialState: true)
            connectionState.withLockUnchecked { state in
                state.activeCount += 1
                state.epoch &+= 1
                state.activeConnections[connectionID] = TrackedConnection(
                    connection: newConnection,
                    isActive: isActive
                )
            }
            onConnectionAccepted?()
            newConnection.exportedInterface = HelperXPCInterface.make()
            newConnection.exportedObject = ExportedHandler(
                handler: handler,
                hostAppBundlePath: hostAppBundlePath,
                resolveBinarySymlinks: resolveBinarySymlinks,
                serializer: commandSerializer,
                isConnectionActive: { isActive.withLock { $0 } }
            )
            let onInvalidated = onConnectionInvalidated
            let serializer = commandSerializer
            let stateLock = connectionState
            let invalidatedOnce = OSAllocatedUnfairLock(initialState: false)
            newConnection.interruptionHandler = {
                isActive.withLock { $0 = false }
                Log.helper.notice("XPC connection interrupted")
            }
            newConnection.invalidationHandler = {
                isActive.withLock { $0 = false }
                let shouldProcess = invalidatedOnce.withLock { already -> Bool in
                    guard !already else { return false }
                    already = true
                    return true
                }
                guard shouldProcess else { return }
                let (remaining, invalidatedEpoch, shouldStartDrain) = stateLock.withLockUnchecked {
                    state -> (Int, UInt64, Bool) in
                    state.activeConnections.removeValue(forKey: connectionID)
                    state.activeCount = max(0, state.activeCount - 1)
                    state.epoch &+= 1
                    let currentRemaining = state.activeCount
                    let currentEpoch = state.epoch
                    var startDrain = false
                    if currentRemaining == 0, let onInvalidated {
                        let shouldContinue: @Sendable () -> Bool = {
                            stateLock.withLockUnchecked { $0.activeCount == 0 && $0.epoch == currentEpoch }
                        }
                        startDrain = serializer.enqueueReturningShouldStart {
                            guard shouldContinue() else { return }
                            await onInvalidated(shouldContinue)
                        }
                    }
                    return (currentRemaining, currentEpoch, startDrain)
                }
                if shouldStartDrain {
                    serializer.startDrain()
                }
                Log.helper.notice(
                    "XPC connection invalidated (remaining active: \(remaining, privacy: .public), epoch: \(invalidatedEpoch, privacy: .public))"
                )
            }
            newConnection.resume()
            return true
        case .failure(let rejection):
            Log.helper.warning(
                "Rejected XPC connection: \(String(describing: rejection), privacy: .public)"
            )
            newConnection.invalidate()
            return false
        }
    }
}

/// Shared lock-backed FIFO command queue serializing all privileged XPC commands across connections.
private final class CommandSerializer: Sendable {
    private struct State {
        var isRunning = false
        var queue: [@Sendable () async -> Void] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        if enqueueReturningShouldStart(operation) {
            startDrain()
        }
    }

    func enqueueReturningShouldStart(_ operation: @escaping @Sendable () async -> Void) -> Bool {
        state.withLock { current -> Bool in
            current.queue.append(operation)
            guard !current.isRunning else { return false }
            current.isRunning = true
            return true
        }
    }

    func startDrain() {
        Task {
            await self.drain()
        }
    }

    private func drain() async {
        while true {
            let next = state.withLock { current -> (@Sendable () async -> Void)? in
                if current.queue.isEmpty {
                    current.isRunning = false
                    return nil
                }
                return current.queue.removeFirst()
            }
            guard let next else { return }
            await next()
        }
    }
}

private final class ExportedHandler: NSObject, HelperXPCProtocol, Sendable {
    let handler: any HelperCommandHandler
    let hostAppBundlePath: String?
    let resolveBinarySymlinks: Bool
    let serializer: CommandSerializer
    let isConnectionActive: @Sendable () -> Bool

    init(
        handler: any HelperCommandHandler,
        hostAppBundlePath: String?,
        resolveBinarySymlinks: Bool,
        serializer: CommandSerializer,
        isConnectionActive: @escaping @Sendable () -> Bool
    ) {
        self.handler = handler
        self.hostAppBundlePath = hostAppBundlePath
        self.resolveBinarySymlinks = resolveBinarySymlinks
        self.serializer = serializer
        self.isConnectionActive = isConnectionActive
    }

    func ping(reply: @escaping @Sendable (Data) -> Void) {
        let pingReply = PingReply(
            protocolVersion: HelperIdentity.protocolVersion,
            helperPID: getpid(),
            bundleIdentifier: HelperIdentity.appBundleIdentifier,
            hostAppBundlePath: hostAppBundlePath
        )
        reply(HelperWireCodec.encodeResponse(.ok(pingReply)))
    }

    func startCore(requestData: Data, reply: @escaping @Sendable (Data) -> Void) {
        let request: StartCoreRequest
        do {
            request = try HelperWireCodec.decode(
                StartCoreRequest.self,
                from: requestData,
                maxBytes: HelperWireCodec.maxStartCoreMessageBytes
            )
        } catch {
            let response = HelperResponse<StartCoreReply>.failure(
                code: .invalidRequest,
                message: "Invalid startCore wire payload: \(error)"
            )
            reply(HelperWireCodec.encodeResponse(response))
            return
        }

        let resolvedBinaryPath: String
        switch HelperValidator.validateStartCoreRequest(
            request,
            expectedAppBundlePath: hostAppBundlePath,
            resolveSymlinks: resolveBinarySymlinks
        ) {
        case .success(let path):
            resolvedBinaryPath = path
        case .failure(let error):
            let response = HelperResponse<StartCoreReply>.failure(
                code: .invalidRequest,
                message: "Invalid startCore request: \(error)"
            )
            reply(HelperWireCodec.encodeResponse(response))
            return
        }

        let handler = self.handler
        let isConnectionActive = self.isConnectionActive
        serializer.enqueue {
            guard isConnectionActive() else {
                let response = HelperResponse<StartCoreReply>.failure(
                    code: .unauthorized,
                    message: "XPC connection invalidated"
                )
                reply(HelperWireCodec.encodeResponse(response))
                return
            }
            let response = await handler.startCore(request, resolvedBinaryPath: resolvedBinaryPath)
            reply(HelperWireCodec.encodeResponse(response))
        }
    }

    func stopCore(reply: @escaping @Sendable (Data) -> Void) {
        let handler = self.handler
        serializer.enqueue {
            let response = await handler.stopCore()
            reply(HelperWireCodec.encodeResponse(response))
        }
    }

    func setSystemProxy(requestData: Data, reply: @escaping @Sendable (Data) -> Void) {
        let request: SetSystemProxyRequest
        do {
            request = try HelperWireCodec.decode(
                SetSystemProxyRequest.self,
                from: requestData,
                maxBytes: HelperWireCodec.maxControlMessageBytes
            )
        } catch {
            let response = HelperResponse<HelperAck>.failure(
                code: .invalidRequest,
                message: "Invalid setSystemProxy wire payload: \(error)"
            )
            reply(HelperWireCodec.encodeResponse(response))
            return
        }

        if case .failure(let error) = HelperValidator.validateSetSystemProxyRequest(request) {
            let response = HelperResponse<HelperAck>.failure(
                code: .invalidRequest,
                message: "Invalid setSystemProxy request: \(error)"
            )
            reply(HelperWireCodec.encodeResponse(response))
            return
        }

        let handler = self.handler
        let isConnectionActive = self.isConnectionActive
        serializer.enqueue {
            guard isConnectionActive() else {
                let response = HelperResponse<HelperAck>.failure(
                    code: .unauthorized,
                    message: "XPC connection invalidated"
                )
                reply(HelperWireCodec.encodeResponse(response))
                return
            }
            let response = await handler.setSystemProxy(request)
            reply(HelperWireCodec.encodeResponse(response))
        }
    }

    func restoreSystemProxy(reply: @escaping @Sendable (Data) -> Void) {
        let handler = self.handler
        serializer.enqueue {
            let response = await handler.restoreSystemProxy()
            reply(HelperWireCodec.encodeResponse(response))
        }
    }

    func publishDNS(requestData: Data, reply: @escaping @Sendable (Data) -> Void) {
        let request: PublishDNSRequest
        do {
            request = try HelperWireCodec.decode(
                PublishDNSRequest.self,
                from: requestData,
                maxBytes: HelperWireCodec.maxControlMessageBytes
            )
        } catch {
            let response = HelperResponse<HelperAck>.failure(
                code: .invalidRequest,
                message: "Invalid publishDNS wire payload: \(error)"
            )
            reply(HelperWireCodec.encodeResponse(response))
            return
        }

        if case .failure(let error) = HelperValidator.validatePublishDNSRequest(request) {
            let response = HelperResponse<HelperAck>.failure(
                code: .invalidRequest,
                message: "Invalid publishDNS request: \(error)"
            )
            reply(HelperWireCodec.encodeResponse(response))
            return
        }

        let handler = self.handler
        let isConnectionActive = self.isConnectionActive
        serializer.enqueue {
            guard isConnectionActive() else {
                let response = HelperResponse<HelperAck>.failure(
                    code: .unauthorized,
                    message: "XPC connection invalidated"
                )
                reply(HelperWireCodec.encodeResponse(response))
                return
            }
            let response = await handler.publishDNS(request)
            reply(HelperWireCodec.encodeResponse(response))
        }
    }

    func clearDNS(reply: @escaping @Sendable (Data) -> Void) {
        let handler = self.handler
        serializer.enqueue {
            let response = await handler.clearDNS()
            reply(HelperWireCodec.encodeResponse(response))
        }
    }
}
