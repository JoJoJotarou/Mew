import Foundation
import OSLog

/// Metadata and attribution details for a third-party component or dependency bundled in Mew.
struct ThirdPartyNotice: Sendable, Identifiable, Equatable {
    let id: String
    let name: String
    let version: String
    let license: String
    let summary: String
    let sourceURL: URL

    /// Shortened version string for compact UI display (abbreviates 40-character git SHAs).
    var displayVersion: String {
        if version.count == 40, version.allSatisfy(\.isHexDigit) {
            return String(version.prefix(7))
        }
        return version
    }
}

/// Registry of Mew's GPL-3.0 license text, source repository, and third-party notices.
enum LicenseCatalog {
    static let mewSourceURL = httpsURL("https://github.com/JoJoJotarou/Mew")
    static let fallbackAppName = "Mew"
    static let fallbackCoreVersion = "v1.19.34"
    static let fallbackGeoCommit = "f378ba89c314450fab523fbe913850b54902d8ab"

    /// Display name from `CFBundleDisplayName` / `CFBundleName`, falling back to `Mew`.
    static func appName(in bundle: Bundle = .main) -> String {
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let value = nonEmptyInfoString(key, in: bundle) {
                return value
            }
        }
        return fallbackAppName
    }

    /// Formatted `CFBundleShortVersionString (CFBundleVersion)` for display in Settings.
    static func appVersion(in bundle: Bundle = .main) -> String {
        let info = bundle.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info["CFBundleVersion"] as? String ?? "unknown"
        return "\(version) (\(build))"
    }

    /// Reads the pinned mihomo version from `Info.plist` (`MewCoreVersion`), falling back to `fallbackCoreVersion`.
    static func coreVersion(in bundle: Bundle = .main) -> String {
        nonEmptyInfoString("MewCoreVersion", in: bundle) ?? fallbackCoreVersion
    }

    /// Reads the pinned GEO commit from `Info.plist` (`MewGeoCommit`), falling back to `fallbackGeoCommit`.
    static func geoCommit(in bundle: Bundle = .main) -> String {
        nonEmptyInfoString("MewGeoCommit", in: bundle) ?? fallbackGeoCommit
    }

    /// All third-party components and Swift packages shipped with Mew.
    static var entries: [ThirdPartyNotice] {
        entries(coreVersion: coreVersion(), geoCommit: geoCommit())
    }

    /// Builds the catalog entries for the given mihomo core version and GEO data commit.
    static func entries(
        coreVersion: String,
        geoCommit: String = fallbackGeoCommit
    ) -> [ThirdPartyNotice] {
        [
            ThirdPartyNotice(
                id: "mihomo",
                name: "mihomo",
                version: coreVersion,
                license: "GPL-3.0",
                summary: String(localized: "Unmodified upstream proxy core binary", bundle: .module),
                sourceURL: httpsURL("https://github.com/MetaCubeX/mihomo/tree/\(coreVersion)")
            ),
            ThirdPartyNotice(
                id: "meta-rules-dat",
                name: "meta-rules-dat",
                version: geoCommit,
                license: "GPL-3.0 / CC BY-SA 4.0",
                summary: String(
                    localized:
                        "Bundled GeoIP and GeoSite routing databases (includes MaxMind GeoLite2 and V2Ray domain-list-community data)",
                    bundle: .module
                ),
                sourceURL: httpsURL("https://github.com/MetaCubeX/meta-rules-dat/tree/\(geoCommit)")
            ),
            ThirdPartyNotice(
                id: "natural-earth",
                name: "Natural Earth",
                version: "1:50m Land (v5.1.2)",
                license: String(localized: "Public Domain", bundle: .module),
                summary: String(localized: "Offline world land mask for the flight-arc chart", bundle: .module),
                sourceURL: httpsURL("https://www.naturalearthdata.com/")
            ),
            ThirdPartyNotice(
                id: "sparkle",
                name: "Sparkle",
                version: "2.10.0",
                license: "MIT",
                summary: String(localized: "In-app software update framework", bundle: .module),
                sourceURL: httpsURL("https://github.com/sparkle-project/Sparkle/tree/2.10.0")
            ),
            ThirdPartyNotice(
                id: "yams",
                name: "Yams",
                version: "6.3.0",
                license: "MIT",
                summary: String(localized: "YAML parser and serializer", bundle: .module),
                sourceURL: httpsURL("https://github.com/jpsim/Yams/tree/6.3.0")
            ),
            ThirdPartyNotice(
                id: "keyboard-shortcuts",
                name: "KeyboardShortcuts",
                version: "3.1.0",
                license: "MIT",
                summary: String(localized: "Global keyboard shortcut recorder and handler", bundle: .module),
                sourceURL: httpsURL("https://github.com/sindresorhus/KeyboardShortcuts/tree/3.1.0")
            ),
        ]
    }

    /// Loads the bundled GPL-3.0 license text from `SettingsFeature`'s resource bundle.
    static func bundledGPL3Text(in bundle: Bundle = .module) -> String {
        if let url = bundle.url(forResource: "GPL-3.0", withExtension: "txt"),
            let text = try? String(contentsOf: url, encoding: .utf8),
            !text.isEmpty
        {
            return text
        }
        Log.settings.error("Bundled GPL-3.0.txt could not be loaded from SettingsFeature resources")
        return """
            GNU GENERAL PUBLIC LICENSE
            Version 3, 29 June 2007

            The full license text could not be loaded from the application bundle.
            You can view the GNU General Public License v3.0 at:
            https://www.gnu.org/licenses/gpl-3.0.html

            Source code for Mew is available at:
            https://github.com/JoJoJotarou/Mew
            """
    }

    private static func nonEmptyInfoString(_ key: String, in bundle: Bundle) -> String? {
        guard let raw = bundle.infoDictionary?[key] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func httpsURL(_ string: String) -> URL {
        guard let url = URL(string: string) else {
            preconditionFailure("Invalid static HTTPS URL: \(string)")
        }
        return url
    }
}
