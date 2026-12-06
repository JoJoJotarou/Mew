/// The core's external controller, over REST. Every call needs the core running with the
/// secret the client was made with.
public protocol MihomoClient: Sendable {
    /// `GET /version`.
    func version() async throws(MihomoError) -> CoreVersion

    /// `PUT /proxies/{group}`: makes `proxy` the group's current pick.
    func select(_ proxy: String, in group: String) async throws(MihomoError)

    /// `GET /configs`.
    func configs() async throws(MihomoError) -> CoreConfigs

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

    /// `GET /proxies/{name}/delay?url=…&timeout=<milliseconds>`.
    func delay(of proxy: String, url: String, timeout: Duration) async throws(MihomoError) -> ProxyDelay

    /// `GET /group/{name}/delay?url=…&timeout=<milliseconds>`.
    func groupDelay(of group: String, url: String, timeout: Duration) async throws(MihomoError) -> GroupDelays

    /// `PUT /configs?force=true`: loads a whole configuration, replacing the core's current one.
    func loadConfiguration(_ yaml: String) async throws(MihomoError)

    /// `DELETE /connections`.
    func closeAllConnections() async throws(MihomoError)
}

public enum MihomoError: Error, Equatable {
    /// No HTTP answer: the core is not listening (not started yet, or exited), or the
    /// connection broke. Carries the system's reason.
    case unreachable(String)
    /// No answer within the client's timeout.
    case timedOut
    /// 401: the core runs with another secret.
    case unauthorized
    /// Any other error status, with the core's `message` when it sent one: 404 for an unknown
    /// proxy, 400 for a group that takes no pick, 503 for a failed delay test.
    case rejected(status: Int, message: String?)
    /// A success whose body does not decode: the core sent something this Mew does not know.
    case malformed(endpoint: String, problem: String)
}
