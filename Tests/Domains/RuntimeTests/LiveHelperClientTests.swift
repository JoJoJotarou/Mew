import Foundation
import Helper
import Runtime
import RuntimeLive
import ServiceManagement
import Testing
import os

private final class StubDaemonManager: DaemonServiceManaging {
    private struct State: Sendable {
        var status: HelperRegistrationStatus
        var registerError: (any Error)?
        var unregisterError: (any Error)?
        var unregisterHook: (@Sendable () async -> Void)?
        var registerCalls = 0
        var unregisterCalls = 0
        var openLoginItemsCalls = 0
    }

    private let state: OSAllocatedUnfairLock<State>

    init(
        status: HelperRegistrationStatus,
        registerError: (any Error)? = nil,
        unregisterError: (any Error)? = nil,
        unregisterHook: (@Sendable () async -> Void)? = nil
    ) {
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                status: status,
                registerError: registerError,
                unregisterError: unregisterError,
                unregisterHook: unregisterHook
            )
        )
    }

    var status: HelperRegistrationStatus {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }

    var registerCalls: Int {
        state.withLock { $0.registerCalls }
    }

    var unregisterCalls: Int {
        state.withLock { $0.unregisterCalls }
    }

    var openLoginItemsCalls: Int {
        state.withLock { $0.openLoginItemsCalls }
    }

    func register() throws {
        let errorToThrow = state.withLock { current -> (any Error)? in
            current.registerCalls += 1
            return current.registerError
        }
        if let errorToThrow {
            throw errorToThrow
        }
        state.withLock { $0.status = .enabled }
    }

    func unregister() async throws {
        let (errorToThrow, hook) = state.withLock { current -> ((any Error)?, (@Sendable () async -> Void)?) in
            current.unregisterCalls += 1
            return (current.unregisterError, current.unregisterHook)
        }
        if let hook {
            await hook()
        }
        if let errorToThrow {
            throw errorToThrow
        }
        state.withLock { $0.status = .notRegistered }
    }

    func openSystemSettingsLoginItems() {
        state.withLock { $0.openLoginItemsCalls += 1 }
    }
}

private struct AllowAllAuthorizer: ConnectionAuthorizing {
    func authorize(_ connection: NSXPCConnection) -> Result<Void, CallerRejection> {
        .success(())
    }
}

private final class DisconnectSignal: Sendable {
    private struct State {
        var count = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var disconnectCount: Int {
        lock.withLock { $0.count }
    }

    func recordDisconnect() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.count += 1
            let current = state.waiters
            state.waiters.removeAll()
            return current
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    func waitForDisconnect() async {
        if lock.withLock({ $0.count > 0 }) { return }
        await withCheckedContinuation { continuation in
            let alreadyDisconnected = lock.withLock { state -> Bool in
                if state.count > 0 { return true }
                state.waiters.append(continuation)
                return false
            }
            if alreadyDisconnected {
                continuation.resume()
            }
        }
    }
}

private enum StubDaemonError: Error {
    case rejected
}

@Suite(.timeLimit(.minutes(1)))
struct LiveHelperClientTests {
    @Test func registerMapsRequiresApprovalAndAlreadyRegisteredCleanly() async throws {
        let listener = NSXPCListener.anonymous()
        defer { listener.invalidate() }

        // 1. kSMErrorAlreadyRegistered with status == .enabled succeeds so ping() can proceed.
        let alreadyEnabled = StubDaemonManager(
            status: .enabled,
            registerError: NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorAlreadyRegistered)
        )
        let clientAlreadyEnabled = LiveHelperClient(endpoint: listener.endpoint, daemonManager: alreadyEnabled)
        try await clientAlreadyEnabled.register()
        #expect(alreadyEnabled.registerCalls == 1)

