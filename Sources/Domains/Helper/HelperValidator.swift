import Darwin
import Foundation

public enum HelperValidationError: Error, Sendable, Equatable {
    case unsupportedProtocolVersion(Int)
    case invalidPort(Int)
    case duplicatePorts(Int)
    case invalidSecretLength(Int)
    case invalidSecretCharacters
    case emptyConfig
    case configTooLarge(actual: Int, limit: Int)
    case configContainsNulByte
    case configInvalidUTF8
    case invalidSHA256
    case tooManyBypassDomains(actual: Int, limit: Int)
    case invalidBypassDomain(String)
    case invalidProxyHost(String)
    case missingHostAppBundlePath
    case invalidCoreBinaryPath(HelperPaths.PathValidationError)
    case emptyDNSAddresses
    case tooManyDNSAddresses(actual: Int, limit: Int)
    case invalidDNSAddress(String)
}

/// Pure, strict input validation for every command accepted by the root helper.
public enum HelperValidator {
    public static let minPort = 1
    public static let maxPort = 65535
    public static let minSecretLength = 16
    public static let maxSecretLength = 128
    public static let maxBypassDomainCount = 512
    public static let maxBypassDomainLength = 256
    public static let maxDNSAddressCount = 8

    public static func validateProtocolVersion(_ version: Int) -> Result<Void, HelperValidationError> {
        guard version == HelperIdentity.protocolVersion else {
            return .failure(.unsupportedProtocolVersion(version))
        }
        return .success(())
    }

    public static func validatePort(_ port: Int) -> Result<Void, HelperValidationError> {
        guard (minPort...maxPort).contains(port) else {
            return .failure(.invalidPort(port))
        }
        return .success(())
    }

    public static func validatePorts(mixed: Int, controller: Int) -> Result<Void, HelperValidationError> {
        if case .failure(let error) = validatePort(mixed) {
            return .failure(error)
        }
        if case .failure(let error) = validatePort(controller) {
            return .failure(error)
        }
        guard mixed != controller else {
            return .failure(.duplicatePorts(mixed))
        }
        return .success(())
    }

    public static func validateSecret(_ secret: String) -> Result<Void, HelperValidationError> {
        let bytes = Array(secret.utf8)
        guard (minSecretLength...maxSecretLength).contains(bytes.count) else {
            return .failure(.invalidSecretLength(bytes.count))
        }
        guard bytes.allSatisfy(isPrintableNonWhitespaceASCII) else {
            return .failure(.invalidSecretCharacters)
        }
        return .success(())
    }

    public static func validateConfigData(_ data: Data) -> Result<Void, HelperValidationError> {
        guard !data.isEmpty else {
            return .failure(.emptyConfig)
        }
        guard data.count <= HelperWireCodec.maxConfigBytes else {
            return .failure(.configTooLarge(actual: data.count, limit: HelperWireCodec.maxConfigBytes))
        }
        guard !data.contains(0) else {
            return .failure(.configContainsNulByte)
        }
        guard String(data: data, encoding: .utf8) != nil else {
            return .failure(.configInvalidUTF8)
        }
        return .success(())
    }

    public static func validateSHA256Hex(_ hex: String) -> Result<Void, HelperValidationError> {
        let bytes = Array(hex.utf8)
        guard bytes.count == 64, bytes.allSatisfy(isASCIIHexDigit) else {
            return .failure(.invalidSHA256)
        }
        return .success(())
    }

    public static func validateBypassDomains(_ domains: [String]) -> Result<Void, HelperValidationError> {
        guard domains.count <= maxBypassDomainCount else {
            return .failure(.tooManyBypassDomains(actual: domains.count, limit: maxBypassDomainCount))
        }
        for domain in domains {
            let bytes = Array(domain.utf8)
            guard (1...maxBypassDomainLength).contains(bytes.count),
                bytes.allSatisfy(isBypassDomainASCII)
            else {
                return .failure(.invalidBypassDomain(domain))
            }
        }
        return .success(())
    }

    public static func validateProxyHost(_ host: String) -> Result<Void, HelperValidationError> {
        guard host == "127.0.0.1" || host == "::1" else {
            return .failure(.invalidProxyHost(host))
        }
        return .success(())
    }

