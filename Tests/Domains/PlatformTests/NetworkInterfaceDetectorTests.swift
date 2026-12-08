import Platform
import PlatformLive
import Testing

struct NetworkInterfaceDetectorTests {
    @Test func detectsTailscaleViaIPv4CGNAT() {
        let snapshots = [
            NetworkInterfaceSnapshot(
                name: "utun4",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv4Addresses: [(address: "100.89.12.34", netmask: "255.255.255.255")]
            )
        ]

        let detected = LiveNetworkInterfaceDetector.classify(snapshots)
        #expect(
            detected == [
                DetectedVPN(
                    id: "tailscale:utun4",
                    name: "Tailscale",
                    interfaceName: "utun4",
                    kind: .knownPreset(presetID: "tailscale"),
                    suggestedEntries: ["100.64.0.0/10", "100.100.100.100/32", "fd7a:115c:a1e0::/48", "*.ts.net"]
                )
            ]
        )
    }

    @Test func detectsTailscaleViaIPv6Prefix() {
        let snapshots = [
            NetworkInterfaceSnapshot(
                name: "utun5",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv6Addresses: [(address: "fd7a:115c:a1e0::1234", prefixLength: 48)]
            )
        ]

        let detected = LiveNetworkInterfaceDetector.classify(snapshots)
        #expect(detected.count == 1)
        #expect(detected.first?.kind == .knownPreset(presetID: "tailscale"))
        #expect(detected.first?.interfaceName == "utun5")
    }

    @Test func detectsCompetingGlobalTUNForBenchmarkPrimaryPublicAndOverbroadMasks() {
        let snapshots = [
            NetworkInterfaceSnapshot(
                name: "utun1",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv4Addresses: [(address: "10.0.0.2", netmask: "0.0.0.0")]
            ),
            NetworkInterfaceSnapshot(
                name: "utun2",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv4Addresses: [(address: "10.0.0.2", netmask: "128.0.0.0")]
            ),
            NetworkInterfaceSnapshot(
                name: "utun3",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv6Addresses: [(address: "fd12:3456::1", prefixLength: 0)]
            ),
            NetworkInterfaceSnapshot(
                name: "utun4",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv4Addresses: [(address: "203.0.113.10", netmask: "255.255.255.0")]
            ),
            NetworkInterfaceSnapshot(
                name: "utun5",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv6Addresses: [(address: "2001:db8::5", prefixLength: 64)]
            ),
            NetworkInterfaceSnapshot(
                name: "utun6",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv4Addresses: [(address: "198.18.0.1", netmask: "255.254.0.0")]
            ),
            NetworkInterfaceSnapshot(
                name: "utun7",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv4Addresses: [(address: "10.0.0.2", netmask: "255.255.255.0")]
            ),
            NetworkInterfaceSnapshot(
                name: "utun8",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv4Addresses: [(address: "172.20.0.2", netmask: "255.255.255.255")]
            ),
            NetworkInterfaceSnapshot(
                name: "utun9",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                // Non-contiguous netmask cannot produce a valid CIDR -> treated as host-only competing tunnel.
                ipv4Addresses: [(address: "10.10.0.2", netmask: "255.0.255.0")]
            ),
        ]

        let detected = LiveNetworkInterfaceDetector.classify(snapshots, primaryInterface: "utun7")
        #expect(
            detected.map(\.kind) == [
                .competingGlobalTUN(interfaceName: "utun1"),
                .competingGlobalTUN(interfaceName: "utun2"),
                .competingGlobalTUN(interfaceName: "utun3"),
                .competingGlobalTUN(interfaceName: "utun4"),
                .competingGlobalTUN(interfaceName: "utun5"),
                .competingGlobalTUN(interfaceName: "utun6"),
                .competingGlobalTUN(interfaceName: "utun7"),
                .competingGlobalTUN(interfaceName: "utun8"),
                .competingGlobalTUN(interfaceName: "utun9"),
            ]
        )
        #expect(detected.allSatisfy { $0.suggestedEntries.isEmpty })
    }

    @Test func detectsUnrecognizedPrivateSubnet() {
        let snapshots = [
            NetworkInterfaceSnapshot(
                name: "utun9",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv4Addresses: [(address: "10.20.30.40", netmask: "255.255.255.0")],
                ipv6Addresses: [(address: "fd12:3456:789a::5", prefixLength: 64)]
            )
        ]

        let detected = LiveNetworkInterfaceDetector.classify(snapshots)
        #expect(
            detected == [
                DetectedVPN(
                    id: "subnet:utun9",
                    name: "utun9",
                    interfaceName: "utun9",
                    kind: .unrecognizedSubnet(
                        interfaceName: "utun9",
                        subnets: ["10.20.30.0/24", "fd12:3456:789a::/64"]
                    ),
                    suggestedEntries: ["10.20.30.0/24", "fd12:3456:789a::/64"]
                )
            ]
        )
    }

    @Test func ignoresDownLinkLocalNonTunnelAndExplicitlyExcludedInterfaces() {
        let snapshots = [
            NetworkInterfaceSnapshot(
                name: "utun0",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv6Addresses: [(address: "fe80::1", prefixLength: 64)]
            ),
            NetworkInterfaceSnapshot(
                name: "utun1",
                isUp: false,
                isRunning: true,
                isPointToPoint: true,
                ipv4Addresses: [(address: "100.64.0.1", netmask: "255.192.0.0")]
            ),
            NetworkInterfaceSnapshot(
                name: "en0",
                isUp: true,
                isRunning: true,
                isPointToPoint: false,
                ipv4Addresses: [(address: "192.168.1.25", netmask: "255.255.255.0")]
            ),
            NetworkInterfaceSnapshot(
                name: "utun3",
                isUp: true,
                isRunning: true,
                isPointToPoint: true,
                ipv4Addresses: [(address: "198.18.0.1", netmask: "255.254.0.0")]
            ),
        ]

        // Without exclusion, utun3 is reported; when Mew passes its active TUN interface, it is excluded.
        #expect(LiveNetworkInterfaceDetector.classify(snapshots).map(\.interfaceName) == ["utun3"])
        #expect(LiveNetworkInterfaceDetector.classify(snapshots, excludingInterfaces: ["utun3"]).isEmpty)
    }
}