        // 2. kSMErrorAlreadyRegistered (or any register error) when status == .requiresApproval throws .notApproved.
        let alreadyNeedsApproval = StubDaemonManager(
            status: .requiresApproval,
            registerError: NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorAlreadyRegistered)
        )
        let clientApproval = LiveHelperClient(endpoint: listener.endpoint, daemonManager: alreadyNeedsApproval)
        await #expect(throws: HelperClientError.notApproved) {
            try await clientApproval.register()
        }

        // 3. kSMErrorAlreadyRegistered with .notFound still throws .unavailable.
        let alreadyNotFound = StubDaemonManager(
            status: .notFound,
            registerError: NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorAlreadyRegistered)
        )
        let clientNotFound = LiveHelperClient(endpoint: listener.endpoint, daemonManager: alreadyNotFound)
        await #expect(throws: HelperClientError.unavailable) {
            try await clientNotFound.register()
        }

        // 4. Generic error with .requiresApproval throws .notApproved.
        let genericApproval = StubDaemonManager(
            status: .requiresApproval,
            registerError: StubDaemonError.rejected
        )
        let clientGenericApproval = LiveHelperClient(endpoint: listener.endpoint, daemonManager: genericApproval)
        await #expect(throws: HelperClientError.notApproved) {
            try await clientGenericApproval.register()
        }

        // 5. NSOSStatusErrorDomain kSMErrorAlreadyRegistered with status == .enabled succeeds.
        let osStatusAlreadyEnabled = StubDaemonManager(
            status: .enabled,
            registerError: NSError(domain: NSOSStatusErrorDomain, code: kSMErrorAlreadyRegistered)
        )
        let clientOSStatusAlready = LiveHelperClient(
            endpoint: listener.endpoint,
            daemonManager: osStatusAlreadyEnabled
        )
        try await clientOSStatusAlready.register()
        #expect(osStatusAlreadyEnabled.registerCalls == 1)

        // 6. Unrelated NSPOSIXErrorDomain with numeric code 12 (ENOMEM == kSMErrorAlreadyRegistered) must NOT match.
        let posixError = StubDaemonManager(
            status: .enabled,
            registerError: NSError(domain: NSPOSIXErrorDomain, code: kSMErrorAlreadyRegistered)
        )
        let clientPosix = LiveHelperClient(endpoint: listener.endpoint, daemonManager: posixError)
        await #expect(throws: HelperClientError.unavailable) {
            try await clientPosix.register()
        }
    }

    @Test func unregisterInvalidatesCachedXPCConnectionAndHandlesJobNotFound() async throws {
        let disconnectSignal = DisconnectSignal()
        let server = HelperXPCServer(
            authorizer: AllowAllAuthorizer(),
            handler: UnimplementedCommandHandler(),
            hostAppBundlePath: "/Applications/Mew.app",
            onConnectionInvalidated: { _ in
                disconnectSignal.recordDisconnect()
            }
        )
        server.resume()
        defer { server.invalidate() }

        // 1. Successful unregister invalidates active XPC connection first and calls daemonManager.unregister().
        let daemon = StubDaemonManager(status: .enabled)
        let client = LiveHelperClient(
            endpoint: server.endpoint,
            daemonManager: daemon,
            requestTimeout: .seconds(5)
        )

        _ = try await client.ping()
        try await client.unregister()
        await disconnectSignal.waitForDisconnect()
        #expect(daemon.unregisterCalls == 1)
        #expect(await client.registrationStatus() == .notRegistered)
        #expect(disconnectSignal.disconnectCount >= 1)

        // 2. kSMErrorJobNotFound during unregister is treated as non-fatal.
        let notFoundUnregister = StubDaemonManager(
            status: .notFound,
            unregisterError: NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorJobNotFound)
        )
        let clientNotFound = LiveHelperClient(endpoint: server.endpoint, daemonManager: notFoundUnregister)
        try await clientNotFound.unregister()
        #expect(notFoundUnregister.unregisterCalls == 1)

        // 3. NSOSStatusErrorDomain kSMErrorJobNotFound during unregister is treated as non-fatal.
        let osStatusNotFound = StubDaemonManager(
            status: .notFound,
            unregisterError: NSError(domain: NSOSStatusErrorDomain, code: kSMErrorJobNotFound)
        )
        let clientOSStatusNotFound = LiveHelperClient(
            endpoint: server.endpoint,
            daemonManager: osStatusNotFound
        )
        try await clientOSStatusNotFound.unregister()
        #expect(osStatusNotFound.unregisterCalls == 1)

        // 4. Unrelated NSPOSIXErrorDomain with numeric code 6 (ENXIO == kSMErrorJobNotFound) must NOT be ignored.
        let posixNotFound = StubDaemonManager(
            status: .enabled,
            unregisterError: NSError(domain: NSPOSIXErrorDomain, code: kSMErrorJobNotFound)
        )
        let clientPosixNotFound = LiveHelperClient(endpoint: server.endpoint, daemonManager: posixNotFound)
        await #expect(throws: HelperClientError.unavailable) {
            try await clientPosixNotFound.unregister()
        }

        // 5. Unexpected unregister failure throws .unavailable.
        let failingUnregister = StubDaemonManager(
            status: .enabled,
            unregisterError: StubDaemonError.rejected
        )
        let clientFailing = LiveHelperClient(endpoint: server.endpoint, daemonManager: failingUnregister)
        await #expect(throws: HelperClientError.unavailable) {
            try await clientFailing.unregister()
        }
        #expect(failingUnregister.unregisterCalls == 1)
    }

    @Test func unregisterInvalidatesBeforeSuspendingAndRejectsConcurrentRPCs() async throws {
        let disconnectSignal = DisconnectSignal()
        let server = HelperXPCServer(
            authorizer: AllowAllAuthorizer(),
            handler: UnimplementedCommandHandler(),
            hostAppBundlePath: "/Applications/Mew.app",
            onConnectionInvalidated: { _ in
                disconnectSignal.recordDisconnect()
            }
        )
        server.resume()
        defer { server.invalidate() }

        struct UnregisterGateState {
            var entered = false
            var enteredWaiter: CheckedContinuation<Void, Never>?
            var release: CheckedContinuation<Void, Never>?
            var releasedEarly = false
        }
        let gateState = OSAllocatedUnfairLock(initialState: UnregisterGateState())
        let daemon = StubDaemonManager(
            status: .enabled,
            unregisterHook: {
                await withCheckedContinuation { continuation in
                    let (waiter, shouldResumeImmediately) = gateState.withLock {
                        state -> (CheckedContinuation<Void, Never>?, Bool) in
                        state.entered = true
                        let pendingWaiter = state.enteredWaiter
                        state.enteredWaiter = nil
                        if state.releasedEarly {
                            return (pendingWaiter, true)
                        }
                        state.release = continuation
                        return (pendingWaiter, false)
                    }
                    waiter?.resume()
                    if shouldResumeImmediately {
                        continuation.resume()
                    }
                }
            }
        )
        let client = LiveHelperClient(
            endpoint: server.endpoint,
            daemonManager: daemon,
            requestTimeout: .seconds(5)
        )

        // Establish a live XPC connection first.
        _ = try await client.ping()

        let unregisterTask = Task {
            try await client.unregister()
        }
        await withCheckedContinuation { continuation in
            let alreadyEntered = gateState.withLock { state -> Bool in
                if state.entered { return true }
                state.enteredWaiter = continuation
                return false
            }
            if alreadyEntered {
                continuation.resume()
            }
        }

        // Connection must already be invalidated BEFORE daemonManager.unregister() resumes.
        await disconnectSignal.waitForDisconnect()
        #expect(disconnectSignal.disconnectCount == 1)

        // Concurrent RPC while unregister is suspended must fail without creating a new connection.
        await #expect(throws: HelperClientError.connectionInterrupted) {
            _ = try await client.ping()
        }
        #expect(disconnectSignal.disconnectCount == 1)

        // Release unregister and confirm normal RPCs work again afterward.
        let releaseContinuation = gateState.withLock { state -> CheckedContinuation<Void, Never>? in
            state.releasedEarly = true
            let pending = state.release
            state.release = nil
            return pending
        }
        releaseContinuation?.resume()
        try await unregisterTask.value
        _ = try await client.ping()
    }
}
