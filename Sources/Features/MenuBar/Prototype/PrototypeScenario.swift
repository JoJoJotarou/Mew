/// The panel states the prototype can show until mihomo reports real ones. Debug builds
/// switch between them from Settings and the panel's keyboard; release builds stay `.normal`.
public enum PrototypeScenario: String, CaseIterable, Sendable {
    case normal
    case updateAvailable
    case portConflict
    case tunPendingApproval
    /// A large provider: 22 groups, about 40 nodes and 8 subscriptions.
    case manyGroups
    /// Connections open, nothing moving.
    case idle
    #if DEBUG
        /// A provider far larger than any real one, for measuring the lists (`StressData`).
        case stress
    #endif
}
