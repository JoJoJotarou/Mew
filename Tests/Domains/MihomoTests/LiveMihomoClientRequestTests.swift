import Foundation
import Mihomo
import Testing
import os

@testable import MihomoLive

/// Always-run unit tests verifying `LiveMihomoClient` request encoding, authorization, and
/// per-endpoint timeout budgets without launching the mihomo binary.
@Suite(.serialized)
struct LiveMihomoClientRequestTests {
    private struct RecordedRequest: Sendable {
        let method: String
        let urlString: String
        let authorization: String?
        let timeoutInterval: TimeInterval
        let contentType: String?
        let body: Data?
    }

    private final class StubURLProtocol: URLProtocol {
        private static let recorded = OSAllocatedUnfairLock<[RecordedRequest]>(initialState: [])

        static func reset() {
            recorded.withLock { $0.removeAll() }
        }

        static var requests: [RecordedRequest] {
            recorded.withLock { $0 }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let body: Data?
            do {
                body = try Self.body(of: request)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
                return
            }
            let entry = RecordedRequest(
                method: request.httpMethod ?? "",
                urlString: request.url?.absoluteString ?? "",
                authorization: request.value(forHTTPHeaderField: "Authorization"),
                timeoutInterval: request.timeoutInterval,
                contentType: request.value(forHTTPHeaderField: "Content-Type"),
                body: body
            )
            Self.recorded.withLock { $0.append(entry) }
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "http://127.0.0.1:9090")!,
                statusCode: 204,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        private static func body(of request: URLRequest) throws -> Data? {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return nil }
            stream.open()
            defer { stream.close() }
            var body = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count >= 0 else { throw stream.streamError ?? URLError(.cannotDecodeContentData) }
                if count == 0 { return body }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
    }

    @Test func tunSwitchOnlyPatchesTheEnableField() async throws {
        let client = makeStubClient(port: 19876, secret: "tun-secret")

        try await client.setTUNEnabled(true)
        try await client.setTUNEnabled(false)

        let requests = StubURLProtocol.requests
        try #require(requests.count == 2)
        for (request, enabled) in zip(requests, [true, false]) {
            #expect(request.method == "PATCH")
            #expect(request.urlString == "http://127.0.0.1:19876/configs")
            #expect(request.authorization == "Bearer tun-secret")
            #expect(request.contentType == "application/json")
            let body = try #require(request.body)
            #expect(try JSONDecoder().decode([String: [String: Bool]].self, from: body) == ["tun": ["enable": enabled]])
        }
    }

    private func makeStubClient(port: UInt16 = 9090, secret: String = "test-secret") -> LiveMihomoClient {
        StubURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return LiveMihomoClient(port: port, secret: secret, configuration: configuration)
    }

    @Test func maintenanceEndpointsUseExpectedEncodingAndTimeouts() async throws {
        let client = makeStubClient()

        try await client.updateGeoData()
        try await client.updateRuleProvider(named: "NoSuchRule/Provider 100%")
        try await client.updateProxyProvider(named: "NoSuchProxy/Provider 100%")
        try await client.flushDNSCache()
        try await client.flushFakeIPCache()

        let requests = StubURLProtocol.requests
        #expect(requests.count == 5)

        #expect(requests[0].method == "POST")
        #expect(requests[0].urlString == "http://127.0.0.1:9090/configs/geo")
        #expect(requests[0].authorization == "Bearer test-secret")
        #expect(requests[0].timeoutInterval >= 90)

        #expect(requests[1].method == "PUT")
        #expect(requests[1].urlString == "http://127.0.0.1:9090/providers/rules/NoSuchRule%2FProvider%20100%25")
        #expect(requests[1].timeoutInterval >= 20)

        #expect(requests[2].method == "PUT")
        #expect(requests[2].urlString == "http://127.0.0.1:9090/providers/proxies/NoSuchProxy%2FProvider%20100%25")
        #expect(requests[2].timeoutInterval >= 20)

        #expect(requests[3].method == "POST")
        #expect(requests[3].urlString == "http://127.0.0.1:9090/cache/dns/flush")

        #expect(requests[4].method == "POST")
        #expect(requests[4].urlString == "http://127.0.0.1:9090/cache/fakeip/flush")
    }
}
