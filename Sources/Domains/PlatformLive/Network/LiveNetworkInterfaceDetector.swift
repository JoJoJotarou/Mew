import Darwin
import Foundation
import Platform
import SystemConfiguration

/// Pure snapshot of a network interface's flags and assigned addresses for read-only VPN classification.
public struct NetworkInterfaceSnapshot: Sendable {
    public let name: String
    public let isUp: Bool
    public let isRunning: Bool
    public let isPointToPoint: Bool
    public let ipv4Addresses: [(address: String, netmask: String?)]
    public let ipv6Addresses: [(address: String, prefixLength: Int?)]

    public init(
        name: String,
        isUp: Bool,
        isRunning: Bool,
        isPointToPoint: Bool,
        ipv4Addresses: [(address: String, netmask: String?)] = [],
        ipv6Addresses: [(address: String, prefixLength: Int?)] = []
    ) {
        self.name = name
        self.isUp = isUp
        self.isRunning = isRunning
        self.isPointToPoint = isPointToPoint
        self.ipv4Addresses = ipv4Addresses
        self.ipv6Addresses = ipv6Addresses
    }
}

/// Strictly read-only detector that inspects active interfaces via `getifaddrs` and `SCDynamicStore`.
public struct LiveNetworkInterfaceDetector: NetworkInterfaceDetector {
    private static let tailscaleSuggestedEntries = [
        "100.64.0.0/10",
        "100.100.100.100/32",
        "fd7a:115c:a1e0::/48",
        "*.ts.net",
    ]

    public init() {}

    public func detectVPNs(excludingInterfaces: Set<String> = []) -> [DetectedVPN] {
        let snapshots = Self.readInterfaceSnapshots()
        let primaryInterface = Self.readPrimaryIPv4Interface()
        return Self.classify(
            snapshots,
            primaryInterface: primaryInterface,
            excludingInterfaces: excludingInterfaces
        )
    }

    /// Classifies interface snapshots into detected VPNs without touching system state.
    public static func classify(
        _ snapshots: [NetworkInterfaceSnapshot],
        primaryInterface: String? = nil,
        excludingInterfaces: Set<String> = []
    ) -> [DetectedVPN] {
        var detected: [DetectedVPN] = []

        for snapshot in snapshots.sorted(by: { $0.name < $1.name }) {
            guard !excludingInterfaces.contains(snapshot.name),
                snapshot.isUp,
                snapshot.isRunning,
                isTunnelInterfaceName(snapshot.name)
            else {
                continue
            }

            let activeIPv4 = snapshot.ipv4Addresses.compactMap { entry -> ParsedIPv4? in
                guard let ip = parseIPv4(entry.address),
                    !isIPv4Loopback(ip),
                    !isIPv4LinkLocal(ip)
                else {
                    return nil
                }
                let prefixLength = entry.netmask.flatMap(ipv4PrefixLength(fromNetmask:))
                return ParsedIPv4(address: ip, prefixLength: prefixLength)
            }

            let activeIPv6 = snapshot.ipv6Addresses.compactMap { entry -> ParsedIPv6? in
                guard let ip = parseIPv6(entry.address),
                    !isIPv6Loopback(ip),
                    !isIPv6LinkLocal(ip)
                else {
                    return nil
                }
                return ParsedIPv6(bytes: ip, prefixLength: entry.prefixLength)
            }

            guard !activeIPv4.isEmpty || !activeIPv6.isEmpty else {
                continue
            }

            let isTailscale =
                snapshot.name.hasPrefix("utun")
                && (activeIPv4.contains { isIPv4CGNAT($0.address) }
                    || activeIPv6.contains { isTailscaleULA($0.bytes) })

            if isTailscale {
                detected.append(
                    DetectedVPN(
                        id: "tailscale:\(snapshot.name)",
                        name: "Tailscale",
                        interfaceName: snapshot.name,
                        kind: .knownPreset(presetID: "tailscale"),
                        suggestedEntries: tailscaleSuggestedEntries
                    )
                )
                continue
            }

            if let classification = classifyNonTailscaleTunnel(
                snapshot: snapshot,
                activeIPv4: activeIPv4,
                activeIPv6: activeIPv6,
                primaryInterface: primaryInterface
            ) {
                detected.append(classification)
            }
        }

        return detected
    }

