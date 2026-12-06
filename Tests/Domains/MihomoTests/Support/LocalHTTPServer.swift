import Foundation
import Network
import os

/// The test's own HTTP endpoint on 127.0.0.1: every request gets `204 No Content`, and a
/// connection stays open until the client closes it. Delay tests and connections through
/// the core aim here, so nothing leaves the machine. `requests` hands out the request line
/// of every answer, so a test can see what arrived.
///
/// With `hangingUp`, it closes each connection at once instead: the unreachable endpoint.
/// A port nothing listens on could be taken by another process mid-test, and macOS drops
/// connections to a port bound without listening, so they would time out. With `holding`,
/// it records each request and never answers, so the core's delay test hangs.
final class LocalHTTPServer: Sendable {
    let port: UInt16
    /// Each request line, in the order the server answers them.
    let requests: AsyncStream<String>
    private let listener: NWListener

    init(hangingUp: Bool = false, holding: Bool = false) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "LocalHTTPServer")
        let (requests, recorded) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .unbounded)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            if hangingUp {
                connection.cancel()
            } else {
                Self.serve(
                    connection, pending: Data(), answering: !holding,
                    recording: { _ = recorded.yield($0) })
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<Void, any Error>?>(initialState: continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: pending.withLock { $0.take() }?.resume()
                case .failed(let error): pending.withLock { $0.take() }?.resume(throwing: error)
                case .cancelled: pending.withLock { $0.take() }?.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.start(queue: queue)
        }
        guard let port = listener.port?.rawValue else {
            listener.cancel()
            throw ContractError.setup("the local HTTP server has no port")
        }
        self.listener = listener
        self.port = port
        self.requests = requests
    }

    deinit { listener.cancel() }

    /// The first request line the server answered that holds `text`, waiting on `requests`
    /// until one arrives; nil when the stream ends.
    func firstRequest(containing text: String) async -> String? {
        var lines = requests.makeAsyncIterator()
        while let line = await lines.next() {
            if line.contains(text) { return line }
        }
        return nil
    }

    private static func serve(
        _ connection: NWConnection, pending: Data, answering: Bool,
        recording record: @escaping @Sendable (String) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            var buffer = pending + (data ?? Data())
            let end = Data("\r\n\r\n".utf8)
            while let range = buffer.range(of: end) {
                let head = buffer[..<range.upperBound]
                if let lineEnd = head.range(of: Data("\r\n".utf8)) {
                    record(String(decoding: head[..<lineEnd.lowerBound], as: UTF8.self))
                }
                buffer.removeSubrange(..<range.upperBound)
                if answering {
                    connection.send(
                        content: Data("HTTP/1.1 204 No Content\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                }
            }
            if isComplete || error != nil {
                connection.cancel()
            } else {
                serve(connection, pending: buffer, answering: answering, recording: record)
            }
        }
    }
}