    public static func validateCoreBinaryPath(
        _ path: String,
        expectedAppBundlePath: String,
        resolveSymlinks: Bool = true
    ) -> Result<String, HelperValidationError> {
        guard !expectedAppBundlePath.isEmpty else {
            return .failure(.missingHostAppBundlePath)
        }
        let helpersRoot = URL(fileURLWithPath: expectedAppBundlePath, isDirectory: true)
            .appendingPathComponent("Contents/Helpers", isDirectory: true)
            .path
        return HelperPaths.validateContainedPath(
            path,
            inside: helpersRoot,
            allowRootItself: false,
            resolveSymlinks: resolveSymlinks
        ).mapError { .invalidCoreBinaryPath($0) }
    }

    public static func validateDNSAddresses(_ addresses: [String]) -> Result<Void, HelperValidationError> {
        guard !addresses.isEmpty else {
            return .failure(.emptyDNSAddresses)
        }
        guard addresses.count <= maxDNSAddressCount else {
            return .failure(.tooManyDNSAddresses(actual: addresses.count, limit: maxDNSAddressCount))
        }
        for address in addresses {
            guard isValidIPAddress(address) else {
                return .failure(.invalidDNSAddress(address))
            }
        }
        return .success(())
    }

    public static func validateStartCoreRequest(
        _ request: StartCoreRequest,
        expectedAppBundlePath: String?,
        resolveSymlinks: Bool = true
    ) -> Result<String, HelperValidationError> {
        if case .failure(let error) = validateProtocolVersion(request.protocolVersion) {
            return .failure(error)
        }
        guard let expectedAppBundlePath, !expectedAppBundlePath.isEmpty else {
            return .failure(.missingHostAppBundlePath)
        }
        let resolvedBinaryPath: String
        switch validateCoreBinaryPath(
            request.coreBinaryPath,
            expectedAppBundlePath: expectedAppBundlePath,
            resolveSymlinks: resolveSymlinks
        ) {
        case .success(let path):
            resolvedBinaryPath = path
        case .failure(let error):
            return .failure(error)
        }
        if case .failure(let error) = validateSHA256Hex(request.coreBinarySHA256) {
            return .failure(error)
        }
        if case .failure(let error) = validateConfigData(request.configData) {
            return .failure(error)
        }
        if case .failure(let error) = validatePorts(mixed: request.mixedPort, controller: request.controllerPort) {
            return .failure(error)
        }
        if case .failure(let error) = validateSecret(request.controllerSecret) {
            return .failure(error)
        }
        return .success(resolvedBinaryPath)
    }

    public static func validateSetSystemProxyRequest(
        _ request: SetSystemProxyRequest
    ) -> Result<Void, HelperValidationError> {
        if case .failure(let error) = validateProtocolVersion(request.protocolVersion) {
            return .failure(error)
        }
        if case .failure(let error) = validateProxyHost(request.host) {
            return .failure(error)
        }
        if case .failure(let error) = validatePort(request.mixedPort) {
            return .failure(error)
        }
        if case .failure(let error) = validateBypassDomains(request.bypassDomains) {
            return .failure(error)
        }
        return .success(())
    }

    public static func validatePublishDNSRequest(
        _ request: PublishDNSRequest
    ) -> Result<Void, HelperValidationError> {
        if case .failure(let error) = validateProtocolVersion(request.protocolVersion) {
            return .failure(error)
        }
        return validateDNSAddresses(request.serverAddresses)
    }

    private static func isPrintableNonWhitespaceASCII(_ byte: UInt8) -> Bool {
        (0x21...0x7E).contains(byte)
    }

    /// Strict allowlist for SCPreferences proxy bypass entries (hostnames, wildcards, IPv4/IPv6, CIDRs).
    /// Rejects whitespace, commas, semicolons, quotes, and shell metacharacters.
    private static func isBypassDomainASCII(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39,  // 0-9
            0x41...0x5A,  // A-Z
            0x61...0x7A,  // a-z
            0x2A,  // *
            0x2D,  // -
            0x2E,  // .
            0x2F,  // /
            0x3A,  // :
            0x5B,  // [
            0x5D,  // ]
            0x5F:  // _
            return true
        default:
            return false
        }
    }

    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
    }

    private static func isValidIPAddress(_ address: String) -> Bool {
        let bytes = Array(address.utf8)
        guard !bytes.isEmpty, bytes.allSatisfy(isPrintableNonWhitespaceASCII) else {
            return false
        }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, address, &ipv4) == 1 {
            return true
        }
        var ipv6 = in6_addr()
        return inet_pton(AF_INET6, address, &ipv6) == 1
    }
}