    private static func classifyNonTailscaleTunnel(
        snapshot: NetworkInterfaceSnapshot,
        activeIPv4: [ParsedIPv4],
        activeIPv6: [ParsedIPv6],
        primaryInterface: String?
    ) -> DetectedVPN? {
        let isPrimary = primaryInterface == snapshot.name
        let hasBenchmarkFakeIP = activeIPv4.contains { isIPv4Benchmark($0.address) }
        let hasNonPrivateIPv4 = activeIPv4.contains { !isIPv4Private($0.address) && !isIPv4CGNAT($0.address) }
        let hasNonULAIPv6 = activeIPv6.contains { !isIPv6ULA($0.bytes) }

        var privateSubnets: [String] = []
        var seenSubnets = Set<String>()
        var hasHostOnlyTunnelAddress = false
        var hasOverbroadRoute = false

        for entry in activeIPv4 {
            if let prefix = entry.prefixLength {
                if prefix < 8 {
                    // Broad masks (e.g. `0.0.0.0/0` or `/1`..`/7`) indicate a global tunnel;
                    // never offer them as a one-click bypass rule.
                    hasOverbroadRoute = true
                } else if prefix < 32, isIPv4Private(entry.address) || isIPv4CGNAT(entry.address) {
                    let cidr = formatIPv4Network(address: entry.address, prefixLength: prefix)
                    if seenSubnets.insert(cidr).inserted {
                        privateSubnets.append(cidr)
                    }
                } else if snapshot.isPointToPoint {
                    hasHostOnlyTunnelAddress = true
                }
            } else if snapshot.isPointToPoint {
                hasHostOnlyTunnelAddress = true
            }
        }

        for entry in activeIPv6 {
            if let prefix = entry.prefixLength {
                if prefix < 16 {
                    hasOverbroadRoute = true
                } else if prefix < 128, isIPv6ULA(entry.bytes) {
                    let cidr = formatIPv6Network(bytes: entry.bytes, prefixLength: prefix)
                    if seenSubnets.insert(cidr).inserted {
                        privateSubnets.append(cidr)
                    }
                } else if snapshot.isPointToPoint {
                    hasHostOnlyTunnelAddress = true
                }
            } else if snapshot.isPointToPoint {
                hasHostOnlyTunnelAddress = true
            }
        }

        if isPrimary || hasBenchmarkFakeIP || hasNonPrivateIPv4 || hasNonULAIPv6 || hasOverbroadRoute
            || (privateSubnets.isEmpty && hasHostOnlyTunnelAddress)
        {
            return DetectedVPN(
                id: "competing:\(snapshot.name)",
                name: snapshot.name,
                interfaceName: snapshot.name,
                kind: .competingGlobalTUN(interfaceName: snapshot.name),
                suggestedEntries: []
            )
        }

        guard !privateSubnets.isEmpty else {
            return nil
        }

        return DetectedVPN(
            id: "subnet:\(snapshot.name)",
            name: snapshot.name,
            interfaceName: snapshot.name,
            kind: .unrecognizedSubnet(interfaceName: snapshot.name, subnets: privateSubnets),
            suggestedEntries: privateSubnets
        )
    }

    // MARK: - Read-only system inspection

