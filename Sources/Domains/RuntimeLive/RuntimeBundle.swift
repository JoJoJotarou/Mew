import Foundation
import Runtime

/// Typed errors thrown when resolving a `RuntimeBundle` from an app bundle.
public enum RuntimeBundleError: Error, Equatable, Sendable {
    case missingCoreVersion
}

/// Resolves the bundled mihomo core, supervisor, GEO data, expected version, and runtime
/// home/log paths from an app bundle and data root directory.
public struct RuntimeBundle: Equatable, Sendable {
    public let core: URL
    public let supervisor: URL
    public let geoData: URL
    public let version: String
    public let home: URL
    public let logsDirectory: URL

    public init(core: URL, supervisor: URL, geoData: URL, version: String, home: URL) {
        self.core = core
        self.supervisor = supervisor
        self.geoData = geoData
        self.version = version
        self.home = home
        self.logsDirectory = home.appending(path: "logs")
    }

    /// Resolves paths inside `bundle` (default `.main`) and `dataRoot`:
    /// - `core`: `Contents/Helpers/mihomo`
    /// - `supervisor`: `Contents/Helpers/core-supervisor`
    /// - `geoData`: `Contents/Resources/Geo`
    /// - `version`: `Info.plist`'s `MewCoreVersion`
    /// - `home`: `<dataRoot>/Runtime`
    /// - `logsDirectory`: `<dataRoot>/Runtime/logs`
    public init(bundle: Bundle = .main, dataRoot: URL) throws(RuntimeBundleError) {
        let contents = bundle.bundleURL.appending(path: "Contents")
        let core = contents.appending(path: "Helpers/mihomo")
        let supervisor = contents.appending(path: "Helpers/core-supervisor")
        let geoData = bundle.resourceURL?.appending(path: "Geo") ?? contents.appending(path: "Resources/Geo")
        guard let version = bundle.infoDictionary?["MewCoreVersion"] as? String, !version.isEmpty else {
            throw .missingCoreVersion
        }
        let home = dataRoot.appending(path: "Runtime")
        self.init(core: core, supervisor: supervisor, geoData: geoData, version: version, home: home)
    }

    /// Creates a `LiveCoreProcess` configured with this bundle's paths and expected version.
    public func makeProcess(
        readyTimeout: Duration = .seconds(10),
        makeClient: @escaping LiveCoreProcess.MakeClient
    ) -> LiveCoreProcess {
        LiveCoreProcess(
            core: core,
            supervisor: supervisor,
            geoData: geoData,
            version: version,
            home: home,
            readyTimeout: readyTimeout,
            makeClient: makeClient
        )
    }

    /// Creates a `HelperCoreProcess` that runs unprivileged `LiveCoreProcess` for normal and
    /// System Proxy traffic and escalates to the privileged root helper on demand for TUN Mode.
    public func makeHybridProcess(
        helperClient: any HelperClient,
        readyTimeout: Duration = .seconds(10),
        makeClient: @escaping LiveCoreProcess.MakeClient
    ) -> HelperCoreProcess {
        let fallback = makeProcess(readyTimeout: readyTimeout, makeClient: makeClient)
        return HelperCoreProcess(
            helperClient: helperClient,
            fallback: fallback,
            coreBinaryURL: core,
            expectedHostAppBundlePath: Self.canonicalAppBundlePath(forCoreURL: core),
            expectedVersion: version,
            readyTimeout: readyTimeout,
            makeClient: makeClient
        )
    }

    private static func canonicalAppBundlePath(forCoreURL coreURL: URL) -> String? {
        let resolved = coreURL.standardizedFileURL.resolvingSymlinksInPath()
        let helpersDir = resolved.deletingLastPathComponent()
        let contentsDir = helpersDir.deletingLastPathComponent()
        let appBundle = contentsDir.deletingLastPathComponent()
        guard helpersDir.lastPathComponent == "Helpers",
            contentsDir.lastPathComponent == "Contents",
            appBundle.pathExtension == "app"
        else {
            return nil
        }
        return appBundle.path
    }

    /// Most recent modification date across runtime GEO files in `home`, falling back to
    /// bundled GEO files in `geoData` before the core has copied them.
    public func geoUpdatedAt() -> Date? {
        latestGeoModificationDate(in: home) ?? latestGeoModificationDate(in: geoData)
    }

    private func latestGeoModificationDate(in directory: URL) -> Date? {
        let manager = FileManager.default
        return LiveCoreProcess.geoFiles.compactMap { name -> Date? in
            let url = directory.appending(path: name)
            guard let attributes = try? manager.attributesOfItem(atPath: url.path) else { return nil }
            return attributes[.modificationDate] as? Date
        }.max()
    }
}
