import Foundation
import Platform
import Testing
import os

@testable import PlatformLive

struct TUNVerifierTests {
    private static let request = TUNVerificationRequest(device: "utun9", dnsAddress: "198.18.0.2")
    private static let interface = NetworkInterfaceSnapshot(
        name: "utun9", isUp: true, isRunning: true, isPointToPoint: true,
        ipv4Addresses: [(address: "198.18.0.1", netmask: "255.255.255.252")]
    )
    private static let dns = """
        DNS configuration
        resolver #1
          nameserver[0] : 100.100.100.100
          flags : Supplemental, Request A records
          order : 100200
        resolver #2
          nameserver[0] : 198.18.0.2
          flags : Request A records
          order : 1
        resolver #3
          nameserver[0] : 192.168.31.1
          flags : Request A records
          order : 200000
        resolver #4
          domain : tail26c0cf.ts.net.
          nameserver[0] : 100.100.100.100
          flags : Supplemental, Request A records
          order : 100201
        """

    @Test func verifiesExactCoreInterfaceRoutesAndEffectiveDNSAlongsideTailscale() async throws {
        let verifier = Self.verifier()
        #expect(try await verifier.verify(Self.request).isReady)
    }

    @Test(arguments: ["utun4", "en0", "utun90"])
    func rejectsRoutesOwnedByAnotherInterface(owner: String) async throws {
        let result = try await Self.verifier(routeOwner: owner).verify(Self.request)
        #expect(result.interfaceReady)
        #expect(!result.routesReady)
    }

    @Test func checksDNSRouteEvenWhenPublicRoutesUseMew() async throws {
        let verifier = Self.verifier(wrongDestination: "198.18.0.2")
        #expect(try await !verifier.verify(Self.request).routesReady)
    }

    @Test func checksPublicIPv4RouteInHighHalfOfAddressSpace() async throws {
        #expect(try await !Self.verifier(wrongDestination: "208.67.222.222").verify(Self.request).routesReady)
    }

    @Test func excludesAllPublicProbesCannotProveTakeoverFromDNSRouteAlone() async throws {
        let request = TUNVerificationRequest(
            device: "utun9", dnsAddress: "198.18.0.2", routeExcludeAddresses: ["0.0.0.0/0"]
        )
        #expect(try await !Self.verifier().verify(request).routesReady)
    }

    @Test func enabledIPv6CannotPassWhenAllIPv6ProbesAreBypassed() async throws {
        let request = TUNVerificationRequest(
            device: "utun9", dnsAddress: "198.18.0.2", routeExcludeAddresses: ["::/0"], ipv6Enabled: true
        )
        #expect(try await !Self.verifier().verify(request).routesReady)
    }

    @Test func interfaceIPv4MustMatchTheDNSPeer() async throws {
        let unrelated = NetworkInterfaceSnapshot(
            name: "utun9", isUp: true, isRunning: true, isPointToPoint: true,
            ipv4Addresses: [(address: "100.64.0.1", netmask: "255.255.255.252")]
        )
        #expect(try await !Self.verifier(interfaces: [unrelated]).verify(Self.request).interfaceReady)
    }

    @Test func pointToPointHostMaskStillRecognizesTheDNSPeer() async throws {
        let host = NetworkInterfaceSnapshot(
            name: "utun9", isUp: true, isRunning: true, isPointToPoint: true,
            ipv4Addresses: [(address: "198.18.0.1", netmask: "255.255.255.255")]
        )
        #expect(try await Self.verifier(interfaces: [host]).verify(Self.request).isReady)
        let wrongPeer = TUNVerificationRequest(device: "utun9", dnsAddress: "198.18.0.3")
        #expect(try await !Self.verifier(interfaces: [Self.interface]).verify(wrongPeer).interfaceReady)
    }

    @Test func acceptsScopedIPv6NameserverAlongsideLowerPriorityMewResolver() async throws {
        let dns =
            Self.dns + """

                resolver #5
                  nameserver[0] : fe80::1%en0
                  order : 200001
                """
        #expect(try await Self.verifier(dns: dns).verify(Self.request).dnsReady)
    }

    @Test func parsesIPv6NameserverWithAnInterfaceScope() async throws {
        let request = TUNVerificationRequest(device: "utun9", dnsAddress: "fe80::1")
        let dns = """
            resolver #1
              nameserver[0] : fe80::1%utun9
              flags : Request A records
              order : 1
            """
        #expect(try await Self.verifier(dns: dns).verify(request).dnsReady)
    }