    private static func readInterfaceSnapshots() -> [NetworkInterfaceSnapshot] {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        struct Builder {
            var isUp = false
            var isRunning = false
            var isPointToPoint = false
            var ipv4Addresses: [(address: String, netmask: String?)] = []
            var ipv6Addresses: [(address: String, prefixLength: Int?)] = []
        }

        var builders: [String: Builder] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let ifa = current.pointee
            let name = String(cString: ifa.ifa_name)
            let flags = Int32(ifa.ifa_flags)
            var builder = builders[name, default: Builder()]
            builder.isUp = builder.isUp || ((flags & IFF_UP) != 0)
            builder.isRunning = builder.isRunning || ((flags & IFF_RUNNING) != 0)
            builder.isPointToPoint = builder.isPointToPoint || ((flags & IFF_POINTOPOINT) != 0)

            if let addrPointer = ifa.ifa_addr {
                let family = Int32(addrPointer.pointee.sa_family)
                if family == AF_INET {
                    let addr = addrPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    if let addressString = formatIPv4(addr) {
                        var netmaskString: String?
                        if let maskPointer = ifa.ifa_netmask, Int32(maskPointer.pointee.sa_family) == AF_INET {
                            let mask = maskPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                                $0.pointee.sin_addr
                            }
                            netmaskString = formatIPv4(mask)
                        }
                        builder.ipv4Addresses.append((address: addressString, netmask: netmaskString))
                    }
                } else if family == AF_INET6 {
                    let addr = addrPointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                        $0.pointee.sin6_addr
                    }
                    if let addressString = formatIPv6(addr) {
                        var prefixLength: Int?
                        if let maskPointer = ifa.ifa_netmask, Int32(maskPointer.pointee.sa_family) == AF_INET6 {
                            let mask = maskPointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                                $0.pointee.sin6_addr
                            }
                            prefixLength = ipv6PrefixLength(fromMask: mask)
                        }
                        builder.ipv6Addresses.append((address: addressString, prefixLength: prefixLength))
                    }
                }
            }

            builders[name] = builder
            cursor = ifa.ifa_next
        }

        return builders.map { name, builder in
            NetworkInterfaceSnapshot(
                name: name,
                isUp: builder.isUp,
                isRunning: builder.isRunning,
                isPointToPoint: builder.isPointToPoint,
                ipv4Addresses: builder.ipv4Addresses,
                ipv6Addresses: builder.ipv6Addresses
            )
        }
    }

    private static func readPrimaryIPv4Interface() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "com.mew.network-detector" as CFString, nil, nil),
            let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
            let primary = dict["PrimaryInterface"] as? String
        else {
            return nil
        }
        return primary
    }

    // MARK: - Address helpers

    private struct ParsedIPv4 {
        let address: UInt32
        let prefixLength: Int?
    }

    private struct ParsedIPv6 {
        let bytes: [UInt8]
        let prefixLength: Int?
    }

    private static func isTunnelInterfaceName(_ name: String) -> Bool {
        name.hasPrefix("utun") || name.hasPrefix("ppp") || name.hasPrefix("ipsec")
    }

    private static func parseIPv4(_ string: String) -> UInt32? {
        var addr = in_addr()
        guard string.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
            return nil
        }
        return UInt32(bigEndian: addr.s_addr)
    }

    private static func parseIPv6(_ string: String) -> [UInt8]? {
        let clean = string.split(separator: "%", maxSplits: 1).first.map(String.init) ?? string
        var addr = in6_addr()
        guard clean.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else {
            return nil
        }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func ipv4PrefixLength(fromNetmask maskString: String) -> Int? {
        guard let mask = parseIPv4(maskString) else { return nil }
        let inverted = ~mask
        guard (inverted & (inverted &+ 1)) == 0 else { return nil }
        return mask.nonzeroBitCount
    }

    private static func ipv6PrefixLength(fromMask mask: in6_addr) -> Int {
        var mutable = mask
        let bytes = withUnsafeBytes(of: &mutable) { Array($0) }
        var total = 0
        for byte in bytes {
            if byte == 0xFF {
                total += 8
            } else {
                total += (~byte).leadingZeroBitCount
                break
            }
        }
        return total
    }

    private static func formatIPv4(_ addr: in_addr) -> String? {
        var mutable = addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &mutable, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return nil
        }
        return decodeCString(buffer)
    }

    private static func formatIPv6(_ addr: in6_addr) -> String? {
        var mutable = addr
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &mutable, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
            return nil
        }
        return decodeCString(buffer)
    }

    private static func decodeCString(_ buffer: [CChar]) -> String {
        let end = buffer.firstIndex(of: 0) ?? buffer.count
        let utf8 = buffer[..<end].map { UInt8(bitPattern: $0) }
        return String(decoding: utf8, as: UTF8.self)
    }

    private static func formatIPv4Network(address: UInt32, prefixLength: Int) -> String {
        let mask: UInt32 = prefixLength == 0 ? 0 : (~UInt32(0) << (32 - prefixLength))
        let network = address & mask
        let addr = in_addr(s_addr: network.bigEndian)
        let formatted = formatIPv4(addr) ?? ""
        return "\(formatted)/\(prefixLength)"
    }

    private static func formatIPv6Network(bytes: [UInt8], prefixLength: Int) -> String {
        var masked = bytes
        for index in 0..<16 {
            let bitStart = index * 8
            if bitStart >= prefixLength {
                masked[index] = 0
            } else if bitStart + 8 > prefixLength {
                let keepBits = prefixLength - bitStart
                let mask = UInt8(0xFF) << (8 - keepBits)
                masked[index] &= mask
            }
        }
        var addr = in6_addr()
        withUnsafeMutableBytes(of: &addr) { raw in
            raw.copyBytes(from: masked)
        }
        let formatted = formatIPv6(addr) ?? ""
        return "\(formatted)/\(prefixLength)"
    }

    private static func isIPv4Loopback(_ ip: UInt32) -> Bool {
        (ip & 0xFF00_0000) == 0x7F00_0000  // 127.0.0.0/8
    }

    private static func isIPv4LinkLocal(_ ip: UInt32) -> Bool {
        (ip & 0xFFFF_0000) == 0xA9FE_0000  // 169.254.0.0/16
    }

    private static func isIPv4CGNAT(_ ip: UInt32) -> Bool {
        (ip & 0xFFC0_0000) == 0x6440_0000  // 100.64.0.0/10
    }

    private static func isIPv4Benchmark(_ ip: UInt32) -> Bool {
        (ip & 0xFFFE_0000) == 0xC612_0000  // 198.18.0.0/15
    }

    private static func isIPv4Private(_ ip: UInt32) -> Bool {
        (ip & 0xFF00_0000) == 0x0A00_0000  // 10.0.0.0/8
            || (ip & 0xFFF0_0000) == 0xAC10_0000  // 172.16.0.0/12
            || (ip & 0xFFFF_0000) == 0xC0A8_0000  // 192.168.0.0/16
    }

    private static func isIPv6Loopback(_ bytes: [UInt8]) -> Bool {
        bytes == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    }

    private static func isIPv6LinkLocal(_ bytes: [UInt8]) -> Bool {
        bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80  // fe80::/10
    }

    private static func isIPv6ULA(_ bytes: [UInt8]) -> Bool {
        (bytes[0] & 0xFE) == 0xFC  // fc00::/7
    }

    private static func isTailscaleULA(_ bytes: [UInt8]) -> Bool {
        bytes[0] == 0xFD
            && bytes[1] == 0x7A
            && bytes[2] == 0x11
            && bytes[3] == 0x5C
            && bytes[4] == 0xA1
            && bytes[5] == 0xE0  // fd7a:115c:a1e0::/48
    }
}
