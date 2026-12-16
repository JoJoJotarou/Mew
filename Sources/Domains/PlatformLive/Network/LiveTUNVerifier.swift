import Darwin
import Dispatch
import Foundation
import Platform
import os

public enum TUNVerificationError: Error, Sendable {
    case commandFailed(String, Int32)
    case invalidAddress(String)
}

/// Reads macOS routing and resolver state without sending packets or changing settings.
public struct LiveTUNVerifier: TUNVerifying {
    private let readInterfaces: @Sendable () -> [NetworkInterfaceSnapshot]
    private let runCommand: @Sendable (String, [String]) throws -> String
    private let retryDelays: [Duration]
    private let wait: @Sendable (Duration) async throws -> Void

    public init() {
        self.init(
            readInterfaces: LiveNetworkInterfaceDetector.readInterfaceSnapshots,
            runCommand: { try Self.runCommand($0, $1, timeout: .seconds(2)) },
            retryDelays: [.milliseconds(100), .milliseconds(250)],
            wait: { try await ContinuousClock().sleep(for: $0) }
        )
    }

    init(
        readInterfaces: @escaping @Sendable () -> [NetworkInterfaceSnapshot],
        runCommand: @escaping @Sendable (String, [String]) throws -> String,
        retryDelays: [Duration] = [],
        wait: @escaping @Sendable (Duration) async throws -> Void = { _ in }
    ) {
        self.readInterfaces = readInterfaces
        self.runCommand = runCommand
        self.retryDelays = retryDelays
        self.wait = wait
    }

    public func verify(_ request: TUNVerificationRequest) async throws -> TUNVerificationResult {
        for delay in retryDelays {
            do {
                let result = try await verifyOnceOffPool(request)
                if result.isReady { return result }
            } catch TUNVerificationError.commandFailed {
                // The interface, routes, and DNS publish independently during core startup.
            }
            try await wait(delay)
        }
        return try await verifyOnceOffPool(request)
    }

