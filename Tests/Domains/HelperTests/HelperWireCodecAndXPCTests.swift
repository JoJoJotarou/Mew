import Darwin
import Foundation
import Helper
import Testing
import os

private struct StaticAuthorizer: ConnectionAuthorizing {
    let result: Result<Void, CallerRejection>

    func authorize(_ connection: NSXPCConnection) -> Result<Void, CallerRejection> {
        result
    }
}

private final class SpyCommandHandler: HelperCommandHandler {
    struct State: Sendable {
        var startCoreCalls: [(StartCoreRequest, String)] = []
        var stopCoreCount = 0
        var setProxyCalls: [SetSystemProxyRequest] = []
        var restoreProxyCount = 0
        var publishDNSCalls: [PublishDNSRequest] = []
        var clearDNSCount = 0
    }

    let state = OSAllocatedUnfairLock(initialState: State())

    func startCore(
        _ request: StartCoreRequest,
        resolvedBinaryPath: String
    ) async -> HelperResponse<StartCoreReply> {
        state.withLock { $0.startCoreCalls.append((request, resolvedBinaryPath)) }
        return .ok(StartCoreReply(pid: 4242, controllerPort: request.controllerPort))
    }

    func stopCore() async -> HelperResponse<HelperAck> {
        state.withLock { $0.stopCoreCount += 1 }
        return .ok(HelperAck())
    }

    func setSystemProxy(_ request: SetSystemProxyRequest) async -> HelperResponse<HelperAck> {
        state.withLock { $0.setProxyCalls.append(request) }
        return .ok(HelperAck())
    }

    func restoreSystemProxy() async -> HelperResponse<HelperAck> {
        state.withLock { $0.restoreProxyCount += 1 }
        return .ok(HelperAck())
    }

    func publishDNS(_ request: PublishDNSRequest) async -> HelperResponse<HelperAck> {
        state.withLock { $0.publishDNSCalls.append(request) }
        return .ok(HelperAck())
    }

    func clearDNS() async -> HelperResponse<HelperAck> {
        state.withLock { $0.clearDNSCount += 1 }
        return .ok(HelperAck())
    }
}

private enum XPCClientTestError: Error {
    case invalidProxy
}

/// Bridges one async XPC call cleanly without `@unchecked Sendable` or sleeps.
private func performXPC(
    endpoint: NSXPCListenerEndpoint,
    invoke: (any HelperXPCProtocol, @escaping @Sendable (Data) -> Void) -> Void
) async throws -> Data {
    let connection = NSXPCConnection(listenerEndpoint: endpoint)
    connection.remoteObjectInterface = HelperXPCInterface.make()
    connection.resume()
    defer { connection.invalidate() }

    return try await withCheckedThrowingContinuation { continuation in
        let slot = OSAllocatedUnfairLock<CheckedContinuation<Data, any Error>?>(initialState: continuation)
        let finish: @Sendable (Result<Data, any Error>) -> Void = { result in
            guard
                let pending = slot.withLock({ state -> CheckedContinuation<Data, any Error>? in
                    let value = state
                    state = nil
                    return value
                })
            else {
                return
            }
            pending.resume(with: result)
        }

        guard
            let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                finish(.failure(error))
            }) as? any HelperXPCProtocol
        else {
            finish(.failure(XPCClientTestError.invalidProxy))
            return
        }

        invoke(proxy) { data in
            finish(.success(data))
        }
    }
}

struct HelperWireCodecAndXPCTests {
    private let validSHA256 = String(repeating: "ab", count: 32)
    private let validSecret = "0123456789abcdef0123456789abcdef"

