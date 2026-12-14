import Foundation
import Mihomo

/// Talks to the core's controller on 127.0.0.1 over HTTP and WebSocket, with the secret Mew
/// started it with.
public final class LiveMihomoClient: MihomoClient, Sendable {
    private let port: UInt16
    let secret: String
    let timeout: Duration
    let session: URLSession
    let clock: any Clock<Duration>

    /// `timeout` bounds each request, and the opening of each stream's connection; `send` sets
    /// it on every request. `clock` times the waits before a stream reconnects.
    public convenience init(
        port: UInt16, secret: String, timeout: Duration = .seconds(5), clock: any Clock<Duration> = ContinuousClock()
    ) {
        let configuration = URLSessionConfiguration.ephemeral
        // The core is on this Mac; a system proxy (perhaps Mew's own) must not sit in between.
        configuration.connectionProxyDictionary = [:]
        self.init(port: port, secret: secret, timeout: timeout, clock: clock, configuration: configuration)
    }

    init(
        port: UInt16,
        secret: String,
        timeout: Duration = .seconds(5),
        clock: any Clock<Duration> = ContinuousClock(),
        configuration: URLSessionConfiguration
    ) {
        self.port = port
        self.secret = secret
        self.timeout = timeout
        self.clock = clock
        session = URLSession(configuration: configuration)
    }

    /// A session keeps its delegate and its connections alive until it is invalidated, so
    /// every client needs this to go away.
    deinit { session.invalidateAndCancel() }

    public func version() async throws(MihomoError) -> CoreVersion {
        try decode(CoreVersion.self, from: await send("GET", ["version"]), endpoint: "GET /version")
    }

    public func select(_ proxy: String, in group: String) async throws(MihomoError) {
        _ = try await send("PUT", ["proxies", group], body: ["name": proxy])
    }

    public func unpin(group: String) async throws(MihomoError) {
        _ = try await send("DELETE", ["proxies", group])
    }

    public func configs() async throws(MihomoError) -> CoreConfigs {
        try decode(CoreConfigs.self, from: await send("GET", ["configs"]), endpoint: "GET /configs")
    }

    public func setMode(_ mode: String) async throws(MihomoError) {
        _ = try await send("PATCH", ["configs"], body: ["mode": mode])
    }

