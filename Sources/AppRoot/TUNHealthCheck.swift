import Foundation
import Mihomo
import OSLog
import Platform
import Profiles
import Runtime

/// The core owns the device name and derives its DNS peer from the profile's fake-IP range.
struct TUNHealthCheck {
    let core: CoreController
    let verifier: any TUNVerifying

    static func dnsAddress(for tun: CoreConfigs.Tun) -> String? {
        guard let cidr = tun.ipv4Addresses?.first else { return nil }
        let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let bits = Int(parts[1]), (0...31).contains(bits) else { return nil }
        var address = in_addr()
        guard String(parts[0]).withCString({ inet_pton(AF_INET, $0, &address) }) == 1 else { return nil }
        let value = UInt32(bigEndian: address.s_addr)
        // The DNS peer must be a usable host on this link. Both endpoints of a /31 are hosts.
        let hostMask = UInt32.max >> bits
        let host = value & hostMask
        guard bits == 31 ? host == 0 : host > 0 && host < hostMask - 1 else { return nil }
        address.s_addr = (value + 1).bigEndian
        return withUnsafeBytes(of: address) { $0.map(String.init).joined(separator: ".") }
    }

    func failure(for info: CoreRunningInfo, dnsAddress: String) async -> String? {
        guard let client = core.client, let expected = info.tunConfiguration,
            let device = expected.device, !device.isEmpty
        else { return String(localized: "The core has no active TUN interface.", bundle: .module) }
        do {
            let current = try await client.configs().tun
            guard current.enable, current.device == device, Self.dnsAddress(for: current) == dnsAddress else {
                return String(localized: "The core's TUN interface changed or stopped.", bundle: .module)
            }
            let result = try await verifier.verify(
                TUNVerificationRequest(
                    device: device, dnsAddress: dnsAddress,
                    routeExcludeAddresses: current.routeExcludeAddresses ?? info.preparedTUN?.routeExcludeAddresses
                        ?? [],
                    ipv6Enabled: current.ipv6Addresses?.isEmpty == false
                ))
            if !result.interfaceReady { return String(localized: "The TUN interface is unavailable.", bundle: .module) }
            if !result.routesReady {
                return String(localized: "Traffic is bypassing Mew's TUN interface.", bundle: .module)
            }
            if !result.dnsReady { return String(localized: "macOS did not adopt Mew's DNS settings.", bundle: .module) }
            return nil
        } catch {
            Log.app.error("TUN verification failed: \(String(describing: error), privacy: .private)")
            return String(localized: "Could not verify TUN routing and DNS.", bundle: .module)
        }
    }
}
