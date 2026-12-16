import Mihomo

/// A controller that never answers: every call waits until its task is cancelled.
struct StalledClient: MihomoClient {
    func version() async throws(MihomoError) -> CoreVersion { try await stall() }
    func select(_ proxy: String, in group: String) async throws(MihomoError) { try await stall() as Void }
    func unpin(group: String) async throws(MihomoError) { try await stall() as Void }
    func configs() async throws(MihomoError) -> CoreConfigs { try await stall() }
    func setMode(_ mode: String) async throws(MihomoError) { try await stall() as Void }
    func setTUNEnabled(_ enabled: Bool) async throws(MihomoError) { try await stall() as Void }
    func proxies() async throws(MihomoError) -> ProxySnapshot { try await stall() }
    func proxy(named name: String) async throws(MihomoError) -> ProxyNode { try await stall() }
    func rules() async throws(MihomoError) -> RuleList { try await stall() }
    func connections() async throws(MihomoError) -> ConnectionSnapshot { try await stall() }
    func proxyProviders() async throws(MihomoError) -> ProxyProviderList { try await stall() }
    func ruleProviders() async throws(MihomoError) -> RuleProviderList { try await stall() }
    func delay(of proxy: String, url: String, timeout: Duration) async throws(MihomoError) -> ProxyDelay {
        try await stall()
    }
    func groupDelay(of group: String, url: String, timeout: Duration) async throws(MihomoError) -> GroupDelays {
        try await stall()
    }
    func loadConfiguration(_ yaml: String, timeout: Duration) async throws(MihomoError) { try await stall() as Void }
    func closeAllConnections() async throws(MihomoError) { try await stall() as Void }
    func updateGeoData() async throws(MihomoError) { try await stall() as Void }
    func updateRuleProvider(named name: String) async throws(MihomoError) { try await stall() as Void }
    func updateProxyProvider(named name: String) async throws(MihomoError) { try await stall() as Void }
    func flushDNSCache() async throws(MihomoError) { try await stall() as Void }
    func flushFakeIPCache() async throws(MihomoError) { try await stall() as Void }

    /// An AsyncStream nothing feeds ends only when the task is cancelled.
    private func stall<Value>() async throws(MihomoError) -> Value {
        let (stream, continuation) = AsyncStream<Never>.makeStream()
        for await _ in stream {}
        continuation.finish()
        throw .cancelled
    }
}
