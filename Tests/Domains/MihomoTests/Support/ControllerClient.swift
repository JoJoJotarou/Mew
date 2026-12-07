import Foundation
import Network
import os

/// The core's external controller on 127.0.0.1, spoken to the way the app will: REST and
/// WebSocket with a bearer secret.
struct ControllerClient: Sendable {
    struct Response: Sendable {
        let status: Int
        let body: Data
    }

    let port: UInt16
    let secret: String
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // A system proxy (perhaps a running Mew or another core) must not sit in between.
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    /// `path` holds the segments, so a proxy name is percent-encoded like any other.
    func request(
        _ method: String, _ path: [String], query: [String: String] = [:], body: String? = nil,
        secret: String? = nil
    ) async throws -> Response {
        var request = URLRequest(url: try url(scheme: "http", path, query: query))
        request.httpMethod = method
        request.setValue("Bearer \(secret ?? self.secret)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = Data(body.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw ContractError.unexpectedResponse("\(method) /\(path.joined(separator: "/")) got no HTTP response")
        }
        return Response(status: response.statusCode, body: data)
    }

    /// Cancels what is in flight and frees the session, which would otherwise live as long
    /// as the test process.
    func invalidate() {
        session.invalidateAndCancel()
    }

    /// The first `count` messages a WebSocket endpoint sends.
    func messages(_ path: [String], query: [String: String] = [:], count: Int) async throws -> [Data] {
        var request = URLRequest(url: try url(scheme: "ws", path, query: query))
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: request)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }
        // `receive` ignores the task's cancellation, so a quiet endpoint (the log) would keep
        // a cancelled caller, and the task group around it, waiting forever. Cancelling the
        // socket fails the `receive`.
        return try await withTaskCancellationHandler {
            var messages: [Data] = []
            while messages.count < count {
                switch try await task.receive() {
                case .string(let text): messages.append(Data(text.utf8))
                case .data(let data): messages.append(data)
                @unknown default:
                    throw ContractError.unexpectedResponse(
                        "/\(path.joined(separator: "/")) sent an unknown message kind")
                }
            }
            return messages
        } onCancel: {
            task.cancel(with: .normalClosure, reason: nil)
        }
    }

    private func url(scheme: String, _ path: [String], query: [String: String]) throws -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "127.0.0.1"
        components.port = Int(port)
        components.path = "/" + path.joined(separator: "/")
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else {
            throw ContractError.setup("cannot build a URL for /\(path.joined(separator: "/"))")
        }
        return url
    }
}

/// A TCP connection through the core's mixed port (HTTP CONNECT) to 127.0.0.1:`port`, with
/// one HTTP request answered on it. The core tracks it as a connection until `close()`.
///
/// An `NWConnection`, not a `URLSessionStreamTask`: CFNetwork adds a stream task to its
/// session's task list and removes it again on the connection's own queue, not the
/// session's, so opening and closing them while other tasks run on the same session
/// corrupts the heap (SIGABRT in `-[__NSURLSessionLocal addConnectionlessTask:]`).
struct ProxiedConnection: Sendable {
    private let connection: NWConnection

    init(mixedPort: UInt16, to port: UInt16) async throws {
        guard let mixed = NWEndpoint.Port(rawValue: mixedPort) else {
            throw ContractError.setup("\(mixedPort) is not a port")
        }
        let connection = NWConnection(host: "127.0.0.1", port: mixed, using: .tcp)
        self.connection = connection
        // The callbacks below ignore the task's cancellation, so without this a stuck
        // connection would outlive the suite's time limit and keep `swift test` running.
        // Cancelling the connection ends whatever waits on it with an error or a closed stream.
        // That time limit is also the only timeout.
        do {
            try await withTaskCancellationHandler {
                try await Self.start(connection)
                let target = "127.0.0.1:\(port)"
                try await send("CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\r\n")
                let connect = try await readHead()
                guard connect.hasPrefix("HTTP/1.1 200") else {
                    throw ContractError.unexpectedResponse("CONNECT \(target) through the core answered \(connect)")
                }
                try await send("GET /hold HTTP/1.1\r\nHost: \(target)\r\n\r\n")
                let answer = try await readHead()
                guard answer.hasPrefix("HTTP/1.1 204") else {
                    throw ContractError.unexpectedResponse("GET through the core answered \(answer)")
                }
            } onCancel: {
                connection.cancel()
            }
        } catch {
            close()
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    func close() {
        connection.cancel()
    }

    /// Returns once the connection to the mixed port is up; a refused one throws.
    private static func start(_ connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<Void, any Error>?>(initialState: continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: pending.withLock { $0.take() }?.resume()
                case .waiting(let error), .failed(let error): pending.withLock { $0.take() }?.resume(throwing: error)
                case .cancelled: pending.withLock { $0.take() }?.resume(throwing: CancellationError())
                default: break
                }
            }
            connection.start(queue: DispatchQueue(label: "ProxiedConnection"))
        }
    }

    private func send(_ text: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(
                content: Data(text.utf8),
                completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
        }
    }

    /// Reads up to the blank line ending a response head; neither side sends a body.
    private func readHead() async throws -> String {
        var head = Data()
        let end = Data("\r\n\r\n".utf8)
        while head.range(of: end) == nil {
            let (data, isComplete) = try await receive()
            if let data { head.append(data) }
            if isComplete && head.range(of: end) == nil {
                throw ContractError.unexpectedResponse(
                    "the connection closed after \(String(decoding: head, as: UTF8.self))")
            }
        }
        return String(decoding: head, as: UTF8.self)
    }

    private func receive() async throws -> (Data?, Bool) {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: (data, isComplete))
                }
            }
        }
    }
}
