import Foundation
import Network
import os

/// A TCP relay on 127.0.0.1 to another port there. `events` reports each connection it
/// carries opening and closing, so a test sees a client close a connection it cannot reach.
final class TCPRelay: Sendable {
    enum Event: Equatable, Sendable {
        case opened
        case closed
    }

    let port: UInt16
    let events: AsyncStream<Event>
    private let listener: NWListener
    private let report: AsyncStream<Event>.Continuation

    init(to target: UInt16) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "TCPRelay")
        let (events, report) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .unbounded)
        listener.newConnectionHandler = { inbound in
            guard let port = NWEndpoint.Port(rawValue: target) else {
                preconditionFailure("\(target) is a port number")
            }
            let outbound = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
            let open = OSAllocatedUnfairLock(initialState: true)
            // Either side ending ends both, once.
            let close: @Sendable () -> Void = {
                guard
                    open.withLock({ open in
                        defer { open = false }
                        return open
                    })
                else { return }
                inbound.cancel()
                outbound.cancel()
                report.yield(.closed)
            }
            report.yield(.opened)
            inbound.start(queue: queue)
            outbound.start(queue: queue)
            Self.pipe(from: inbound, to: outbound, close: close)
            Self.pipe(from: outbound, to: inbound, close: close)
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
            throw ContractError.setup("the relay has no port")
        }
        self.listener = listener
        self.port = port
        self.events = events
        self.report = report
    }

    deinit {
        listener.cancel()
        report.finish()
    }

    /// Waits for the next `event`, skipping others; false when the relay is gone first.
    func next(_ event: Event) async -> Bool {
        await events.first { $0 == event } != nil
    }

    private static func pipe(from source: NWConnection, to sink: NWConnection, close: @escaping @Sendable () -> Void) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                sink.send(content: data, completion: .contentProcessed { if $0 != nil { close() } })
            }
            if isComplete || error != nil {
                close()
            } else {
                pipe(from: source, to: sink, close: close)
            }
        }
    }
}