    public func setTUNEnabled(_ enabled: Bool) async throws(MihomoError) {
        _ = try await send("PATCH", ["configs"], body: ["tun": ["enable": enabled]])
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

    public func loadConfiguration(_ yaml: String, timeout: Duration) async throws(MihomoError) {
        // `send` adds `extraTime` to the client's timeout, so the difference makes this
        // request's whole budget the `timeout` the caller asked for.
        _ = try await send(
            "PUT", ["configs"], query: ["force": "true"], body: ["payload": yaml],
            extraTime: timeout - self.timeout)
    }

    public func closeAllConnections() async throws(MihomoError) {
        _ = try await send("DELETE", ["connections"])
    }

    /// Core-side HTTP timeouts in pinned mihomo v1.19.34 (`updater/utils.go` = 90 s,
    /// `resource/vehicle.go` = 20 s) plus headroom so the client does not cut off in-flight downloads.
    static let geoUpdateTimeout: Duration = .seconds(95)
    static let providerUpdateTimeout: Duration = .seconds(30)

    public func updateGeoData() async throws(MihomoError) {
        _ = try await send("POST", ["configs", "geo"], extraTime: max(.zero, Self.geoUpdateTimeout - timeout))
    }

    public func updateRuleProvider(named name: String) async throws(MihomoError) {
        _ = try await send(
            "PUT", ["providers", "rules", name], extraTime: max(.zero, Self.providerUpdateTimeout - timeout))
    }

    public func updateProxyProvider(named name: String) async throws(MihomoError) {
        _ = try await send(
            "PUT", ["providers", "proxies", name], extraTime: max(.zero, Self.providerUpdateTimeout - timeout))
    }

    public func flushDNSCache() async throws(MihomoError) {
        _ = try await send("POST", ["cache", "dns", "flush"])
    }

    public func flushFakeIPCache() async throws(MihomoError) {
        _ = try await send("POST", ["cache", "fakeip", "flush"])
    }

    /// Builds a controller request with per-segment percent-encoding and timeout budget.
    func makeRequest(
        _ method: String, _ path: [String], query: [String: String] = [:], body: (any Encodable)? = nil,
        extraTime: Duration = .zero
    ) -> URLRequest {
        var request = URLRequest(url: url(path, query: query))
        request.httpMethod = method
        request.timeoutInterval = Self.seconds(timeout + extraTime)
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        if let body {
            do {
                request.httpBody = try JSONEncoder().encode(body)
            } catch {
                preconditionFailure("invalid controller request: \(error)")
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// Sends one request and returns the body of a 2xx answer. `path` holds the segments, each
    /// percent-encoded on its own, so a `/` in a proxy name stays part of the name. `extraTime`
    /// is added to the client's timeout: a delay test raises it to outlive the test, and a
    /// caller with a whole budget of its own passes the difference, which may be negative.
    private func send(
        _ method: String, _ path: [String], query: [String: String] = [:], body: (any Encodable)? = nil,
        extraTime: Duration = .zero
    ) async throws(MihomoError) -> Data {
        let request = makeRequest(method, path, query: query, body: body, extraTime: extraTime)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw .timedOut
        } catch {
            // A request dropped by cancellation arrives as `URLError.cancelled`, sometimes
            // wrapped; that is the caller's doing, not the core's.
            if (error as? URLError)?.code == .cancelled || error is CancellationError || Task.isCancelled {
                throw .cancelled
            }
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

    func decode<Value: Decodable>(
        _ type: Value.Type, from data: Data, endpoint: String
    ) throws(MihomoError) -> Value {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch let error as DecodingError {
            throw .malformed(endpoint: endpoint, problem: Self.problem(error))
        } catch {
            throw .malformed(endpoint: endpoint, problem: String(describing: error))
        }
    }

    /// The description alone, never `String(describing: error)`: a decoding error's coding
    /// path holds proxy and provider names from the user's subscription, and this message
    /// reaches the log.
    private static func problem(_ error: DecodingError) -> String {
        switch error {
        case .dataCorrupted(let context): return context.debugDescription
        case .keyNotFound(_, let context): return context.debugDescription
        case .typeMismatch(_, let context): return context.debugDescription
        case .valueNotFound(_, let context): return context.debugDescription
        @unknown default: return String(describing: error)
        }
    }

    /// `scheme` is `http` for a request, `ws` for a stream.
    func url(_ path: [String], query: [String: String], scheme: String = "http") -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "127.0.0.1"
        components.port = Int(port)
        components.percentEncodedPath = path.map { "/" + Self.encode($0) }.joined()
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            // URLComponents leaves a `+` as it is, and the core reads a raw `+` in a query as
            // a space; a test URL with a `+` would reach it as a different URL.
            components.percentEncodedQuery = components.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else {
            preconditionFailure("an encoded path on 127.0.0.1 always forms a URL: \(components)")
        }
        return url
    }

    /// A `Duration` as the seconds `URLRequest` and `URLSessionConfiguration` take.
    static func seconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }

    /// A `Duration` as the milliseconds a delay query's `timeout` takes, in integers only, and
    /// clamped to what the core reads: it takes the value as an int16, so 32768 would be an
    /// invalid body. A huge `Duration` therefore cannot overflow.
    private static func milliseconds(_ duration: Duration) -> Int {
        // Checked on the whole value: a negative fraction of a second has 0 seconds and
        // negative attoseconds.
        guard duration > .zero else { return 0 }
        let (seconds, attoseconds) = duration.components
        // 32 s is the largest whole second that fits the limit; this also keeps the
        // multiplication below from overflowing.
        guard seconds <= limitMilliseconds / 1000 else { return limitMilliseconds }
        let milliseconds = seconds * 1000 + attoseconds / 1_000_000_000_000_000
        return min(Int(milliseconds), limitMilliseconds)
    }

    /// The largest `timeout` the core takes: an int16, as milliseconds.
    private static let limitMilliseconds = 32_767

    private static let segmentCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    /// Each segment is percent-encoded once. Known limit: a name that itself holds a valid
    /// `%XX` sequence (`a%2Fb`) is not found (404 in practice), because Go drops the raw path
    /// when its raw and default encodings are equal and the core then decodes once more. Real
    /// subscriptions hardly ever name a node that way.
    private static func encode(_ segment: String) -> String {
        guard let encoded = segment.addingPercentEncoding(withAllowedCharacters: segmentCharacters) else {
            preconditionFailure("a Swift string is valid Unicode, so it always percent-encodes")
        }
        return encoded
    }
}
