/// An explicit user choice. Automatic groups' current fastest member is never a saved choice.
public enum ProxySelection: Codable, Equatable, Sendable {
    /// A Selector group's chosen member, including GLOBAL.
    case selected(String)
    /// A URLTest or Fallback group's explicitly fixed member.
    case pinned(String)
    case automatic
}
