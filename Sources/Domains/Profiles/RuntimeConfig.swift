import Foundation

/// How the core routes traffic: by the profile's rules, all through the selected proxy, or
/// all direct.
public enum ProxyMode: String, Sendable, CaseIterable {
    case rule, global, direct
}

/// TUN settings Mew composes into the runtime configuration when TUN is enabled.
public struct TUNSettings: Sendable, Equatable {
    public var enabled: Bool
    public var routeExcludeAddresses: [String]

    public init(enabled: Bool, routeExcludeAddresses: [String] = []) {
        self.enabled = enabled
        self.routeExcludeAddresses = routeExcludeAddresses
    }
}

/// Mew's settings that the composer writes over every subscription.
public struct ComposerSettings: Sendable, Equatable {
    public var mixedPort: Int
    public var controllerPort: Int
    public var mode: ProxyMode
    public var tun: TUNSettings?

    public init(
        mixedPort: Int,
        controllerPort: Int,
        mode: ProxyMode,
        tun: TUNSettings? = nil
    ) {
        self.mixedPort = mixedPort
        self.controllerPort = controllerPort
        self.mode = mode
        self.tun = tun
    }
}

/// The configuration handed to the core, and every key Mew changed on the way.
public struct RuntimeConfig: Sendable, Equatable {
    public let yaml: Data
    public let overrides: [Override]
    public let usesFakeIP: Bool

    public init(yaml: Data, overrides: [Override], usesFakeIP: Bool = false) {
        self.yaml = yaml
        self.overrides = overrides
        self.usesFakeIP = usesFakeIP
    }
}

/// One key Mew wrote: what the subscription said and what Mew wrote instead, as YAML text.
public struct Override: Sendable, Equatable {
    /// Mapping keys from the root, for example `["ntp", "write-to-system"]`. Provider names
    /// may contain dots, so the path is not joined into one string.
    public let keyPath: [String]
    public let original: OriginalValue
    public let written: String
    public let reason: OverrideReason

    public init(keyPath: [String], original: OriginalValue, written: String, reason: OverrideReason) {
        self.keyPath = keyPath
        self.original = original
        self.written = written
        self.reason = reason
    }
}

/// What the subscription said for a key Mew wrote. The list may reach logs, so keys that can
/// hold credentials (inbound users, passwords) never carry their value.
public enum OriginalValue: Sendable, Equatable {
    case absent
    case value(String)
    case withheld
}

public enum OverrideReason: Sendable, Equatable {
    /// The subscription's ports describe its author's machine; Mew listens on its own mixed port.
    case listenOnMewPort
    /// The controller listens on loopback only.
    case controllerOnLoopback
    /// A unix controller checks no secret, and a web dashboard is not part of Mew.
    case noOtherController
    /// Extra inbound servers bind where the subscription says.
    case noExtraInbound
    /// The subscription may keep NTP time for the core, never set the Mac's clock.
    case keepSystemClock
    /// The subscription cannot widen who connects to the core.
    case loopbackOnly
    /// The subscription's password would lock out this Mac's apps.
    case noSubscriptionAuthentication
    /// Mew's mode switch.
    case modeFromMew
    /// Mew's default when the subscription does not say: look up apps only for rules that need them.
    case defaultProcessLookup
    /// Mew raises the log level through the controller at run time.
    case logLevel
    /// Mew remembers the selected nodes; the core writes no cache of them.
    case selectionKeptByMew
    /// Mew's default when the subscription does not say: GEO data updates itself weekly.
    case defaultGeoUpdate
    /// The core serves no DNS to other machines.
    case noDNSServer
    /// TUN stays off until Mew starts the core through its helper.
    case tunOff
    /// TUN is turned on with kernel-managed routing and interface detection.
    case tunOn
    /// Mew's TUN and DNS settings required while TUN mode is enabled.
    case tunDefaults
    /// Bypass routes Mew appends to the subscription's TUN excluded addresses.
    case tunBypassRoutes
    /// The provider's cache is named after its content, inside the subscription's folder.
    case providerCache
}

public enum ProfileComposerError: Error, Equatable, Codable {
    /// The subscription does not parse as YAML. Carries the parser's problem, never the text.
    case notYAML(problem: String, line: Int?)
    case rootNotMapping
    /// `line` counts from 1.
    case duplicateKey(path: [String], line: Int?)
    /// A mapping key that is itself a mapping or a sequence.
    case nonStringKey(path: [String])
    /// A `type: file` provider: its path names a file on the author's machine.
    case fileProvider(section: String, name: String)
    /// The subscription id must be a safe folder name: ASCII letters, digits, `-` and `_`.
    case invalidProfileID(String)
    case unserializable(problem: String)
    /// More YAML nodes than any real subscription has, as an alias bomb expands to.
    case tooLarge(limit: Int)
    /// A merge key (`<<`) whose value is not a mapping or a list of mappings.
    case invalidMerge(path: [String])
    /// A tag the runtime YAML cannot carry: any explicit scalar tag but `!!str` and a plain
    /// `!!merge <<`, and any collection tag but `!!map` and `!!seq`. Carries where it is, never
    /// the value.
    case unsupportedTag(path: [String])
}
