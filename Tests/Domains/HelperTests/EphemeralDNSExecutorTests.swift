import Foundation
import Helper
import SystemConfiguration
import Testing
import os

private final class MockEphemeralDNSBackend: EphemeralDNSBackend {
    struct State: Sendable {
        var entries: [String: EphemeralDNSPayload] = [:]
        var publishCalls: [(key: String, payload: EphemeralDNSPayload)] = []
        var clearCalls: [String] = []
        var nextPublishError: EphemeralDNSError?
        var nextClearError: EphemeralDNSError?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func snapshot() -> State {
        lock.withLock { $0 }
    }

    func setNextPublishError(_ error: EphemeralDNSError?) {
        lock.withLock { $0.nextPublishError = error }
    }

    func setNextClearError(_ error: EphemeralDNSError?) {
        lock.withLock { $0.nextClearError = error }
    }

    func publishDNS(key: String, payload: EphemeralDNSPayload) throws(EphemeralDNSError) {
        let result: Result<Void, EphemeralDNSError> = lock.withLock { state in
            state.publishCalls.append((key: key, payload: payload))
            if let error = state.nextPublishError {
                state.nextPublishError = nil
                return .failure(error)
            }
            state.entries[key] = payload
            return .success(())
        }
        try result.get()
    }

    func clearDNS(key: String) throws(EphemeralDNSError) {
        let result: Result<Void, EphemeralDNSError> = lock.withLock { state in
            state.clearCalls.append(key)
            if let error = state.nextClearError {
                state.nextClearError = nil
                return .failure(error)
            }
            state.entries.removeValue(forKey: key)
            return .success(())
        }
        try result.get()
    }
}

struct EphemeralDNSExecutorTests {
    @Test func dynamicStoreKeyUsesAppBundleTUNService() {
        #expect(EphemeralDNSExecutor.serviceIdentifier == "\(HelperIdentity.appBundleIdentifier).tun")
        #expect(
            EphemeralDNSExecutor.dynamicStoreKey
                == "State:/Network/Service/\(HelperIdentity.appBundleIdentifier).tun/DNS"
        )
    }

    @Test func payloadBuildsDynamicStoreDictionaryWithExpectedKeysAndDefaults() {
        let payload = EphemeralDNSPayload(serverAddresses: ["198.18.0.2", "1.1.1.1"])
        let dictionary = payload.toDynamicStoreDictionary()

        #expect(dictionary[kSCPropNetDNSServerAddresses as String] as? [String] == ["198.18.0.2", "1.1.1.1"])
        #expect(dictionary[kSCPropNetDNSSupplementalMatchDomains as String] as? [String] == [""])
        #expect(dictionary[kSCPropNetDNSSupplementalMatchOrders as String] as? [Int] == [1])
        #expect(dictionary.count == 3)

        let custom = EphemeralDNSPayload(
            serverAddresses: ["2606:4700:4700::1111"],
            supplementalMatchDomains: ["example.com", ""],
            supplementalMatchOrders: [10, 1]
        )
        let customDict = custom.toDynamicStoreDictionary()
        #expect(customDict[kSCPropNetDNSServerAddresses as String] as? [String] == ["2606:4700:4700::1111"])
        #expect(customDict[kSCPropNetDNSSupplementalMatchDomains as String] as? [String] == ["example.com", ""])
        #expect(customDict[kSCPropNetDNSSupplementalMatchOrders as String] as? [Int] == [10, 1])
        #expect(payload.isValid)
        #expect(custom.isValid)

        let mismatched = EphemeralDNSPayload(
            serverAddresses: ["198.18.0.2"],
            supplementalMatchDomains: ["example.com", ""],
            supplementalMatchOrders: [1]
        )
        #expect(!mismatched.isValid)
        #expect(!EphemeralDNSPayload(serverAddresses: []).isValid)
    }

    @Test func publishAndClearRoundTrip() async {
        let backend = MockEphemeralDNSBackend()
        let executor = EphemeralDNSExecutor(backend: backend)

        #expect(await !executor.isPublished)

        let publishResponse = await executor.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2"]))
        #expect(publishResponse == .ok(HelperAck()))
        #expect(await executor.isPublished)

        let publishedState = backend.snapshot()
        #expect(publishedState.publishCalls.count == 1)
        #expect(
            publishedState.entries[EphemeralDNSExecutor.dynamicStoreKey]
                == EphemeralDNSPayload(serverAddresses: ["198.18.0.2"])
        )