    @Test func retriesTransientInterfacePublicationWithoutWaitingOnWallClock() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let verifier = LiveTUNVerifier(
            readInterfaces: {
                attempts.withLock {
                    $0 += 1
                    return $0 == 1 ? [] : [Self.interface]
                }
            },
            runCommand: Self.healthyCommand,
            retryDelays: [.milliseconds(100), .milliseconds(250)],
            wait: { _ in }
        )
        #expect(try await verifier.verify(Self.request).isReady)
    }

    @Test func retriesTransientCommandFailureAndStopsAfterFiniteAttempts() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let verifier = LiveTUNVerifier(
            readInterfaces: { [Self.interface] },
            runCommand: { executable, arguments in
                let fail = attempts.withLock {
                    $0 += 1
                    return $0 == 1
                }
                if fail { throw TUNVerificationError.commandFailed(executable, 1) }
                return Self.healthyCommand(executable, arguments)
            },
            retryDelays: [.milliseconds(100), .milliseconds(250)],
            wait: { _ in }
        )
        #expect(try await verifier.verify(Self.request).isReady)
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let permanentlyFailing = LiveTUNVerifier(
            readInterfaces: { [Self.interface] },
            runCommand: { executable, _ in
                failures.withLock { $0 += 1 }
                throw TUNVerificationError.commandFailed(executable, 1)
            },
            retryDelays: [.milliseconds(100), .milliseconds(250)],
            wait: { _ in }
        )
        await #expect(throws: TUNVerificationError.self) {
            try await permanentlyFailing.verify(Self.request)
        }
        #expect(failures.withLock { $0 } == 3)
    }

    @Test func commandTimeoutStopsTheChildProcess() throws {
        #expect(throws: TUNVerificationError.self) {
            try LiveTUNVerifier.runCommand("/bin/sleep", ["30"], timeout: .zero)
        }
    }

    @Test func commandOutputIsDrainedWhileTheChildRuns() throws {
        let output = try LiveTUNVerifier.runCommand(
            "/bin/sh", ["-c", "i=0; while [ $i -lt 8192 ]; do echo route-output; i=$((i + 1)); done"],
            timeout: .seconds(2)
        )
        #expect(output.split(separator: "\n").count == 8192)
    }

    @Test func cancellationDuringStartupRetryStopsFurtherInspection() async {
        let inspections = OSAllocatedUnfairLock(initialState: 0)
        let verifier = LiveTUNVerifier(
            readInterfaces: {
                inspections.withLock { $0 += 1 }
                return []
            },
            runCommand: Self.healthyCommand,
            retryDelays: [.milliseconds(100), .milliseconds(250)],
            wait: { _ in throw CancellationError() }
        )
        await #expect(throws: CancellationError.self) {
            try await verifier.verify(Self.request)
        }
        #expect(inspections.withLock { $0 } == 1)
    }

    private static func healthyCommand(_ executable: String, _ arguments: [String]) -> String {
        if executable == "/usr/sbin/scutil" { return Self.dns }
        return "interface: utun9\nflags: <UP,HOST,DONE>"
    }

    @Test func scopedIPv6NameserverStillCompetesForDefaultQueries() async throws {
        let dns = """
            resolver #1
              nameserver[0] : fe80::1%en0
              flags : Request A records
              order : 0
            resolver #2
              nameserver[0] : 198.18.0.2
              order : 1
            """
        #expect(try await !Self.verifier(dns: dns).verify(Self.request).dnsReady)
    }

    @Test func unknownHigherPriorityNameserverCannotBeDiscarded() async throws {
        let dns = """
            resolver #1
              nameserver[0] : unknown-address
              order : 0
            resolver #2
              nameserver[0] : 198.18.0.2
              order : 1
            """
        #expect(try await !Self.verifier(dns: dns).verify(Self.request).dnsReady)
    }

    @Test func higherPriorityResolverWithoutNameserversCannotBeDiscarded() async throws {
        let dns = """
            resolver #1
              options : private-service
              order : 0
            resolver #2
              nameserver[0] : 198.18.0.2
              order : 1
            """
        #expect(try await !Self.verifier(dns: dns).verify(Self.request).dnsReady)
    }

    @Test func rejectsMissingDownAndNonUTUNCoreDevices() async throws {
        let down = NetworkInterfaceSnapshot(
            name: "utun9", isUp: false, isRunning: true, isPointToPoint: true
        )
        for interfaces in [[], [down]] {
            let verifier = Self.verifier(interfaces: interfaces)
            #expect(try await !verifier.verify(Self.request).interfaceReady)
        }
        let request = TUNVerificationRequest(device: "en0", dnsAddress: "198.18.0.2")
        #expect(try await !Self.verifier().verify(request).interfaceReady)
    }

    @Test func acceptsBypassedPublicProbeAndIPv4OnlyConfiguration() async throws {
        let request = TUNVerificationRequest(
            device: "utun9", dnsAddress: "198.18.0.2", routeExcludeAddresses: ["1.1.1.0/24"]
        )
        #expect(try await Self.verifier(wrongDestination: "1.1.1.1").verify(request).isReady)
    }

    @Test func ipv4OnlyDoesNotRequireAnyIPv6Route() async throws {
        let verifier = LiveTUNVerifier(
            readInterfaces: { [Self.interface] },
            runCommand: { executable, arguments in
                if arguments.contains("-inet6") {
                    throw TUNVerificationError.commandFailed(executable, 1)
                }
                if executable == "/usr/sbin/scutil" { return Self.dns }
                return "interface: utun9\nflags: <UP,HOST,DONE>"
            }
        )
        #expect(try await verifier.verify(Self.request).isReady)
    }

    @Test func dnsRouteCannotBeHiddenByAnExclusion() async throws {
        let request = TUNVerificationRequest(
            device: "utun9", dnsAddress: "198.18.0.2", routeExcludeAddresses: ["198.18.0.0/15"]
        )
        #expect(try await !Self.verifier(wrongDestination: "198.18.0.2").verify(request).routesReady)
    }

    @Test func checksIPv6RoutesOnlyWhenEnabledAndRespectsIPv6Bypass() async throws {
        let ipv6 = TUNVerificationRequest(device: "utun9", dnsAddress: "198.18.0.2", ipv6Enabled: true)
        let verifier = Self.verifier(wrongDestination: "2606:4700:4700::1111")
        #expect(try await !verifier.verify(ipv6).routesReady)
        let bypass = TUNVerificationRequest(
            device: "utun9", dnsAddress: "198.18.0.2",
            routeExcludeAddresses: ["2606:4700:4700::/48"], ipv6Enabled: true
        )
        #expect(try await verifier.verify(bypass).isReady)
    }

    @Test(arguments: [
        """
        resolver #1
          nameserver[0] : 192.168.31.1
          order : 1
        resolver #2
          nameserver[0] : 198.18.0.2
          order : 200000
        """,
        """
        resolver #1
          domain : mew.internal
          nameserver[0] : 198.18.0.2
          order : 1
        """,
        """
        DNS configuration (for scoped queries)
        resolver #1
          nameserver[0] : 198.18.0.2
          flags : Scoped, Request A records
        """,
    ])
    func rejectsDNSPublishedOnlyAsLowerPriorityDomainOrScopedResolver(dns: String) async throws {
        #expect(try await !Self.verifier(dns: dns).verify(Self.request).dnsReady)
    }

    @Test func commandFailuresRemainErrors() async throws {
        let verifier = LiveTUNVerifier(
            readInterfaces: { [Self.interface] },
            runCommand: { _, _ in throw TUNVerificationError.commandFailed("route", 1) }
        )
        await #expect(throws: TUNVerificationError.self) {
            try await verifier.verify(Self.request)
        }
    }

    private static func verifier(
        interfaces: [NetworkInterfaceSnapshot] = [Self.interface],
        routeOwner: String = "utun9",
        wrongDestination: String? = nil,
        dns: String = Self.dns
    ) -> LiveTUNVerifier {
        LiveTUNVerifier(
            readInterfaces: { interfaces },
            runCommand: { executable, arguments in
                if executable == "/usr/sbin/scutil" { return dns }
                let destination = arguments.last ?? ""
                let owner = destination == wrongDestination ? "utun4" : routeOwner
                return "   route to: \(destination)\n  interface: \(owner)\n      flags: <UP,HOST,DONE,STATIC>\n"
            }
        )
    }
}
