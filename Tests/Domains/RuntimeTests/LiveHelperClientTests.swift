import Dispatch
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
        var registerStatusAfterError: HelperRegistrationStatus?
        var unregisterError: (any Error)?
        var unregisterHook: (@Sendable () async -> Void)?
        var registerCalls = 0
        var unregisterCalls = 0
        var openLoginItemsCalls = 0
        var openLoginItemsRanOnMainThread = false
        var statusRanOnMainThread = false
        var registerRanOnMainThread = false
    }

    private let state: OSAllocatedUnfairLock<State>

    init(
        status: HelperRegistrationStatus,
        registerError: (any Error)? = nil,
        registerStatusAfterError: HelperRegistrationStatus? = nil,
        unregisterError: (any Error)? = nil,
        unregisterHook: (@Sendable () async -> Void)? = nil
    ) {
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                status: status,
                registerError: registerError,
                registerStatusAfterError: registerStatusAfterError,
                unregisterError: unregisterError,
                unregisterHook: unregisterHook
            )
        )
    }

    var status: HelperRegistrationStatus {
        get {
            let isMain = Thread.isMainThread
            return state.withLock { current in
                current.statusRanOnMainThread = current.statusRanOnMainThread || isMain
                return current.status
            }
        }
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

    var openLoginItemsRanOnMainThread: Bool {
        state.withLock { $0.openLoginItemsRanOnMainThread }
    }

    var statusRanOnMainThread: Bool {
        state.withLock { $0.statusRanOnMainThread }
    }

    var registerRanOnMainThread: Bool {
        state.withLock { $0.registerRanOnMainThread }
    }

    func register() throws {
        let isMain = Thread.isMainThread
        let errorToThrow = state.withLock { current -> (any Error)? in
            current.registerCalls += 1
            current.registerRanOnMainThread = current.registerRanOnMainThread || isMain
            if let error = current.registerError {
                if let nextStatus = current.registerStatusAfterError {
                    current.status = nextStatus
                }
                return error
            }
            return nil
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
        let isMain = Thread.isMainThread
        state.withLock {
            $0.openLoginItemsCalls += 1
            $0.openLoginItemsRanOnMainThread = isMain
        }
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

        // 1. kSMErrorAlreadyRegistered with status == .enabled MUST throw .unavailable so the
        //    caller's retry loop keeps retrying until launchd finishes releasing the old job.
        let alreadyEnabled = StubDaemonManager(
            status: .enabled,
            registerError: NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorAlreadyRegistered)
        )
        let clientAlreadyEnabled = LiveHelperClient(endpoint: listener.endpoint, daemonManager: alreadyEnabled)
        await #expect(throws: HelperClientError.unavailable) {
            try await clientAlreadyEnabled.register()
        }
        #expect(alreadyEnabled.registerCalls == 1)

        // 2. kSMErrorLaunchDeniedByUser when status == .requiresApproval throws .notApproved.
        let deniedByUser = StubDaemonManager(
            status: .requiresApproval,
            registerError: NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorLaunchDeniedByUser)
        )
        let clientDenied = LiveHelperClient(endpoint: listener.endpoint, daemonManager: deniedByUser)
        await #expect(throws: HelperClientError.notApproved) {
            try await clientDenied.register()
        }

        // 3. EPERM ("Operation not permitted") in SMAppServiceErrorDomain, NSOSStatusErrorDomain,
        //    or NSPOSIXErrorDomain when status == .requiresApproval throws .notApproved.
        for domain in ["SMAppServiceErrorDomain", NSOSStatusErrorDomain, NSPOSIXErrorDomain] {
            let eperm = StubDaemonManager(
                status: .requiresApproval,
                registerError: NSError(domain: domain, code: Int(EPERM))
            )
            let clientEperm = LiveHelperClient(endpoint: listener.endpoint, daemonManager: eperm)
            await #expect(throws: HelperClientError.notApproved) {
                try await clientEperm.register()
            }
        }

        // 3b. Fresh registration that transitions status from `.notRegistered` to `.requiresApproval`
        //     throws `.notApproved` even when macOS returns an EPERM / framework error.
        let freshRequiresApproval = StubDaemonManager(
            status: .notRegistered,
            registerError: NSError(domain: "SMAppServiceErrorDomain", code: Int(EPERM)),
            registerStatusAfterError: .requiresApproval
        )
        let clientFresh = LiveHelperClient(endpoint: listener.endpoint, daemonManager: freshRequiresApproval)
        await #expect(throws: HelperClientError.notApproved) {
            try await clientFresh.register()
        }

        // 3c. ServiceManagement calls (`status`, `register`, `openLoginItemsSettings`) execute
        //     off the main thread on the dedicated service-management queue even when invoked from MainActor.
        await MainActor.run {
            // Confirming invocation context originates on MainActor.
            #expect(Thread.isMainThread)
        }
        let mainActorCheck = Task { @MainActor in
            _ = await clientFresh.registrationStatus()
            await clientFresh.openLoginItemsSettings()
        }
        await mainActorCheck.value
        #expect(freshRequiresApproval.openLoginItemsCalls == 1)
        #expect(!freshRequiresApproval.openLoginItemsRanOnMainThread)
        #expect(!freshRequiresApproval.statusRanOnMainThread)
        #expect(!freshRequiresApproval.registerRanOnMainThread)

        // 4. kSMErrorAlreadyRegistered when already .requiresApproval (2nd click after user declined) throws .notApproved.
        let alreadyNeedsApproval = StubDaemonManager(
            status: .requiresApproval,
            registerError: NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorAlreadyRegistered)
        )
        let clientApproval = LiveHelperClient(endpoint: listener.endpoint, daemonManager: alreadyNeedsApproval)
        await #expect(throws: HelperClientError.notApproved) {
            try await clientApproval.register()
        }

        // 5. kSMErrorInvalidSignature when status is already .requiresApproval MUST throw .unavailable
        //    (never disguise a broken code signature as a pending Login Items approval).
        let invalidSignature = StubDaemonManager(
            status: .requiresApproval,
            registerError: NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorInvalidSignature)
        )
        let clientInvalidSig = LiveHelperClient(endpoint: listener.endpoint, daemonManager: invalidSignature)
        await #expect(throws: HelperClientError.unavailable) {
            try await clientInvalidSig.register()
        }

        // 6. Generic/unknown error when status == .requiresApproval ALSO throws .unavailable.
        let genericApproval = StubDaemonManager(
            status: .requiresApproval,
            registerError: StubDaemonError.rejected
        )
        let clientGenericApproval = LiveHelperClient(endpoint: listener.endpoint, daemonManager: genericApproval)
        await #expect(throws: HelperClientError.unavailable) {
            try await clientGenericApproval.register()
        }

        // 7. kSMErrorAlreadyRegistered with .notFound still throws .unavailable.
        let alreadyNotFound = StubDaemonManager(
            status: .notFound,
            registerError: NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorAlreadyRegistered)
        )
        let clientNotFound = LiveHelperClient(endpoint: listener.endpoint, daemonManager: alreadyNotFound)
        await #expect(throws: HelperClientError.unavailable) {
            try await clientNotFound.register()
        }

        // 8. NSOSStatusErrorDomain kSMErrorAlreadyRegistered with status == .enabled ALSO throws .unavailable.
        let osStatusAlreadyEnabled = StubDaemonManager(
            status: .enabled,
            registerError: NSError(domain: NSOSStatusErrorDomain, code: kSMErrorAlreadyRegistered)
        )
        let clientOSStatusAlready = LiveHelperClient(
            endpoint: listener.endpoint,
            daemonManager: osStatusAlreadyEnabled
        )
        await #expect(throws: HelperClientError.unavailable) {
            try await clientOSStatusAlready.register()
        }
        #expect(osStatusAlreadyEnabled.registerCalls == 1)

        // 9. Unrelated NSPOSIXErrorDomain with numeric code 12 (ENOMEM == kSMErrorAlreadyRegistered) must NOT match.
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
            requestTimeout: .seconds(5),
            pingTimeout: .seconds(5)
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
            requestTimeout: .seconds(5),
            pingTimeout: .seconds(5)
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

    @Test func pingTimeoutInvalidatesHungConnectionAndAllowsFreshConnectionOnRetry() async throws {
        final class ScriptedPingObject: NSObject, HelperXPCProtocol {
            let shouldReply: Bool

            init(shouldReply: Bool) {
                self.shouldReply = shouldReply
            }

            func ping(reply: @escaping @Sendable (Data) -> Void) {
                guard shouldReply else { return }
                let payload = PingReply(
                    protocolVersion: HelperIdentity.protocolVersion,
                    helperPID: 4242,
                    bundleIdentifier: HelperIdentity.appBundleIdentifier,
                    hostAppBundlePath: "/Applications/Mew.app"
                )
                if let data = try? HelperWireCodec.encode(HelperResponse.ok(payload)) {
                    reply(data)
                }
            }

            func startCore(requestData: Data, reply: @escaping @Sendable (Data) -> Void) {}
            func stopCore(reply: @escaping @Sendable (Data) -> Void) {}
            func setSystemProxy(requestData: Data, reply: @escaping @Sendable (Data) -> Void) {}
            func restoreSystemProxy(reply: @escaping @Sendable (Data) -> Void) {}
            func publishDNS(requestData: Data, reply: @escaping @Sendable (Data) -> Void) {}
            func clearDNS(reply: @escaping @Sendable (Data) -> Void) {}
        }

        final class HangFirstPingDelegate: NSObject, NSXPCListenerDelegate, Sendable {
            private let accepted = OSAllocatedUnfairLock(initialState: 0)
            let disconnectSignal = DisconnectSignal()

            var acceptedCount: Int {
                accepted.withLock { $0 }
            }

            func listener(
                _ listener: NSXPCListener,
                shouldAcceptNewConnection newConnection: NSXPCConnection
            ) -> Bool {
                let index = accepted.withLock { value -> Int in
                    value += 1
                    return value
                }
                newConnection.exportedInterface = HelperXPCInterface.make()
                // First connection hangs on ping; subsequent connections reply normally.
                newConnection.exportedObject = ScriptedPingObject(shouldReply: index > 1)
                let signal = disconnectSignal
                newConnection.invalidationHandler = {
                    signal.recordDisconnect()
                }
                newConnection.resume()
                return true
            }
        }

        let delegate = HangFirstPingDelegate()
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        defer { listener.invalidate() }

        let daemon = StubDaemonManager(status: .enabled)
        let client = LiveHelperClient(
            endpoint: listener.endpoint,
            daemonManager: daemon,
            requestTimeout: .seconds(15),
            pingTimeout: .milliseconds(200)
        )

        // 1. First ping times out quickly using `pingTimeout` (200ms, NOT 15s `requestTimeout`).
        let startNanos = DispatchTime.now().uptimeNanoseconds
        await #expect(throws: HelperClientError.connectionInterrupted) {
            _ = try await client.ping()
        }
        let elapsedMs = (DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000
        #expect(elapsedMs < 3_000)

        // 2. Timeout must immediately drop and invalidate the hung NSXPCConnection.
        await delegate.disconnectSignal.waitForDisconnect()
        #expect(delegate.acceptedCount == 1)
        #expect(delegate.disconnectSignal.disconnectCount >= 1)

        // 3. Subsequent ping opens a brand-new connection and succeeds immediately.
        let pingInfo = try await client.ping()
        #expect(pingInfo.helperPID == 4242)
        #expect(delegate.acceptedCount == 2)
    }

    @Test func taskCancellationAbortsHungXPCCallImmediatelyAndDropsConnection() async throws {
        final class HangingPingObject: NSObject, HelperXPCProtocol, Sendable {
            let pingEntered = DisconnectSignal()

            func ping(reply: @escaping @Sendable (Data) -> Void) {
                pingEntered.recordDisconnect()
                // Intentionally never reply to simulate a hung XPC server.
            }

            func startCore(requestData: Data, reply: @escaping @Sendable (Data) -> Void) {}
            func stopCore(reply: @escaping @Sendable (Data) -> Void) {}
            func setSystemProxy(requestData: Data, reply: @escaping @Sendable (Data) -> Void) {}
            func restoreSystemProxy(reply: @escaping @Sendable (Data) -> Void) {}
            func publishDNS(requestData: Data, reply: @escaping @Sendable (Data) -> Void) {}
            func clearDNS(reply: @escaping @Sendable (Data) -> Void) {}
        }

        final class HangingDelegate: NSObject, NSXPCListenerDelegate, Sendable {
            let object = HangingPingObject()
            let disconnectSignal = DisconnectSignal()

            func listener(
                _ listener: NSXPCListener,
                shouldAcceptNewConnection newConnection: NSXPCConnection
            ) -> Bool {
                newConnection.exportedInterface = HelperXPCInterface.make()
                newConnection.exportedObject = object
                let signal = disconnectSignal
                newConnection.invalidationHandler = {
                    signal.recordDisconnect()
                }
                newConnection.resume()
                return true
            }
        }

        let delegate = HangingDelegate()
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        defer { listener.invalidate() }

        let client = LiveHelperClient(
            endpoint: listener.endpoint,
            daemonManager: StubDaemonManager(status: .enabled),
            requestTimeout: .seconds(15),
            pingTimeout: .seconds(15)
        )

        let pingTask = Task { () -> HelperClientError? in
            do {
                _ = try await client.ping()
                return nil
            } catch let error as HelperClientError {
                return error
            } catch {
                return nil
            }
        }

        await delegate.object.pingEntered.waitForDisconnect()

        let startNanos = DispatchTime.now().uptimeNanoseconds
        pingTask.cancel()
        let error = await pingTask.value
        let elapsedMs = (DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000

        #expect(error == .connectionInterrupted)
        #expect(elapsedMs < 3_000)
        await delegate.disconnectSignal.waitForDisconnect()
        #expect(delegate.disconnectSignal.disconnectCount >= 1)
    }

    @Test func resolveCodeSigningRequirementPinsAdHocBundledHelperCDHashAndSkipsNonAppBundles() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mew-xpc-req-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Non-.app URL returns nil.
        #expect(LiveHelperClient.resolveCodeSigningRequirement(forAppBundleURL: tempRoot) == nil)

        let appURL = tempRoot.appendingPathComponent("Mew.app", isDirectory: true)
        let helpersDir = appURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: helpersDir, withIntermediateDirectories: true)
        let helperURL = helpersDir.appendingPathComponent("network-helper")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: helperURL)

        let helperPath = helperURL.path
        let terminationStatus: Int32 = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                    proc.arguments = [
                        "--force", "--sign", "-",
                        "--identifier", HelperIdentity.machServiceName,
                        helperPath,
                    ]
                    try proc.run()
                    proc.waitUntilExit()
                    continuation.resume(returning: proc.terminationStatus)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        #expect(terminationStatus == 0)

        let requirement = try #require(
            LiveHelperClient.resolveCodeSigningRequirement(forAppBundleURL: appURL)
        )
        #expect(requirement.hasPrefix("identifier \"\(HelperIdentity.machServiceName)\" and cdhash H\""))
        #expect(requirement.hasSuffix("\""))
    }
}
