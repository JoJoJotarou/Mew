import Foundation
import Mihomo

/// Talks to the core's controller on 127.0.0.1 over HTTP, with the secret Mew started it with.
public struct LiveMihomoClient: MihomoClient {
    private let port: UInt16
    private let secret: String
    private let timeout: Duration
    private let session: URLSession

    /// `timeout` bounds each request; `send` sets it on every request.
    public init(port: UInt16, secret: String, timeout: Duration = .seconds(5)) {
        self.port = port
        self.secret = secret
        self.timeout = timeout
        let configuration = URLSessionConfiguration.ephemeral
        // The core is on this Mac; a system proxy (perhaps Mew's own) must not sit in between.
        configuration.connectionProxyDictionary = [:]
        session = URLSession(configuration: configuration)
    }

    public func version() async throws(MihomoError) -> CoreVersion {
        try decode(CoreVersion.self, from: await send("GET", ["version"]), endpoint: "GET /version")
    }

    public func select(_ proxy: String, in group: String) async throws(MihomoError) {
        _ = try await send("PUT", ["proxies", group], body: ["name": proxy])
    }

    public func configs() async throws(MihomoError) -> CoreConfigs {
        try decode(CoreConfigs.self, from: await send("GET", ["configs"]), endpoint: "GET /configs")
    }

    public func proxies() async throws(MihomoError) -> ProxySnapshot {
        try decode(ProxySnapshot.self, from: await send("GET", ["proxies"]), endpoint: "GET /proxies")
    }

    public func proxy(named name: String) async throws(MihomoError) -> ProxyNode {
        try decode(ProxyNode.self, from: await send("GET", ["proxies", name]), endpoint: "GET /proxies/{name}")
    }

    public func rules() async throws(MihomoError) -> RuleList {
        try decode(RuleList.self, from: await send("GET", ["rules"]), endpoint: "GET /rules")
    }

    public func connections() async throws(MihomoError) -> ConnectionSnapshot {
        try decode(
            ConnectionSnapshot.self, from: await send("GET", ["connections"]), endpoint: "GET /connections")
    }

    public func proxyProviders() async throws(MihomoError) -> ProxyProviderList {
        try decode(
            ProxyProviderList.self, from: await send("GET", ["providers", "proxies"]),
            endpoint: "GET /providers/proxies")
    }

    public func ruleProviders() async throws(MihomoError) -> RuleProviderList {
        try decode(
            RuleProviderList.self, from: await send("GET", ["providers", "rules"]),
            endpoint: "GET /providers/rules")
    }

    /// A delay test can outlast the client's own timeout, so the request waits for it too.
    public func delay(of proxy: String, url: String, timeout: Duration) async throws(MihomoError) -> ProxyDelay {
        let data = try await send(
            "GET", ["proxies", proxy, "delay"],
            query: ["url": url, "timeout": String(Self.milliseconds(timeout))], extraTime: timeout)
        return try decode(ProxyDelay.self, from: data, endpoint: "GET /proxies/{name}/delay")
    }

    /// A delay test can outlast the client's own timeout, so the request waits for it too.
    public func groupDelay(of group: String, url: String, timeout: Duration) async throws(MihomoError)
        -> GroupDelays
    {
        let data = try await send(
            "GET", ["group", group, "delay"],
            query: ["url": url, "timeout": String(Self.milliseconds(timeout))], extraTime: timeout)
        return try decode(GroupDelays.self, from: data, endpoint: "GET /group/{name}/delay")
    }

    public func loadConfiguration(_ yaml: String) async throws(MihomoError) {
        _ = try await send("PUT", ["configs"], query: ["force": "true"], body: ["payload": yaml])
    }

    public func closeAllConnections() async throws(MihomoError) {
        _ = try await send("DELETE", ["connections"])
    }

    /// Sends one request and returns the body of a 2xx answer. `path` holds the segments, each
    /// percent-encoded on its own, so a `/` in a proxy name stays part of the name. A delay test
    /// raises its own timeout by `extraTime`, so the request outlives the test.
    private func send(
        _ method: String, _ path: [String], query: [String: String] = [:], body: [String: String]? = nil,
        extraTime: Duration = .zero
    ) async throws(MihomoError) -> Data {
        var request = URLRequest(url: url(path, query: query))
        request.httpMethod = method
        request.timeoutInterval = Self.seconds(timeout + extraTime)
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        if let body {
            do {
                request.httpBody = try JSONEncoder().encode(body)
            } catch {
                preconditionFailure("a [String: String] always encodes: \(error)")
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw .timedOut
        } catch {
            throw .unreachable(error.localizedDescription)
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw .unreachable("the answer was not HTTP")
        }
        switch status {
        case 200..<300:
            return data
        case 401:
            throw .unauthorized
        default:
            // An error body that is not the core's {"message": …} still leaves the status.
            let message = try? JSONDecoder().decode(ControllerMessage.self, from: data).message
            throw .rejected(status: status, message: message)
        }
    }

    private func decode<Value: Decodable>(
        _ type: Value.Type, from data: Data, endpoint: String
    ) throws(MihomoError) -> Value {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw .malformed(endpoint: endpoint, problem: String(describing: error))
        }
    }

    private func url(_ path: [String], query: [String: String]) -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(port)
        components.percentEncodedPath = path.map { "/" + Self.encode($0) }.joined()
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else {
            preconditionFailure("an encoded path on 127.0.0.1 always forms a URL: \(components)")
        }
        return url
    }

    /// A `Duration` as the seconds `URLRequest` and `URLSessionConfiguration` take.
    private static func seconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }

    /// A `Duration` as the milliseconds a delay query's `timeout` takes.
    private static func milliseconds(_ duration: Duration) -> Int {
        Int(seconds(duration) * 1000)
    }

    private static let segmentCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    private static func encode(_ segment: String) -> String {
        guard let encoded = segment.addingPercentEncoding(withAllowedCharacters: segmentCharacters) else {
            preconditionFailure("a Swift string is valid Unicode, so it always percent-encodes")
        }
        return encoded
    }
}