        let clearResponse = await executor.clearDNS()
        #expect(clearResponse == .ok(HelperAck()))
        #expect(await !executor.isPublished)

        let clearedState = backend.snapshot()
        #expect(clearedState.clearCalls == [EphemeralDNSExecutor.dynamicStoreKey])
        #expect(clearedState.entries.isEmpty)
    }

    @Test func clearDNSIsIdempotentWhenNeverPublishedOrCalledTwice() async {
        let backend = MockEphemeralDNSBackend()
        let executor = EphemeralDNSExecutor(backend: backend)

        let first = await executor.clearDNS()
        let second = await executor.clearDNS()

        #expect(first == .ok(HelperAck()))
        #expect(second == .ok(HelperAck()))
        #expect(await !executor.isPublished)
        #expect(
            backend.snapshot().clearCalls
                == [EphemeralDNSExecutor.dynamicStoreKey, EphemeralDNSExecutor.dynamicStoreKey]
        )
    }

    @Test func republishingUpdatesServerAddresses() async {
        let backend = MockEphemeralDNSBackend()
        let executor = EphemeralDNSExecutor(backend: backend)

        let first = await executor.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2"]))
        let second = await executor.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2", "2606:4700::1111"]))

        #expect(first == .ok(HelperAck()))
        #expect(second == .ok(HelperAck()))
        #expect(await executor.isPublished)

        let state = backend.snapshot()
        #expect(state.publishCalls.count == 2)
        #expect(
            state.entries[EphemeralDNSExecutor.dynamicStoreKey]
                == EphemeralDNSPayload(serverAddresses: ["198.18.0.2", "2606:4700::1111"])
        )
    }

    @Test(arguments: [
        PublishDNSRequest(serverAddresses: []),
        PublishDNSRequest(serverAddresses: ["dns.google"]),
        PublishDNSRequest(serverAddresses: ["999.1.1.1"]),
        PublishDNSRequest(serverAddresses: ["1.1.1.1/24"]),
        PublishDNSRequest(serverAddresses: Array(repeating: "1.1.1.1", count: 9)),
        PublishDNSRequest(protocolVersion: 99, serverAddresses: ["1.1.1.1"]),
    ])
    func rejectsInvalidPublishRequestsBeforeTouchingBackend(_ request: PublishDNSRequest) async {
        let backend = MockEphemeralDNSBackend()
        let executor = EphemeralDNSExecutor(backend: backend)

        let response = await executor.publishDNS(request)
        #expect(!response.isSuccess)
        #expect(response.error?.code == .invalidRequest)
        #expect(await !executor.isPublished)
        #expect(backend.snapshot().publishCalls.isEmpty)
        #expect(backend.snapshot().entries.isEmpty)
    }

    @Test func mapsBackendPublishErrorsToDNSFailed() async {
        let backend = MockEphemeralDNSBackend()
        let executor = EphemeralDNSExecutor(backend: backend)

        backend.setNextPublishError(.storeUnavailable)
        let unavailable = await executor.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2"]))
        #expect(unavailable.error?.code == .dnsFailed)
        #expect(await !executor.isPublished)

        backend.setNextPublishError(.publishFailed("permission denied"))
        let denied = await executor.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2"]))
        #expect(denied.error?.code == .dnsFailed)
        #expect(denied.error?.message.contains("permission denied") == true)
        #expect(await !executor.isPublished)
    }

    @Test func mapsBackendClearErrorsToDNSFailedAndKeepsPublishedState() async {
        let backend = MockEphemeralDNSBackend()
        let executor = EphemeralDNSExecutor(backend: backend)

        #expect(await executor.publishDNS(PublishDNSRequest(serverAddresses: ["198.18.0.2"])) == .ok(HelperAck()))
        #expect(await executor.isPublished)

        backend.setNextClearError(.clearFailed("configd unavailable"))
        let clearFailed = await executor.clearDNS()
        #expect(clearFailed.error?.code == .dnsFailed)
        #expect(clearFailed.error?.message.contains("configd unavailable") == true)
        #expect(await executor.isPublished)

        let retry = await executor.clearDNS()
        #expect(retry == .ok(HelperAck()))
        #expect(await !executor.isPublished)
    }
}
