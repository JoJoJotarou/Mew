/// The core's external controller, over REST. Every call needs the core running with the
/// secret the client was made with.
public protocol MihomoClient: Sendable {
    /// `GET /version`.
    func version() async throws(MihomoError) -> CoreVersion

    /// `PUT /proxies/{group}`: makes `proxy` the group's current pick.
    func select(_ proxy: String, in group: String) async throws(MihomoError)

    /// `DELETE /proxies/{group}`: clears a pinned pick on a `URLTest` or `Fallback` group.
    func unpin(group: String) async throws(MihomoError)

    /// `GET /configs`.
    func configs() async throws(MihomoError) -> CoreConfigs

    /// `PATCH /configs`: updates the core's outbound mode (`rule`, `global`, `direct`).
    func setMode(_ mode: String) async throws(MihomoError)

    /// PATCH acknowledges the request even when the interface fails. Read back `configs()` afterwards.
    func setTUNEnabled(_ enabled: Bool) async throws(MihomoError)

    /// `GET /proxies`.
    func proxies() async throws(MihomoError) -> ProxySnapshot

    /// `GET /proxies/{name}`.
    func proxy(named name: String) async throws(MihomoError) -> ProxyNode

    /// `GET /rules`.
    func rules() async throws(MihomoError) -> RuleList

    /// `GET /connections`.
    func connections() async throws(MihomoError) -> ConnectionSnapshot

    /// `GET /providers/proxies`.
    func proxyProviders() async throws(MihomoError) -> ProxyProviderList

    /// `GET /providers/rules`.
    func ruleProviders() async throws(MihomoError) -> RuleProviderList

    /// `GET /proxies/{name}/delay?url=…&timeout=<milliseconds>`. `timeout` is the core's own
    /// budget for the test and is capped at 32767 ms, which is all the core accepts.
    func delay(of proxy: String, url: String, timeout: Duration) async throws(MihomoError) -> ProxyDelay

    /// `GET /group/{name}/delay?url=…&timeout=<milliseconds>`. `timeout` is the core's own
    /// budget for the test and is capped at 32767 ms, which is all the core accepts.
    func groupDelay(of group: String, url: String, timeout: Duration) async throws(MihomoError) -> GroupDelays

    /// `PUT /configs?force=true`: loads a whole configuration, replacing the core's current one.
    /// Loading also downloads the providers the configuration names, which can be slow, so
    /// `timeout` is the whole request's budget. A timeout does not mean nothing happened: the
    /// core may already have switched to the new configuration.
    func loadConfiguration(_ yaml: String, timeout: Duration) async throws(MihomoError)

    /// `DELETE /connections`.
    func closeAllConnections() async throws(MihomoError)

    /// `POST /configs/geo`: updates GEO databases in the core's home directory.
    func updateGeoData() async throws(MihomoError)

    /// `PUT /providers/rules/{name}`: refreshes a rule provider.
    func updateRuleProvider(named name: String) async throws(MihomoError)

    /// `PUT /providers/proxies/{name}`: refreshes a proxy provider.
    func updateProxyProvider(named name: String) async throws(MihomoError)

    /// `POST /cache/dns/flush`: clears the core's DNS cache.
    func flushDNSCache() async throws(MihomoError)

    /// `POST /cache/fakeip/flush`: clears the core's Fake-IP pool.
    func flushFakeIPCache() async throws(MihomoError)
}

public enum MihomoError: Error, Equatable {
    /// No HTTP answer: the core is not listening (not started yet, or exited), or the
    /// connection broke. Carries the system's reason.
    case unreachable(String)
    /// No answer within the client's timeout.
    case timedOut
    /// The caller's task was cancelled: the request was dropped, which says nothing about
    /// the core.
    case cancelled
    /// 401: the core runs with another secret.
    case unauthorized
    /// Any other error status, with the core's `message` when it sent one: 404 for an unknown
    /// proxy, 400 for a group that takes no pick, 503 when a delay test cannot connect,
    /// 504 when it times out.
    case rejected(status: Int, message: String?)
    /// A success whose body does not decode: the core sent something this Mew does not know.
    case malformed(endpoint: String, problem: String)
}
