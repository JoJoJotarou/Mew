/// The `{"message": …}` body mihomo answers with an error status, such as `GET /version` without
/// the secret or `GET /proxies/{name}` for a proxy it does not know.
public struct ControllerMessage: Equatable, Sendable, Decodable {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}