    private func verifyOnceOffPool(_ request: TUNVerificationRequest) async throws -> TUNVerificationResult {
        try Task.checkCancellation()
        let cancelled = OSAllocatedUnfairLock(initialState: Task.isCancelled)
        let verifier = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let result = try verifier.verifyOnce(request, isCancelled: { cancelled.withLock { $0 } })
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private func verifyOnce(
        _ request: TUNVerificationRequest,
        isCancelled: () -> Bool
    ) throws -> TUNVerificationResult {
        if isCancelled() { throw CancellationError() }
        guard let dns = IPAddress(request.dnsAddress) else {
            throw TUNVerificationError.invalidAddress(request.dnsAddress)
        }
        let exclusions = try request.routeExcludeAddresses.map { value -> IPNetwork in
            guard let network = IPNetwork(value) else {
                throw TUNVerificationError.invalidAddress(value)
            }
            return network
        }
        let suffix = request.device.dropFirst(4)
        let isUTUN = request.device.hasPrefix("utun") && !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
        let interfaceReady =
            isUTUN
            && readInterfaces().contains {
                $0.name == request.device && $0.isUp && $0.isRunning && $0.isPointToPoint
                    && $0.ipv4Addresses.contains { entry in
                        guard let local = IPAddress(entry.address),
                            local.bytes.count == 4, dns.bytes.count == 4
                        else { return false }
                        // mihomo's macOS TUN DNS peer is the local IPv4 address plus one,
                        // including point-to-point interfaces whose netmask is /32.
                        let value = local.bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                        let peer = dns.bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                        return value < UInt32.max && value + 1 == peer
                    }
            }
        var destinations = ["1.1.1.1", "8.8.8.8", "208.67.222.222"]
        if request.ipv6Enabled {
            destinations += ["2606:4700:4700::1111", "2001:4860:4860::8888"]
        }
        destinations = destinations.filter { destination in
            guard let address = IPAddress(destination) else { return false }
            return !exclusions.contains { $0.contains(address) }
        }
        let hasIPv4Probe = destinations.contains { !$0.contains(":") }
        let hasIPv6Probe = destinations.contains { $0.contains(":") }
        // DNS must reach the core even if a user exclusion overlaps its fake-IP range.
        destinations.insert(request.dnsAddress, at: 0)
        var routesReady = hasIPv4Probe && (!request.ipv6Enabled || hasIPv6Probe)
        for destination in destinations {
            if isCancelled() { throw CancellationError() }
            let family = destination.contains(":") ? "-inet6" : "-inet"
            let route = try runCommand("/sbin/route", ["-n", "get", family, destination])
            routesReady = Self.routeUsesDevice(route, device: request.device) && routesReady
        }
        if isCancelled() { throw CancellationError() }
        let resolverState = try runCommand("/usr/sbin/scutil", ["--dns"])
        return TUNVerificationResult(
            interfaceReady: interfaceReady,
            routesReady: routesReady,
            dnsReady: Self.effectiveDNSUses(dns, output: resolverState)
        )
    }

    private static func routeUsesDevice(_ output: String, device: String) -> Bool {
        let fields = output.split(separator: "\n").map { line in
            line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let interface = fields.first { $0.count == 2 && $0[0] == "interface" }?.last
        guard let flags = fields.first(where: { $0.count == 2 && $0[0] == "flags" })?.last else {
            return false
        }
        let values = flags.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            .split(separator: ",").map(String.init)
        return interface == device && values.contains("UP")
            && !values.contains("REJECT") && !values.contains("BLACKHOLE")
    }

    private struct Resolver {
        var nameservers: [IPAddress?] = []
        var hasDomain = false
        var isScoped = false
        var isReachable = true
        var order = 200000
    }

    private static func effectiveDNSUses(_ address: IPAddress, output: String) -> Bool {
        var resolvers: [Resolver] = []
        var current: Resolver?
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("DNS configuration (for ") {
                break
            }
            if line.hasPrefix("resolver #") {
                if let current { resolvers.append(current) }
                current = Resolver()
                continue
            }
            guard current != nil else { continue }
            let fields = line.split(separator: ":", maxSplits: 1)
            guard fields.count == 2 else { continue }
            let key = fields[0].trimmingCharacters(in: .whitespaces)
            let value = fields[1].trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("nameserver[") {
                let address = value.split(separator: "%", maxSplits: 1).first.map(String.init) ?? value
                current?.nameservers.append(IPAddress(address))
            } else if key == "domain" {
                // A root supplemental resolver still handles ordinary unscoped lookups.
                current?.hasDomain = !value.isEmpty && value != "."
            } else if key == "flags" {
                current?.isScoped = value.contains("Scoped")
            } else if key == "order", let order = Int(value) {
                current?.order = order
            } else if key == "reach" {
                current?.isReachable = !value.contains("Not Reachable")
            }
        }
        if let current { resolvers.append(current) }
        let defaults = resolvers.filter { !$0.hasDomain && !$0.isScoped }
        guard let priority = defaults.map(\.order).min() else { return false }
        return defaults.filter { $0.order == priority }.allSatisfy {
            $0.isReachable && !$0.nameservers.isEmpty && $0.nameservers.allSatisfy { $0 == address }
        }
    }

    private struct IPAddress: Equatable {
        let bytes: [UInt8]

        init?(_ value: String) {
            var ipv4 = in_addr()
            if value.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
                bytes = withUnsafeBytes(of: &ipv4) { Array($0) }
                return
            }
            var ipv6 = in6_addr()
            guard value.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 else { return nil }
            bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
        }
    }

    private struct IPNetwork {
        let address: IPAddress
        let prefix: Int

        init?(_ value: String) {
            let fields = value.split(separator: "/", omittingEmptySubsequences: false)
            guard fields.count <= 2, let address = IPAddress(String(fields[0])) else { return nil }
            let prefix = fields.count == 2 ? Int(fields[1]) : address.bytes.count * 8
            guard let prefix, (0...(address.bytes.count * 8)).contains(prefix) else { return nil }
            self.address = address
            self.prefix = prefix
        }

        func contains(_ other: IPAddress) -> Bool {
            guard address.bytes.count == other.bytes.count else { return false }
            let wholeBytes = prefix / 8
            guard address.bytes.prefix(wholeBytes) == other.bytes.prefix(wholeBytes) else { return false }
            let remaining = prefix % 8
            guard remaining != 0 else { return true }
            let mask = UInt8.max << (8 - remaining)
            return address.bytes[wholeBytes] & mask == other.bytes[wholeBytes] & mask
        }
    }

    static func runCommand(_ executable: String, _ arguments: [String], timeout: Duration) throws -> String {
        let process = Process()
        let output = Pipe()
        let timedOut = OSAllocatedUnfairLock(initialState: false)
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let deadline = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.withLock { $0 = true }
            kill(process.processIdentifier, SIGKILL)
        }
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        DispatchQueue.global().asyncAfter(deadline: .now() + max(0, seconds), execute: deadline)
        // Drain the pipe on the calling worker so a full buffer cannot block the child.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        if timedOut.withLock({ $0 }) {
            throw TUNVerificationError.commandFailed(executable, ETIMEDOUT)
        }
        guard process.terminationStatus == 0 else {
            throw TUNVerificationError.commandFailed(executable, process.terminationStatus)
        }
        return String(decoding: data, as: UTF8.self)
    }
}
