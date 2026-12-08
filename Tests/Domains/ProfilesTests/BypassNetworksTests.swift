import Profiles
import Testing

struct BypassNetworksTests {
    @Test func presetDefaultsAndEntries() {
        #expect(BypassPresetID.defaultEnabled == [.localhost, .lan])
        #expect(BypassPresetID.localhost.cidrs == ["127.0.0.0/8", "::1/128"])
        #expect(BypassPresetID.localhost.domains == ["localhost", "*.local"])
        #expect(BypassPresetID.localhost.allEntries == ["127.0.0.0/8", "::1/128", "localhost", "*.local"])

        #expect(
            BypassPresetID.lan.cidrs == [
                "10.0.0.0/8",
                "172.16.0.0/12",
                "192.168.0.0/16",
                "169.254.0.0/16",
                "fc00::/7",
                "fe80::/10",
            ]
        )
        #expect(BypassPresetID.lan.domains == ["*.lan"])

        #expect(BypassPresetID.tailscale.cidrs == ["100.64.0.0/10", "100.100.100.100/32", "fd7a:115c:a1e0::/48"])
        #expect(BypassPresetID.tailscale.domains == ["*.ts.net"])
    }

    @Test(arguments: [
        ("192.168.1.5", BypassEntry.ipOrCIDR("192.168.1.5")),
        ("0.0.0.0", BypassEntry.ipOrCIDR("0.0.0.0")),
        ("255.255.255.255", BypassEntry.ipOrCIDR("255.255.255.255")),
        (" 10.20.0.0/16 ", BypassEntry.ipOrCIDR("10.20.0.0/16")),
        ("10.0.0.0/016", BypassEntry.ipOrCIDR("10.0.0.0/16")),
        ("127.0.0.1/32", BypassEntry.ipOrCIDR("127.0.0.1/32")),
        ("::1", BypassEntry.ipOrCIDR("::1")),
        ("2001:0DB8::1", BypassEntry.ipOrCIDR("2001:db8::1")),
        ("2001:0db8:0000:0000::1/64", BypassEntry.ipOrCIDR("2001:db8::1/64")),
        ("fd7a:115c:a1e0::/48", BypassEntry.ipOrCIDR("fd7a:115c:a1e0::/48")),
        ("localhost", BypassEntry.domain("localhost")),
        ("Intranet.Company.COM", BypassEntry.domain("intranet.company.com")),
        ("my_host.corp.local", BypassEntry.domain("my_host.corp.local")),
        ("xn--bcher-kva.example", BypassEntry.domain("xn--bcher-kva.example")),
        ("*.internal.corp", BypassEntry.domain("*.internal.corp")),
        ("*.TS.NET", BypassEntry.domain("*.ts.net")),
        ("*.local", BypassEntry.domain("*.local")),
    ])
    func validatorAcceptsAndNormalizesValidEntries(raw: String, expected: BypassEntry) {
        #expect(BypassEntryValidator.validate(raw) == .success(expected))
    }

    @Test(arguments: ["", "   ", "\n\t"])
    func validatorRejectsEmptyEntries(raw: String) {
        #expect(BypassEntryValidator.validate(raw) == .failure(.empty))
    }

    @Test(arguments: ["10.0.0.1 10.0.0.2", "foo bar.com", "foo\nbar", "foo\u{0007}bar"])
    func validatorRejectsWhitespaceAndControlChars(raw: String) {
        #expect(BypassEntryValidator.validate(raw) == .failure(.containsWhitespaceOrControlCharacters))
    }

    @Test(arguments: [
        "0.0.0.0/0",
        "::/0",
        "999.1.1.1",
        "192.168.1",
        "10.0.0.0/33",
        "10.0.0.0/-1",
        "10.0.0.0/abc",
        "10.0.0.0/",
        "/24",
        "10.0.0.0/24/1",
        "fd7a::/129",
        "gggg::1",
        "fe80::1%en0",
        "*",
        "*.",
        "*foo.com",
        "foo.*.com",
        "*.*.foo.com",
        ".example.com",
        "example.com.",
        "example..com",
        "-bad.com",
        "bad-.com",
        "example.com/path",
    ])
    func validatorRejectsInvalidFormats(raw: String) {
        #expect(BypassEntryValidator.validate(raw) == .failure(.invalidFormat))
    }

    @Test func systemProxyAndTUNResolutionFormatsAndDeduplicates() {
        let config = BypassNetworkConfig(
            enabledPresets: [.localhost, .tailscale],
            customEntries: [
                "192.168.50.1",
                "192.168.50.1/32",
                "2001:0db8::1",
                "2001:db8::1",
                "fd00::1",
                "10.20.0.0/16",
                "intranet.company.com",
                "*.internal.corp",
                "localhost",
                "invalid host",
            ]
        )

        #expect(
            config.systemProxyBypassEntries == [
                "127.0.0.0/8",
                "::1",
                "localhost",
                "*.local",
                "100.64.0.0/10",
                "100.100.100.100",
                "fd7a:115c:a1e0::/48",
                "*.ts.net",
                "192.168.50.1",
                "2001:db8::1",
                "fd00::1",
                "10.20.0.0/16",
                "intranet.company.com",
                "*.internal.corp",
            ]
        )

        #expect(
            config.tunRouteExcludeAddresses == [
                "127.0.0.0/8",
                "::1/128",
                "100.64.0.0/10",
                "100.100.100.100/32",
                "fd7a:115c:a1e0::/48",
                "192.168.50.1/32",
                "2001:db8::1/128",
                "fd00::1/128",
                "10.20.0.0/16",
            ]
        )
    }

    @Test func jsonEncodingIsDeterministicAndCapsCustomEntries() throws {
        #expect(BypassNetworkConfig.decodeJSON("") == .default)
        #expect(BypassNetworkConfig.decodeJSON("   ") == .default)
        #expect(BypassNetworkConfig.decodeJSON("{corrupt") == .default)

        let allPresets = BypassNetworkConfig(
            enabledPresets: [.tailscale, .lan, .localhost],
            customEntries: ["10.20.0.0/16", "*.corp.local"]
        )
        let first = try #require(allPresets.encodeJSON())
        #expect(first.contains(#""enabledPresets":["localhost","lan","tailscale"]"#))
        for _ in 0..<10 {
            #expect(allPresets.encodeJSON() == first)
        }
        #expect(BypassNetworkConfig.decodeJSON(first) == allPresets)

        let overLimit = (0..<(BypassNetworkConfig.maxCustomEntries + 40)).map { "host-\($0).corp.local" }
        let capped = BypassNetworkConfig(enabledPresets: [.localhost], customEntries: overLimit)
        #expect(capped.customEntries.count == BypassNetworkConfig.maxCustomEntries)
        let encodedCapped = try #require(capped.encodeJSON())
        #expect(
            BypassNetworkConfig.decodeJSON(encodedCapped).customEntries.count == BypassNetworkConfig.maxCustomEntries)
    }
}
