import Darwin

/// Blocking checks of TCP ports on 127.0.0.1; run them off the actor.
enum Loopback {
    /// Whether any program holds `port`: one listens (on 127.0.0.1 or every address), or a
    /// socket is bound there. The core sets SO_REUSEADDR like this bind does, so a port left
    /// in TIME_WAIT by the last core counts as free. Anything the check itself cannot do
    /// counts as free and is left to the core's own bind.
    static func isTaken(_ port: UInt16) -> Bool {
        connectCheck(port, timeoutMilliseconds: 1000, onTimeout: true) || !bindable(port)
    }

    /// Whether a listener on 127.0.0.1:`port` accepts a TCP connection within
    /// `timeoutMilliseconds`. Quietly returns `false` on `ECONNREFUSED` or timeout.
    static func isAccepting(_ port: UInt16, timeoutMilliseconds: Int32 = 100) -> Bool {
        connectCheck(port, timeoutMilliseconds: timeoutMilliseconds, onTimeout: false)
    }

    /// Allocates an available ephemeral TCP port on 127.0.0.1 other than `excludedPort`
    /// by binding port `0`, reading the assigned port via `getsockname`, and closing the socket.
    static func allocateAvailablePort(excluding excludedPort: UInt16) -> UInt16? {
        for _ in 0..<8 {
            if let port = bindEphemeralPort(), port > 0, port != excludedPort {
                return port
            }
        }
        return nil
    }

    /// Whether the mixed listener on `port` answers a SOCKS5 greeting offering no
    /// authentication with "version 5, no authentication", each step within `limit`.
    static func handshakesSOCKS5(_ port: UInt16, within limit: Duration) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let (seconds, attoseconds) = limit.components
        var timeout = timeval(tv_sec: Int(seconds), tv_usec: Int32(attoseconds / 1_000_000_000_000))
        var on: Int32 = 1
        // Without SO_NOSIGPIPE, a core that closes the connection first would end the app.
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
            connect(fd, port) == 0
        else { return false }
        let greeting: [UInt8] = [5, 1, 0]
        guard send(fd, greeting, greeting.count, 0) == greeting.count else { return false }
        var answer = [UInt8](repeating: 0, count: 2)
        return recv(fd, &answer, answer.count, MSG_WAITALL) == answer.count && answer == [5, 0]
    }

    /// Connects non-blockingly to 127.0.0.1:`port` and polls up to `timeoutMilliseconds`.
    /// Returns `onTimeout` when `poll` times out (`0`), retrying `EINTR` within the deadline.
    private static func connectCheck(_ port: UInt16, timeoutMilliseconds: Int32, onTimeout: Bool) -> Bool {
        guard port != 0 else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }

        var connectResult: Int32 = -1
        repeat {
            connectResult = connect(fd, port)
        } while connectResult < 0 && errno == EINTR
        if connectResult == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        let deadlineNs =
            clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            &+ UInt64(max(timeoutMilliseconds, 0)) * 1_000_000
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        while true {
            let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let remainingMs: Int32
            if nowNs >= deadlineNs {
                remainingMs = 0
            } else {
                let remainingNs = deadlineNs - nowNs
                remainingMs = Int32(min((remainingNs + 999_999) / 1_000_000, UInt64(Int32.max)))
            }
            let pollResult = poll(&descriptor, 1, remainingMs)
            if pollResult < 0 {
                if errno == EINTR { continue }
                return false
            }
            switch pollResult {
            case 0: return onTimeout
            case 1:
                var error: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 else { return false }
                return error == 0
            default: return false
            }
        }
    }

    private static func bindEphemeralPort() -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = address(0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound else { return nil }
        return UInt16(bigEndian: address.sin_port)
    }

    private static func bindable(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { close(fd) }
        var on: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            return true
        }
        var address = address(port)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0 || errno != EADDRINUSE
    }

    private static func connect(_ fd: Int32, _ port: UInt16) -> Int32 {
        var address = address(port)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private static func address(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }
}
