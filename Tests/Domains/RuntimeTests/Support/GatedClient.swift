import Darwin
import Foundation
import Mihomo
import Testing
import os

/// A client whose first `version()` lets a stand-in supervisor start the core (it opens the
/// FIFO `go`, which the supervisor waits to read), then answers only once the core has made
/// its forwarding `marker`. So the core starts and becomes ready within the start's first
/// round of checks. Every call goes on to `inner`.
struct GatedClient: MihomoClient {
    let inner: any MihomoClient
    let go: URL
    let marker: URL
    private let opened = OSAllocatedUnfairLock(initialState: false)

    init(_ inner: any MihomoClient, go: URL, marker: URL) {
        self.inner = inner
        self.go = go
        self.marker = marker
    }

    func version() async throws(MihomoError) -> CoreVersion {
        // Only once: a second open of the FIFO would wait for a reader that never comes.
        let first = opened.withLock { done in
            defer { done = true }
            return !done
        }
        if first {
            let (go, marker) = (go, marker)
            await Self.onItsOwnThread {
                let fd = open(go.path, O_WRONLY)
                guard fd >= 0 else {
                    Issue.record("cannot open \(go.path): errno \(errno)")
                    return
                }
                close(fd)
                if !Support.appears(marker, within: 10) { Issue.record("the core made no \(marker.path)") }
            }
        }
        return try await inner.version()
    }

    func select(_ proxy: String, in group: String) async throws(MihomoError) {
        try await inner.select(proxy, in: group)
    }
    func unpin(group: String) async throws(MihomoError) {
        try await inner.unpin(group: group)
    }
    func configs() async throws(MihomoError) -> CoreConfigs { try await inner.configs() }
    func setMode(_ mode: String) async throws(MihomoError) { try await inner.setMode(mode) }
    func setTUNEnabled(_ enabled: Bool) async throws(MihomoError) { try await inner.setTUNEnabled(enabled) }
    func proxies() async throws(MihomoError) -> ProxySnapshot { try await inner.proxies() }
    func proxy(named name: String) async throws(MihomoError) -> ProxyNode { try await inner.proxy(named: name) }
    func rules() async throws(MihomoError) -> RuleList { try await inner.rules() }
    func connections() async throws(MihomoError) -> ConnectionSnapshot { try await inner.connections() }
    func proxyProviders() async throws(MihomoError) -> ProxyProviderList { try await inner.proxyProviders() }
    func ruleProviders() async throws(MihomoError) -> RuleProviderList { try await inner.ruleProviders() }
    func delay(of proxy: String, url: String, timeout: Duration) async throws(MihomoError) -> ProxyDelay {
        try await inner.delay(of: proxy, url: url, timeout: timeout)
    }
    func groupDelay(of group: String, url: String, timeout: Duration) async throws(MihomoError) -> GroupDelays {
        try await inner.groupDelay(of: group, url: url, timeout: timeout)
    }
    func loadConfiguration(_ yaml: String, timeout: Duration) async throws(MihomoError) {
        try await inner.loadConfiguration(yaml, timeout: timeout)
    }
    func closeAllConnections() async throws(MihomoError) { try await inner.closeAllConnections() }
    func updateGeoData() async throws(MihomoError) { try await inner.updateGeoData() }
    func updateRuleProvider(named name: String) async throws(MihomoError) {
        try await inner.updateRuleProvider(named: name)
    }
    func updateProxyProvider(named name: String) async throws(MihomoError) {
        try await inner.updateProxyProvider(named: name)
    }
    func flushDNSCache() async throws(MihomoError) { try await inner.flushDNSCache() }
    func flushFakeIPCache() async throws(MihomoError) { try await inner.flushFakeIPCache() }

    /// Runs `work`, which blocks, on a thread of its own rather than one of the concurrency
    /// pool's.
    private static func onItsOwnThread(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Thread.detachNewThread {
                work()
                continuation.resume()
            }
        }
    }
}
