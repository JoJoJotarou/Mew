/// The core's external controller, over REST. Every call needs the core running with the
/// secret the client was made with.
public protocol MihomoClient: Sendable {
    /// `GET /version`.
    func version() async throws(MihomoError) -> CoreVersion

    /// `PUT /proxies/{group}`: makes `proxy` the group's current pick.
    func select(_ proxy: String, in group: String) async throws(MihomoError)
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
