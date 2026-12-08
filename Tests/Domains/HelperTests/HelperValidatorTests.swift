import Foundation
import Helper
import Testing

final class HelperValidatorTests {
    private let tempRoot: URL

    init() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mew-helper-validator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    @Test func validatePorts() {
        expectOK(HelperValidator.validatePorts(mixed: 7890, controller: 9090))
        expectOK(HelperValidator.validatePorts(mixed: 1, controller: 65535))
        expectFailure(HelperValidator.validatePorts(mixed: 0, controller: 9090), .invalidPort(0))
        expectFailure(HelperValidator.validatePorts(mixed: -1, controller: 9090), .invalidPort(-1))
        expectFailure(HelperValidator.validatePorts(mixed: 7890, controller: 65536), .invalidPort(65536))
        expectFailure(HelperValidator.validatePorts(mixed: 7890, controller: 7890), .duplicatePorts(7890))
    }

    @Test func validateSecret() {
        let minSecret = String(repeating: "a", count: 16)
        let maxSecret = String(repeating: "Z", count: 128)
        expectOK(HelperValidator.validateSecret(minSecret))
        expectOK(HelperValidator.validateSecret(maxSecret))
        expectOK(HelperValidator.validateSecret("!#$%&()*+,-./09AZaz~"))

        expectFailure(HelperValidator.validateSecret(String(repeating: "a", count: 15)), .invalidSecretLength(15))
        expectFailure(HelperValidator.validateSecret(String(repeating: "a", count: 129)), .invalidSecretLength(129))
        expectFailure(HelperValidator.validateSecret("secret with space!"), .invalidSecretCharacters)
        expectFailure(HelperValidator.validateSecret("secret-with-line\n!"), .invalidSecretCharacters)
        expectFailure(HelperValidator.validateSecret("secret-with-tab\t!!"), .invalidSecretCharacters)
        expectFailure(HelperValidator.validateSecret("secret-with-nul\0!!"), .invalidSecretCharacters)
        expectFailure(HelperValidator.validateSecret("secret-with-del\u{7F}!!"), .invalidSecretCharacters)
        expectFailure(HelperValidator.validateSecret("secret-non-ascii-é"), .invalidSecretCharacters)
    }

    @Test func validateConfigData() {
        expectOK(HelperValidator.validateConfigData(Data("mixed-port: 7890\n".utf8)))
        expectOK(HelperValidator.validateConfigData(Data(repeating: 0x41, count: HelperWireCodec.maxConfigBytes)))

        expectFailure(HelperValidator.validateConfigData(Data()), .emptyConfig)
        expectFailure(
            HelperValidator.validateConfigData(Data(repeating: 0x41, count: HelperWireCodec.maxConfigBytes + 1)),
            .configTooLarge(actual: HelperWireCodec.maxConfigBytes + 1, limit: HelperWireCodec.maxConfigBytes)
        )
        expectFailure(HelperValidator.validateConfigData(Data([0x61, 0x00, 0x62])), .configContainsNulByte)
        expectFailure(HelperValidator.validateConfigData(Data([0xFF, 0xFE])), .configInvalidUTF8)
    }

    @Test func validateSHA256Hex() {
        let validLower = String(repeating: "a0", count: 32)
        let validUpper = String(repeating: "F9", count: 32)
        expectOK(HelperValidator.validateSHA256Hex(validLower))
        expectOK(HelperValidator.validateSHA256Hex(validUpper))

        expectFailure(HelperValidator.validateSHA256Hex(String(repeating: "a", count: 63)), .invalidSHA256)
        expectFailure(HelperValidator.validateSHA256Hex(String(repeating: "a", count: 65)), .invalidSHA256)
        expectFailure(HelperValidator.validateSHA256Hex(String(repeating: "a", count: 63) + "g"), .invalidSHA256)
    }

    @Test func validateBypassDomains() {
        expectOK(HelperValidator.validateBypassDomains([]))
        expectOK(HelperValidator.validateBypassDomains(["localhost", "127.0.0.1", "*.local", "10.0.0.0/8"]))
        expectOK(HelperValidator.validateBypassDomains(Array(repeating: "localhost", count: 512)))
        expectOK(HelperValidator.validateBypassDomains([String(repeating: "a", count: 256)]))

        expectFailure(
            HelperValidator.validateBypassDomains(Array(repeating: "localhost", count: 513)),
            .tooManyBypassDomains(actual: 513, limit: 512)
        )
        expectFailure(HelperValidator.validateBypassDomains([""]), .invalidBypassDomain(""))
        let tooLong = String(repeating: "a", count: 257)
        expectFailure(HelperValidator.validateBypassDomains([tooLong]), .invalidBypassDomain(tooLong))
        expectFailure(HelperValidator.validateBypassDomains(["bad domain"]), .invalidBypassDomain("bad domain"))
        expectFailure(HelperValidator.validateBypassDomains(["bad\ndomain"]), .invalidBypassDomain("bad\ndomain"))
        expectFailure(HelperValidator.validateBypassDomains(["bad\0domain"]), .invalidBypassDomain("bad\0domain"))
        expectFailure(HelperValidator.validateBypassDomains(["a.com,b.com"]), .invalidBypassDomain("a.com,b.com"))
        expectFailure(HelperValidator.validateBypassDomains(["a.com;rm"]), .invalidBypassDomain("a.com;rm"))
        expectFailure(HelperValidator.validateBypassDomains(["\"evil\""]), .invalidBypassDomain("\"evil\""))
    }

