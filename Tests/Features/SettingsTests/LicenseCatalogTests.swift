import Foundation
import Testing

@testable import SettingsFeature

@MainActor
struct LicenseCatalogTests {
    @Test func bundledGPL3TextMatchesRepoLicense() throws {
        let repoRoot = try repositoryRoot()
        let licenseURL = repoRoot.appending(path: "LICENSE")
        let repoLicense = try String(contentsOf: licenseURL, encoding: .utf8)

        let bundled = LicenseCatalog.bundledGPL3Text()
        #expect(!bundled.isEmpty)
        #expect(bundled.contains("GNU GENERAL PUBLIC LICENSE"))
        #expect(bundled.contains("Version 3, 29 June 2007"))
        #expect(bundled == repoLicense)
    }

    @Test func bundledGPL3TextFallsBackWhenResourceIsMissing() {
        let fallback = LicenseCatalog.bundledGPL3Text(in: .main)
        #expect(!fallback.isEmpty)
        #expect(fallback.contains("GNU GENERAL PUBLIC LICENSE"))
        #expect(fallback.contains("https://www.gnu.org/licenses/gpl-3.0.html"))
    }

    @Test func entriesIncludeAllThirdPartyComponents() {
        #expect(LicenseCatalog.mewSourceURL.scheme == "https")
        #expect(LicenseCatalog.mewSourceURL.absoluteString == "https://github.com/JoJoJotarou/Mew")

        let entries = LicenseCatalog.entries
        let ids = Set(entries.map(\.id))
        #expect(ids.count == entries.count)

        let names = Set(entries.map(\.name))
        #expect(names == ["mihomo", "meta-rules-dat", "Natural Earth", "Sparkle", "Yams", "KeyboardShortcuts"])

        for entry in entries {
            #expect(!entry.version.isEmpty)
            #expect(!entry.license.isEmpty)
            #expect(!entry.summary.isEmpty)
            #expect(entry.sourceURL.scheme == "https")
        }

        let geo = entries.first { $0.id == "meta-rules-dat" }
        #expect(geo?.license == "GPL-3.0 / CC BY-SA 4.0")
        #expect(geo?.summary.contains("MaxMind GeoLite2") == true)

        let naturalEarth = entries.first { $0.id == "natural-earth" }
        #expect(naturalEarth?.version == "1:50m Land (v5.1.2)")
        #expect(naturalEarth?.license.contains("CC0") == false)
    }

    @Test func pinnedVersionsMatchRuntimeConfigAndPackageResolved() throws {
        let repoRoot = try repositoryRoot()

        let runtimeConfig = try String(
            contentsOf: repoRoot.appending(path: "App/Configs/Runtime.xcconfig"),
            encoding: .utf8
        )
        let xcconfigValues = parseXCConfig(runtimeConfig)
        #expect(LicenseCatalog.fallbackCoreVersion == xcconfigValues["MIHOMO_VERSION"])
        #expect(LicenseCatalog.fallbackGeoCommit == xcconfigValues["GEO_COMMIT"])

        let resolvedData = try Data(contentsOf: repoRoot.appending(path: "Package.resolved"))
        let resolved = try JSONDecoder().decode(PackageResolved.self, from: resolvedData)
        let pinnedVersions = Dictionary(
            uniqueKeysWithValues: resolved.pins.compactMap { pin -> (String, String)? in
                guard let version = pin.state.version else { return nil }
                return (pin.identity.lowercased(), version)
            }
        )

        let entriesByID = Dictionary(uniqueKeysWithValues: LicenseCatalog.entries.map { ($0.id, $0) })
        #expect(entriesByID["sparkle"]?.version == pinnedVersions["sparkle"])
        #expect(entriesByID["yams"]?.version == pinnedVersions["yams"])
        #expect(entriesByID["keyboard-shortcuts"]?.version == pinnedVersions["keyboardshortcuts"])
    }

    @Test func bundleMetadataReadsInfoPlistAndFallsBack() throws {
        #expect(LicenseCatalog.coreVersion(in: .main) == LicenseCatalog.fallbackCoreVersion)
        #expect(LicenseCatalog.geoCommit(in: .main) == LicenseCatalog.fallbackGeoCommit)
        #expect(LicenseCatalog.appName(in: .main) == LicenseCatalog.fallbackAppName)

        let (syntheticBundle, bundleDir) = try makeSyntheticBundle(info: [
            "CFBundleIdentifier": "io.github.jojojotarou.mew.tests.synthetic",
            "CFBundleDisplayName": "Mew Custom",
            "CFBundleShortVersionString": "2.4.0",
            "CFBundleVersion": "99",
            "MewCoreVersion": "v1.20.0",
            "MewGeoCommit": "0123456789abcdef0123456789abcdef01234567",
        ])
        defer { try? FileManager.default.removeItem(at: bundleDir) }

        #expect(LicenseCatalog.appName(in: syntheticBundle) == "Mew Custom")
        #expect(LicenseCatalog.appVersion(in: syntheticBundle) == "2.4.0 (99)")
        #expect(LicenseCatalog.coreVersion(in: syntheticBundle) == "v1.20.0")
        #expect(LicenseCatalog.geoCommit(in: syntheticBundle) == "0123456789abcdef0123456789abcdef01234567")

        let entries = LicenseCatalog.entries(
            coreVersion: LicenseCatalog.coreVersion(in: syntheticBundle),
            geoCommit: LicenseCatalog.geoCommit(in: syntheticBundle)
        )
        let mihomo = entries.first { $0.id == "mihomo" }
        #expect(mihomo?.version == "v1.20.0")
        #expect(mihomo?.sourceURL.absoluteString == "https://github.com/MetaCubeX/mihomo/tree/v1.20.0")
        let geo = entries.first { $0.id == "meta-rules-dat" }
        #expect(geo?.displayVersion == "0123456")
        #expect(
            geo?.sourceURL.absoluteString
                == "https://github.com/MetaCubeX/meta-rules-dat/tree/0123456789abcdef0123456789abcdef01234567"
        )
    }

    @Test func displayVersionAbbreviatesCommitSHA() {
        let entries = LicenseCatalog.entries
        let geo = entries.first { $0.id == "meta-rules-dat" }
        let mihomo = entries.first { $0.id == "mihomo" }
        #expect(geo?.version == LicenseCatalog.fallbackGeoCommit)
        #expect(geo?.displayVersion == String(LicenseCatalog.fallbackGeoCommit.prefix(7)))
        #expect(mihomo?.displayVersion == LicenseCatalog.fallbackCoreVersion)
    }

    private func repositoryRoot() throws -> URL {
        var url = URL(filePath: #filePath)
        while url.lastPathComponent != "Tests" {
            try #require(url.pathComponents.count > 1)
            url.deleteLastPathComponent()
        }
        url.deleteLastPathComponent()
        return url
    }

    private func parseXCConfig(_ contents: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("//"), let equals = trimmed.firstIndex(of: "=") else {
                continue
            }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            result[key] = value
        }
        return result
    }

    private func makeSyntheticBundle(info: [String: Any]) throws -> (Bundle, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "mew-license-catalog-\(UUID().uuidString).bundle", directoryHint: .isDirectory)
        let contentsDir = dir.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let plistData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plistData.write(to: contentsDir.appending(path: "Info.plist"))
        return (try #require(Bundle(url: dir)), dir)
    }
}

private struct PackageResolved: Decodable {
    struct Pin: Decodable {
        struct State: Decodable {
            let version: String?
        }

        let identity: String
        let state: State
    }

    let pins: [Pin]
}
