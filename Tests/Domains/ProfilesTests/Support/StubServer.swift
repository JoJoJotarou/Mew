import Foundation
import os

/// What the stub answers for one path.
enum StubReply: Sendable {
    case response(status: Int, headers: [String: String], body: Data)
    /// A 302 to the same host and path under `scheme`.
    case redirect(scheme: String, path: String)
    case failure(URLError.Code)
    /// Sends the headers and `body`, then neither finishes nor fails until the task stops.
    case hang(headers: [String: String], body: Data)
}

/// What the stub saw happen to a request.
enum StubEvent: Sendable, Equatable {
    /// A `.hang` reply sent all it will send.
    case hung
    /// The session stopped the load.
    case stopped
}

/// One test's server: a host of its own, answered by `StubProtocol` inside the sessions it is
/// registered in. Nothing reaches the network.
final class StubServer: Sendable {
    let host = "\(UUID().uuidString.lowercased()).example"

    func url(_ path: String, scheme: String = "https") -> URL {
        URL(string: "\(scheme)://\(host)\(path)")!
    }

    func reply(_ path: String, _ reply: StubReply) {
        StubProtocol.replies.withLock { $0[url(path).absoluteString] = reply }
    }

    func lastRequest(_ path: String) -> URLRequest? {
        StubProtocol.requests.withLock { $0[url(path).absoluteString] }
    }

    /// What happens to requests for `path` from now on.
    func events(_ path: String) -> AsyncStream<StubEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: StubEvent.self)
        StubProtocol.observers.withLock { $0[url(path).absoluteString] = continuation }
        return stream
    }

    /// Every configuration handed out, as the downloader went on to set it up. A session
    /// copies its configuration, so the downloader's settings show here.
    private let handedOut = OSAllocatedUnfairLock(uncheckedState: [URLSessionConfiguration]())

    /// A session configuration whose requests the stub answers.
    var configuration: @Sendable () -> URLSessionConfiguration {
        { [handedOut] in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubProtocol.self]
            handedOut.withLockUnchecked { $0.append(configuration) }
            return configuration
        }
    }

    /// The request and resource timeouts of each configuration handed out.
    var timeouts: [[TimeInterval]] {
        handedOut.withLockUnchecked { $0.map { [$0.timeoutIntervalForRequest, $0.timeoutIntervalForResource] } }
    }

    deinit {
        let prefix = "https://\(host)/"
        StubProtocol.replies.withLock { $0 = $0.filter { !$0.key.hasPrefix(prefix) } }
        StubProtocol.requests.withLock { $0 = $0.filter { !$0.key.hasPrefix(prefix) } }
        StubProtocol.observers.withLock { observers in
            for (url, observer) in observers where url.hasPrefix(prefix) { observer.finish() }
            observers = observers.filter { !$0.key.hasPrefix(prefix) }
        }
    }
}

final class StubProtocol: URLProtocol {
    static let replies = OSAllocatedUnfairLock<[String: StubReply]>(initialState: [:])
    static let requests = OSAllocatedUnfairLock<[String: URLRequest]>(initialState: [:])
    static let observers = OSAllocatedUnfairLock<[String: AsyncStream<StubEvent>.Continuation]>(initialState: [:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return fail(.badURL) }
        let request = request
        Self.requests.withLock { $0[url.absoluteString] = request }
        switch Self.replies.withLock({ $0[url.absoluteString] }) {
        case .response(let status, let headers, let body):
            send(url, status: status, headers: headers, body: body)
            client?.urlProtocolDidFinishLoading(self)
        case .hang(let headers, let body):
            send(url, status: 200, headers: headers, body: body)
            Self.notify(url, .hung)
        case .redirect(let scheme, let path):
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.scheme = scheme
            components.path = path
            let target = components.url!
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            fail(code)
        case nil:
            fail(.cannotConnectToHost)
        }
    }

    override func stopLoading() {
        if let url = request.url { Self.notify(url, .stopped) }
    }

    private func send(_ url: URL, status: Int, headers: [String: String], body: Data) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // In pieces, as a network delivers it.
        var offset = 0
        while offset < body.count {
            let end = min(offset + 1 << 20, body.count)
            client?.urlProtocol(self, didLoad: body.subdata(in: offset..<end))
            offset = end
        }
    }

    private static func notify(_ url: URL, _ event: StubEvent) {
        _ = observers.withLock { $0[url.absoluteString] }?.yield(event)
    }

    private func fail(_ code: URLError.Code) {
        client?.urlProtocol(self, didFailWithError: URLError(code))
    }
}