    @Test func validateCoreBinaryPath() throws {
        let appBundle = tempRoot.appendingPathComponent("Mew.app", isDirectory: true)
        let helpersDir = appBundle.appendingPathComponent("Contents/Helpers", isDirectory: true)
        let macOSDir = appBundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: helpersDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)

        let mihomoPath = helpersDir.appendingPathComponent("mihomo")
        try Data("#!/bin/sh\n".utf8).write(to: mihomoPath)

        let valid = HelperValidator.validateCoreBinaryPath(mihomoPath.path, expectedAppBundlePath: appBundle.path)
        let resolved = try valid.get()
        #expect(resolved.hasSuffix("/Mew.app/Contents/Helpers/mihomo"))

        #expect(
            HelperValidator.validateCoreBinaryPath(helpersDir.path, expectedAppBundlePath: appBundle.path)
                == .failure(.invalidCoreBinaryPath(.outsideRoot))
        )
        #expect(
            HelperValidator.validateCoreBinaryPath(
                macOSDir.appendingPathComponent("Mew").path,
                expectedAppBundlePath: appBundle.path
            ) == .failure(.invalidCoreBinaryPath(.outsideRoot))
        )
        #expect(
            HelperValidator.validateCoreBinaryPath(
                "\(helpersDir.path)/../MacOS/Mew",
                expectedAppBundlePath: appBundle.path
            ) == .failure(.invalidCoreBinaryPath(.containsTraversal))
        )
        #expect(
            HelperValidator.validateCoreBinaryPath(
                "\(helpersDir.path)/mihomo\0",
                expectedAppBundlePath: appBundle.path
            ) == .failure(.invalidCoreBinaryPath(.containsNulByte))
        )
        #expect(
            HelperValidator.validateCoreBinaryPath(mihomoPath.path, expectedAppBundlePath: "")
                == .failure(.missingHostAppBundlePath)
        )

        // Symlink inside Helpers pointing to /bin/sh must fail.
        let escapeLink = helpersDir.appendingPathComponent("evil")
        try FileManager.default.createSymbolicLink(atPath: escapeLink.path, withDestinationPath: "/bin/sh")
        #expect(
            HelperValidator.validateCoreBinaryPath(escapeLink.path, expectedAppBundlePath: appBundle.path)
                == .failure(.invalidCoreBinaryPath(.symlinkEscape))
        )
    }

    @Test func validateDNSAddresses() {
        expectOK(HelperValidator.validateDNSAddresses(["1.1.1.1", "8.8.8.8", "2606:4700:4700::1111", "::1"]))
        expectOK(HelperValidator.validateDNSAddresses(Array(repeating: "1.1.1.1", count: 8)))

        expectFailure(HelperValidator.validateDNSAddresses([]), .emptyDNSAddresses)
        expectFailure(
            HelperValidator.validateDNSAddresses(Array(repeating: "1.1.1.1", count: 9)),
            .tooManyDNSAddresses(actual: 9, limit: 8)
        )
        expectFailure(HelperValidator.validateDNSAddresses(["dns.google"]), .invalidDNSAddress("dns.google"))
        expectFailure(HelperValidator.validateDNSAddresses(["999.1.1.1"]), .invalidDNSAddress("999.1.1.1"))
        expectFailure(HelperValidator.validateDNSAddresses(["1.1.1.1/24"]), .invalidDNSAddress("1.1.1.1/24"))
        expectFailure(HelperValidator.validateDNSAddresses(["8.8.8.8\0evil"]), .invalidDNSAddress("8.8.8.8\0evil"))
        expectFailure(HelperValidator.validateDNSAddresses([" 8.8.8.8"]), .invalidDNSAddress(" 8.8.8.8"))
    }

    @Test func validateCompositeRequests() {
        let badVersionProxy = SetSystemProxyRequest(
            protocolVersion: 99,
            host: "127.0.0.1",
            mixedPort: 7890,
            bypassDomains: ["localhost"]
        )
        expectFailure(
            HelperValidator.validateSetSystemProxyRequest(badVersionProxy),
            .unsupportedProtocolVersion(99)
        )

        let badHostProxy = SetSystemProxyRequest(
            host: "192.168.1.10",
            mixedPort: 7890,
            bypassDomains: ["localhost"]
        )
        expectFailure(
            HelperValidator.validateSetSystemProxyRequest(badHostProxy),
            .invalidProxyHost("192.168.1.10")
        )

        let goodProxy = SetSystemProxyRequest(host: "::1", mixedPort: 7890, bypassDomains: ["localhost"])
        expectOK(HelperValidator.validateSetSystemProxyRequest(goodProxy))

        let badVersionDNS = PublishDNSRequest(protocolVersion: 0, serverAddresses: ["1.1.1.1"])
        expectFailure(
            HelperValidator.validatePublishDNSRequest(badVersionDNS),
            .unsupportedProtocolVersion(0)
        )
    }
}
