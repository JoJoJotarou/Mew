import Darwin

/// Loopback TCP port availability probe for the root helper (zero third-party dependencies).
public enum HelperLoopback {
    /// Returns `true` when any process listens on or binds `port` on `127.0.0.1`.
    public static func isPortInUse(_ port: UInt16) -> Bool {
        accepts(port) || !bindable(port)
    }

    private static func accepts(_ port: UInt16) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        guard Darwin.fcntl(fd, F_SETFL, Darwin.fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else { return false }
        if connectSocket(fd, port) == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        switch Darwin.poll(&descriptor, 1, 1000) {
        case 0:
            return true
        case 1:
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0 else { return false }
            return socketError == 0
        default:
            return false
        }
    }

    private static func bindable(_ port: UInt16) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { Darwin.close(fd) }
        var on: Int32 = 1
        guard Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            return true
        }
        var address = makeAddress(port)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0 || errno != EADDRINUSE
    }

    private static func connectSocket(_ fd: Int32, _ port: UInt16) -> Int32 {
        var address = makeAddress(port)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private static func makeAddress(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = Darwin.inet_addr("127.0.0.1")
        return address
    }
}
