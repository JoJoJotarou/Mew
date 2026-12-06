import Foundation
import Network
import os

/// The test's own HTTP endpoint on 127.0.0.1: every request gets `204 No Content`, and a
/// connection stays open until the client closes it. Delay tests and connections through
/// the core aim here, so nothing leaves the machine.
///
/// With `hangingUp`, it closes each connection at once instead: the unreachable endpoint.
/// A port nothing listens on could be taken by another process mid-test, and macOS drops
/// connections to a port bound without listening, so they would time out.
final class LocalHTTPServer: Sendable {
    let port: UInt16
    private let listener: NWListener

    init(hangingUp: Bool = false) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "LocalHTTPServer")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            if hangingUp {
                connection.cancel()
            } else {
                Self.serve(connection, pending: Data())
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
    }

    deinit { listener.cancel() }

    private static func serve(_ connection: NWConnection, pending: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            var buffer = pending + (data ?? Data())
            let end = Data("\r\n\r\n".utf8)
            while let range = buffer.range(of: end) {
                buffer.removeSubrange(..<range.upperBound)
                connection.send(
                    content: Data("HTTP/1.1 204 No Content\r\n\r\n".utf8), completion: .contentProcessed { _ in })
            }
            if isComplete || error != nil {
                connection.cancel()
            } else {
                serve(connection, pending: buffer)
            }
        }
    }
}