    @Test func wireCodecRoundTripAndCaps() throws {
        let request = SetSystemProxyRequest(
            host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost", "*.local"])
        let encoded = try HelperWireCodec.encode(request)
        let decoded = try HelperWireCodec.decode(SetSystemProxyRequest.self, from: encoded)
        #expect(decoded == request)

        let okResponse = HelperResponse.ok(PingReply(helperPID: 123, hostAppBundlePath: "/Applications/Mew.app"))
        let encodedReply = try HelperWireCodec.encode(okResponse)
        let decodedReply = try HelperWireCodec.decode(HelperResponse<PingReply>.self, from: encodedReply)
        #expect(decodedReply == okResponse)
        #expect(decodedReply.isSuccess)

        let failResponse = HelperResponse<HelperAck>.failure(code: .unauthorized, message: "denied")
        let encodedFail = try HelperWireCodec.encode(failResponse)
        let decodedFail = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: encodedFail)
        #expect(decodedFail == failResponse)
        #expect(!decodedFail.isSuccess)

        #expect(throws: HelperWireError.emptyPayload) {
            _ = try HelperWireCodec.decode(HelperAck.self, from: Data())
        }
        #expect(throws: HelperWireError.decodingFailed) {
            _ = try HelperWireCodec.decode(SetSystemProxyRequest.self, from: Data("{bad".utf8))
        }

        let oversized = Data(repeating: 0x20, count: HelperWireCodec.maxControlMessageBytes + 1)
        #expect(
            throws: HelperWireError.payloadTooLarge(
                actual: HelperWireCodec.maxControlMessageBytes + 1,
                limit: HelperWireCodec.maxControlMessageBytes
            )
        ) {
            _ = try HelperWireCodec.decode(SetSystemProxyRequest.self, from: oversized)
        }

        let oversizedStruct = SetSystemProxyRequest(
            mixedPort: 7890,
            bypassDomains: [String(repeating: "a", count: HelperWireCodec.maxControlMessageBytes)]
        )
        do {
            _ = try HelperWireCodec.encode(oversizedStruct)
            Issue.record("Expected payloadTooLarge error")
        } catch {
            guard case .payloadTooLarge(_, let limit) = error else {
                Issue.record("Unexpected wire error: \(error)")
                return
            }
            #expect(limit == HelperWireCodec.maxControlMessageBytes)
        }
    }

    @Test func unauthorizedConnectionIsRejected() async {
        let spy = SpyCommandHandler()
        let server = HelperXPCServer(
            authorizer: StaticAuthorizer(result: .failure(.consoleUserMismatch(callerUID: 502, consoleUID: 501))),
            handler: spy,
            hostAppBundlePath: "/Applications/Mew.app",
            resolveBinarySymlinks: false
        )
        server.resume()
        defer { server.invalidate() }

        do {
            _ = try await performXPC(endpoint: server.endpoint) { proxy, reply in
                proxy.ping(reply: reply)
            }
            Issue.record("Expected unauthorized XPC connection to be invalidated")
        } catch {
            // Expected NSXPCConnectionInvalid error.
        }
        #expect(spy.state.withLock { $0.stopCoreCount } == 0)
    }

    @Test func authorizedPingReturnsLiveHelperMetadata() async throws {
        let server = HelperXPCServer(
            authorizer: StaticAuthorizer(result: .success(())),
            handler: UnimplementedCommandHandler(),
            hostAppBundlePath: "/Applications/Mew.app",
            resolveBinarySymlinks: false
        )
        server.resume()
        defer { server.invalidate() }

        let raw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.ping(reply: reply)
        }
        let response = try HelperWireCodec.decode(HelperResponse<PingReply>.self, from: raw)
        let payload = try #require(response.payload)
        #expect(response.isSuccess)
        #expect(payload.protocolVersion == HelperIdentity.protocolVersion)
        #expect(payload.helperPID == getpid())
        #expect(payload.bundleIdentifier == HelperIdentity.appBundleIdentifier)
        #expect(payload.hostAppBundlePath == "/Applications/Mew.app")
    }

    @Test func invalidRequestsAreRejectedBeforeDispatch() async throws {
        let spy = SpyCommandHandler()
        let server = HelperXPCServer(
            authorizer: StaticAuthorizer(result: .success(())),
            handler: spy,
            hostAppBundlePath: "/Applications/Mew.app",
            resolveBinarySymlinks: false
        )
        server.resume()
        defer { server.invalidate() }

        // 1. Corrupt startCore payload.
        let corruptRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.startCore(requestData: Data("not-json".utf8), reply: reply)
        }
        let corruptResp = try HelperWireCodec.decode(HelperResponse<StartCoreReply>.self, from: corruptRaw)
        #expect(corruptResp.error?.code == .invalidRequest)

        // 2. Valid JSON but path traversal outside Contents/Helpers/.
        let traversalReq = StartCoreRequest(
            coreBinaryPath: "/Applications/Mew.app/Contents/Helpers/../../MacOS/Mew",
            coreBinarySHA256: validSHA256,
            configData: Data("mixed-port: 7890\n".utf8),
            mixedPort: 7890,
            controllerPort: 9090,
            controllerSecret: validSecret
        )
        let traversalData = try HelperWireCodec.encode(traversalReq, maxBytes: HelperWireCodec.maxStartCoreMessageBytes)
        let traversalRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.startCore(requestData: traversalData, reply: reply)
        }
        let traversalResp = try HelperWireCodec.decode(HelperResponse<StartCoreReply>.self, from: traversalRaw)
        #expect(traversalResp.error?.code == .invalidRequest)

        // 3. Invalid DNS address.
        let badDNSData = try HelperWireCodec.encode(PublishDNSRequest(serverAddresses: ["not-an-ip"]))
        let badDNSRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.publishDNS(requestData: badDNSData, reply: reply)
        }
        let badDNSResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: badDNSRaw)
        #expect(badDNSResp.error?.code == .invalidRequest)

        // 4. Invalid system proxy port.
        let badProxyData = try HelperWireCodec.encode(SetSystemProxyRequest(mixedPort: 0, bypassDomains: []))
        let badProxyRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.setSystemProxy(requestData: badProxyData, reply: reply)
        }
        let badProxyResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: badProxyRaw)
        #expect(badProxyResp.error?.code == .invalidRequest)

        let counts = spy.state.withLock {
            ($0.startCoreCalls.count, $0.setProxyCalls.count, $0.publishDNSCalls.count)
        }
        #expect(counts == (0, 0, 0))
    }

    @Test func authorizedValidRequestsDispatchToHandler() async throws {
        let spy = SpyCommandHandler()
        let server = HelperXPCServer(
            authorizer: StaticAuthorizer(result: .success(())),
            handler: spy,
            hostAppBundlePath: "/Applications/Mew.app",
            resolveBinarySymlinks: false
        )
        server.resume()
        defer { server.invalidate() }

        let startReq = StartCoreRequest(
            coreBinaryPath: "/Applications/Mew.app/Contents/Helpers/mihomo",
            coreBinarySHA256: validSHA256,
            configData: Data("mixed-port: 7890\n".utf8),
            mixedPort: 7890,
            controllerPort: 9090,
            controllerSecret: validSecret
        )
        let startData = try HelperWireCodec.encode(startReq, maxBytes: HelperWireCodec.maxStartCoreMessageBytes)
        let startRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.startCore(requestData: startData, reply: reply)
        }
        let startResp = try HelperWireCodec.decode(HelperResponse<StartCoreReply>.self, from: startRaw)
        #expect(startResp.payload == StartCoreReply(pid: 4242, controllerPort: 9090))

        let stopRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.stopCore(reply: reply)
        }
        let stopResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: stopRaw)
        #expect(stopResp.isSuccess)

        let proxyReq = SetSystemProxyRequest(host: "127.0.0.1", mixedPort: 7890, bypassDomains: ["localhost"])
        let proxyData = try HelperWireCodec.encode(proxyReq)
        let proxyRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.setSystemProxy(requestData: proxyData, reply: reply)
        }
        let proxyResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: proxyRaw)
        #expect(proxyResp.isSuccess)

        let restoreRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.restoreSystemProxy(reply: reply)
        }
        let restoreResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: restoreRaw)
        #expect(restoreResp.isSuccess)

        let dnsReq = PublishDNSRequest(serverAddresses: ["1.1.1.1", "2606:4700:4700::1111"])
        let dnsData = try HelperWireCodec.encode(dnsReq)
        let dnsRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.publishDNS(requestData: dnsData, reply: reply)
        }
        let dnsResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: dnsRaw)
        #expect(dnsResp.isSuccess)

        let clearDNSRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.clearDNS(reply: reply)
        }
        let clearDNSResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: clearDNSRaw)
        #expect(clearDNSResp.isSuccess)

        let snapshot = spy.state.withLock { $0 }
        #expect(snapshot.startCoreCalls.count == 1)
        #expect(snapshot.startCoreCalls.first?.1 == "/Applications/Mew.app/Contents/Helpers/mihomo")
        #expect(snapshot.stopCoreCount == 1)
        #expect(snapshot.setProxyCalls == [proxyReq])
        #expect(snapshot.restoreProxyCount == 1)
        #expect(snapshot.publishDNSCalls == [dnsReq])
        #expect(snapshot.clearDNSCount == 1)
    }

    @Test func unimplementedHandlerReturnsNotImplemented() async throws {
        let server = HelperXPCServer(
            authorizer: StaticAuthorizer(result: .success(())),
            handler: UnimplementedCommandHandler(),
            hostAppBundlePath: "/Applications/Mew.app",
            resolveBinarySymlinks: false
        )
        server.resume()
        defer { server.invalidate() }

        let stopRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.stopCore(reply: reply)
        }
        let stopResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: stopRaw)
        #expect(stopResp.error?.code == .notImplemented)

        let clearRaw = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.clearDNS(reply: reply)
        }
        let clearResp = try HelperWireCodec.decode(HelperResponse<HelperAck>.self, from: clearRaw)
        #expect(clearResp.error?.code == .notImplemented)
    }

    @Test func liveAuditTokenExtractionInspectsPeerEffectiveUID() async throws {
        final class CapturingAuthorizer: ConnectionAuthorizing {
            let capturedUID = OSAllocatedUnfairLock<uid_t?>(initialState: nil)

            func authorize(_ connection: NSXPCConnection) -> Result<Void, CallerRejection> {
                guard let token = AuditTokenCallerVerifier.extractAuditToken(from: connection) else {
                    return .failure(.missingAuditToken)
                }
                let caller = AuditTokenCallerVerifier.inspectCaller(auditToken: token)
                capturedUID.withLock { $0 = caller.effectiveUID }
                return .success(())
            }
        }

        let authorizer = CapturingAuthorizer()
        let server = HelperXPCServer(
            authorizer: authorizer,
            handler: UnimplementedCommandHandler(),
            hostAppBundlePath: "/Applications/Mew.app",
            resolveBinarySymlinks: false
        )
        server.resume()
        defer { server.invalidate() }

        _ = try await performXPC(endpoint: server.endpoint) { proxy, reply in
            proxy.ping(reply: reply)
        }

        #expect(authorizer.capturedUID.withLock { $0 } == geteuid())
    }
}
