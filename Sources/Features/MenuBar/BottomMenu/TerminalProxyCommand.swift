import Foundation

/// Builds the shell command copied by "Copy Terminal Proxy Command".
public enum TerminalProxyCommand {
    /// Returns POSIX shell export variables for the active or configured `mixedPort`,
    /// including `no_proxy` so loopback addresses bypass the proxy.
    public static func command(mixedPort: UInt16) -> String {
        let port = Int(mixedPort)
        return
            "export https_proxy=http://127.0.0.1:\(port) http_proxy=http://127.0.0.1:\(port) all_proxy=socks5://127.0.0.1:\(port) no_proxy=localhost,127.0.0.1,::1"
    }
}
