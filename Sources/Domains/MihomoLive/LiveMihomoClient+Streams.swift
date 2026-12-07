import Foundation
import Mihomo

extension LiveMihomoClient: MihomoStreams {
    public func traffic() -> MihomoStream<TrafficSample> {
        stream(["traffic"])
    }

    public func memory() -> MihomoStream<MemorySample> {
        stream(["memory"])
    }

    public func connections(interval: Duration) -> MihomoStream<ConnectionSnapshot> {
        let clamped = max(interval, .milliseconds(1))
        let (seconds, attoseconds) = clamped.components
        // Whole milliseconds; a day is far beyond any interval worth asking for.
        let milliseconds = min(seconds, 86_400) * 1000 + attoseconds / 1_000_000_000_000_000
        return stream(["connections"], query: ["interval": String(milliseconds)])
    }

    public func logs(level: LogMessage.Level) -> MihomoStream<LogMessage> {
        let name =
            switch level {
            case .debug: "debug"
            case .info: "info"
            case .warning: "warning"
            case .error: "error"
            case .other(let name): name
            }
        return stream(["logs"], query: ["level": name])
    }

    /// The stream keeps this client, and so its session, alive while it is iterated.
    private func stream<Message: Decodable & Sendable>(_ path: [String], query: [String: String] = [:])
        -> MihomoStream<Message>
    {
        MihomoStream(clock: clock) { [self] in connection(path, query: query) }
    }

    /// One WebSocket connection: each message decoded, until the socket fails or the consumer
    /// stops, which cancels the socket.
    private func connection<Message: Decodable & Sendable>(_ path: [String], query: [String: String])
        -> AsyncThrowingStream<Message, any Error>
    {
        var request = URLRequest(url: url(path, query: query, scheme: "ws"))
        request.timeoutInterval = Self.seconds(timeout)
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        let socket = session.webSocketTask(with: request)
        let endpoint = "WS /\(path.joined(separator: "/"))"

        let (messages, continuation) = AsyncThrowingStream.makeStream(
            of: Message.self, bufferingPolicy: .bufferingNewest(64))
        let reader = Task {
            do throws(MihomoError) {
                while !Task.isCancelled {
                    let data = try await Self.receive(from: socket, endpoint: endpoint)
                    continuation.yield(try decode(Message.self, from: data, endpoint: endpoint))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        // Set before resuming the socket, so every ending closes the socket and cancels the
        // reader: the consumer stopping, and the reader finishing on a decode error while the
        // socket is still open. A cancelled socket fails `receive`, which ends the reader.
        continuation.onTermination = { _ in
            reader.cancel()
            socket.cancel(with: .goingAway, reason: nil)
        }
        socket.resume()
        return messages
    }

    private static func receive(from socket: URLSessionWebSocketTask, endpoint: String) async throws(MihomoError)
        -> Data
    {
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await socket.receive()
        } catch {
            // A refused handshake fails like a dropped connection; only its answer tells them
            // apart. After a handshake the answer stays 101.
            if let status = (socket.response as? HTTPURLResponse)?.statusCode, status != 101 {
                throw status == 401 ? .unauthorized : .rejected(status: status, message: nil)
            }
            switch (error as? URLError)?.code {
            case .timedOut?: throw .timedOut
            case .cancelled?: throw .cancelled
            default: throw .unreachable(error.localizedDescription)
            }
        }
        switch message {
        case .string(let text): return Data(text.utf8)
        case .data(let data): return data
        @unknown default: throw .malformed(endpoint: endpoint, problem: "a message of a kind this Mew does not know")
        }
    }
}
