import Foundation
import Mihomo

/// Talks to the core's controller on 127.0.0.1 over HTTP, with the secret Mew started it with.
public struct LiveMihomoClient: MihomoClient {
    private let port: UInt16
    private let secret: String
    private let session: URLSession

    /// `timeout` bounds each request.
    public init(port: UInt16, secret: String, timeout: Duration = .seconds(5)) {
        self.port = port
        self.secret = secret
        let configuration = URLSessionConfiguration.ephemeral
        // The core is on this Mac; a system proxy (perhaps Mew's own) must not sit in between.
        configuration.connectionProxyDictionary = [:]
        let (seconds, attoseconds) = timeout.components
        configuration.timeoutIntervalForRequest = Double(seconds) + Double(attoseconds) / 1e18
        session = URLSession(configuration: configuration)
    }

    public func version() async throws(MihomoError) -> CoreVersion {
        try decode(CoreVersion.self, from: await send("GET", ["version"]), endpoint: "GET /version")
    }

    public func select(_ proxy: String, in group: String) async throws(MihomoError) {
        _ = try await send("PUT", ["proxies", group], body: ["name": proxy])
    }

    /// Sends one request and returns the body of a 2xx answer. `path` holds the segments, each
    /// percent-encoded on its own, so a `/` in a proxy name stays part of the name.
    private func send(
        _ method: String, _ path: [String], query: [String: String] = [:], body: [String: String]? = nil
    ) async throws(MihomoError) -> Data {
        var request = URLRequest(url: url(path, query: query))
        request.httpMethod = method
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

    private static let segmentCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    private static func encode(_ segment: String) -> String {
        guard let encoded = segment.addingPercentEncoding(withAllowedCharacters: segmentCharacters) else {
            preconditionFailure("a Swift string is valid Unicode, so it always percent-encodes")
        }
        return encoded
    }
}
