import Darwin
import Foundation
import MachO
import Security
import SystemConfiguration
import os

/// Verified identity attributes extracted from an incoming XPC peer's audit token.
public struct CallerIdentity: Sendable, Equatable {
    public let effectiveUID: uid_t
    public let isValidSignature: Bool
    public let bundleIdentifier: String?
    public let teamIdentifier: String?
    public let isAppleGenericAnchored: Bool
    public let cdhash: Data?

    public init(
        effectiveUID: uid_t,
        isValidSignature: Bool,
        bundleIdentifier: String?,
        teamIdentifier: String?,
        isAppleGenericAnchored: Bool,
        cdhash: Data?
    ) {
        self.effectiveUID = effectiveUID
        self.isValidSignature = isValidSignature
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
        self.isAppleGenericAnchored = isAppleGenericAnchored
        self.cdhash = cdhash
    }
}

/// Expected peer policy derived from the host app bundle and the active macOS console session.
public struct ExpectedCaller: Sendable, Equatable {
    public let bundleIdentifier: String
    public let teamIdentifier: String
    public let expectedCDHash: Data?
    public let consoleUID: uid_t?

    public init(
        bundleIdentifier: String = HelperIdentity.appBundleIdentifier,
        teamIdentifier: String = "",
        expectedCDHash: Data? = nil,
        consoleUID: uid_t?
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
        self.expectedCDHash = expectedCDHash
        self.consoleUID = consoleUID
    }
}

public enum CallerRejection: Error, Sendable, Equatable {
    case missingAuditToken
    case invalidSignature
    case noActiveConsoleUser
    case consoleUserMismatch(callerUID: uid_t, consoleUID: uid_t)
    case bundleIdentifierMismatch(actual: String?, expected: String)
    case missingAppleGenericAnchor
    case teamIdentifierMismatch(actual: String?, expected: String)
    case missingExpectedCDHash
    case cdhashMismatch
}

/// Pure caller-authorization policy separated from macOS Security and SystemConfiguration APIs.
public enum CallerPolicy {
    public static func evaluate(
        caller: CallerIdentity,
        expected: ExpectedCaller
    ) -> Result<Void, CallerRejection> {
        guard caller.isValidSignature else {
            return .failure(.invalidSignature)
        }
        guard let consoleUID = expected.consoleUID else {
            return .failure(.noActiveConsoleUser)
        }
        guard caller.effectiveUID == consoleUID else {
            return .failure(.consoleUserMismatch(callerUID: caller.effectiveUID, consoleUID: consoleUID))
        }
        guard caller.bundleIdentifier == expected.bundleIdentifier else {
            return .failure(
                .bundleIdentifierMismatch(actual: caller.bundleIdentifier, expected: expected.bundleIdentifier)
            )
        }

        if !expected.teamIdentifier.isEmpty {
            guard caller.isAppleGenericAnchored else {
                return .failure(.missingAppleGenericAnchor)
            }
            guard caller.teamIdentifier == expected.teamIdentifier else {
                return .failure(
                    .teamIdentifierMismatch(actual: caller.teamIdentifier, expected: expected.teamIdentifier)
                )
            }
        } else {
            guard let expectedCDHash = expected.expectedCDHash, !expectedCDHash.isEmpty else {
                return .failure(.missingExpectedCDHash)
            }
            guard caller.cdhash == expectedCDHash else {
                return .failure(.cdhashMismatch)
            }
        }

        return .success(())
    }
}

/// Injectable authorizer checked on every incoming `NSXPCConnection`.
public protocol ConnectionAuthorizing: Sendable {
    func authorize(_ connection: NSXPCConnection) -> Result<Void, CallerRejection>
}

/// Signing information read from the host app bundle on disk.
public struct HostBundleSigningInfo: Sendable, Equatable {
    public let bundlePath: String
    public let bundleIdentifier: String?
    public let teamIdentifier: String
    public let cdhash: Data?
    public let isValidSignature: Bool

    public init(
        bundlePath: String,
        bundleIdentifier: String?,
        teamIdentifier: String,
        cdhash: Data?,
        isValidSignature: Bool
    ) {
        self.bundlePath = bundlePath
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
        self.cdhash = cdhash
        self.isValidSignature = isValidSignature
    }
}

/// Live XPC caller verifier backed by `audit_token_t`, `SecCodeCopyGuestWithAttributes`,
/// `audit_token_to_euid`, and `SCDynamicStoreCopyConsoleUser`.
public final class AuditTokenCallerVerifier: ConnectionAuthorizing, Sendable {
    private struct FileStatFingerprint: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int

        static func capture(atPath path: String) -> FileStatFingerprint? {
            var st = stat()
            guard Darwin.lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                return nil
            }
            return FileStatFingerprint(
                device: st.st_dev,
                inode: st.st_ino,
                size: st.st_size,
                mtimeSec: st.st_mtimespec.tv_sec,
                mtimeNsec: st.st_mtimespec.tv_nsec,
                ctimeSec: st.st_ctimespec.tv_sec,
                ctimeNsec: st.st_ctimespec.tv_nsec
            )
        }
    }

    private struct HostBundleStamp: Equatable, Sendable {
        let infoPlist: FileStatFingerprint
        let codeResources: FileStatFingerprint
        let mainExecutable: FileStatFingerprint

        static func capture(at bundleURL: URL) -> HostBundleStamp? {
            let contentsURL = bundleURL.appendingPathComponent("Contents", isDirectory: true)
            let infoPlistURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)
            let codeResourcesURL = contentsURL.appendingPathComponent(
                "_CodeSignature/CodeResources",
                isDirectory: false
            )
            guard let infoStamp = FileStatFingerprint.capture(atPath: infoPlistURL.path),
                let resourcesStamp = FileStatFingerprint.capture(atPath: codeResourcesURL.path)
            else {
                return nil
            }
            let executableName: String =
                if let data = try? Data(contentsOf: infoPlistURL),
                    let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
                    let dict = plist as? [String: Any],
                    let name = dict["CFBundleExecutable"] as? String,
                    !name.isEmpty
                {
                    name
                } else {
                    bundleURL.deletingPathExtension().lastPathComponent
                }
            let executableURL =
                contentsURL
                .appendingPathComponent("MacOS", isDirectory: true)
                .appendingPathComponent(executableName, isDirectory: false)
            guard let executableStamp = FileStatFingerprint.capture(atPath: executableURL.path) else {
                return nil
            }
            return HostBundleStamp(
                infoPlist: infoStamp,
                codeResources: resourcesStamp,
                mainExecutable: executableStamp
            )
        }
    }

    private struct CachedHostBundle: Sendable {
        let stamp: HostBundleStamp
        let info: HostBundleSigningInfo
    }

    public let expectedBundleIdentifier: String
    public let expectedTeamIdentifier: String
    public let expectedCDHash: Data?
    public let hostAppBundlePath: String?
    private let hostAppBundleURL: URL?
    private let revalidatesHostBundlePerConnection: Bool
    private let hostBundleInspector: @Sendable (URL) -> HostBundleSigningInfo?
    private let consoleUIDProvider: @Sendable () -> uid_t?
    private let cachedHostBundle: OSAllocatedUnfairLock<CachedHostBundle?>

    public init(
        expectedBundleIdentifier: String = HelperIdentity.appBundleIdentifier,
        expectedTeamIdentifier: String = "",
        expectedCDHash: Data? = nil,
        hostAppBundlePath: String? = nil,
        consoleUIDProvider: @escaping @Sendable () -> uid_t? = AuditTokenCallerVerifier.currentConsoleUID
    ) {
        self.expectedBundleIdentifier = expectedBundleIdentifier
        self.expectedTeamIdentifier = expectedTeamIdentifier
        self.expectedCDHash = expectedCDHash
        self.hostAppBundlePath = hostAppBundlePath
        self.hostAppBundleURL = hostAppBundlePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        self.revalidatesHostBundlePerConnection = false
        self.hostBundleInspector = AuditTokenCallerVerifier.inspectHostAppBundle
        self.consoleUIDProvider = consoleUIDProvider
        self.cachedHostBundle = OSAllocatedUnfairLock(initialState: nil)
    }

    private init(
        expectedBundleIdentifier: String,
        expectedTeamIdentifier: String,
        expectedCDHash: Data?,
        hostAppBundleURL: URL?,
        revalidatesHostBundlePerConnection: Bool,
        initialCache: CachedHostBundle?,
        hostBundleInspector: @escaping @Sendable (URL) -> HostBundleSigningInfo?,
        consoleUIDProvider: @escaping @Sendable () -> uid_t?
    ) {
        self.expectedBundleIdentifier = expectedBundleIdentifier
        self.expectedTeamIdentifier = expectedTeamIdentifier
        self.expectedCDHash = expectedCDHash
        self.hostAppBundlePath = hostAppBundleURL?.path
        self.hostAppBundleURL = hostAppBundleURL
        self.revalidatesHostBundlePerConnection = revalidatesHostBundlePerConnection
        self.hostBundleInspector = hostBundleInspector
        self.consoleUIDProvider = consoleUIDProvider
        self.cachedHostBundle = OSAllocatedUnfairLock(initialState: initialCache)
    }

    /// Returns the kernel-verified canonical URL of the current process's executable using
    /// `_NSGetExecutablePath` and `realpath(3)` (never trusting `argv[0]`).
    public static func currentExecutableURL() -> URL? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        guard size > 0, size <= UInt32(PATH_MAX * 4) else { return nil }
        var rawBuffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&rawBuffer, &size) == 0 else { return nil }

        var canonical = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard Darwin.realpath(&rawBuffer, &canonical) != nil else { return nil }
        let nulIndex = canonical.firstIndex(of: 0) ?? canonical.endIndex
        let bytes = canonical[..<nulIndex].map { UInt8(bitPattern: $0) }
        let path = String(decoding: bytes, as: UTF8.self)
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Creates a verifier pinned to the host app bundle 3 levels up from `Contents/Helpers/network-helper`.
    /// Fails closed (nil CDHash, empty team ID) if the host bundle cannot be resolved, is invalidly signed,
    /// or its signing identifier does not match `expectedBundleIdentifier`.
    ///
    /// On ad-hoc builds (`TEAM_ID` empty), host-bundle signing info is re-read on every incoming XPC
    /// connection so an in-place Sparkle update never leaves a resident helper pinned to a stale CDHash.
    public static func forHelperExecutable(
        at executableURL: URL? = nil,
        expectedBundleIdentifier: String = HelperIdentity.appBundleIdentifier,
        hostBundleInspector: @escaping @Sendable (URL) -> HostBundleSigningInfo? =
            AuditTokenCallerVerifier.inspectHostAppBundle,
        consoleUIDProvider: @escaping @Sendable () -> uid_t? = AuditTokenCallerVerifier.currentConsoleUID
    ) -> AuditTokenCallerVerifier {
        guard let resolvedExecutable = executableURL ?? currentExecutableURL(),
            let bundleURL = resolveHostAppBundleURL(fromHelperExecutableURL: resolvedExecutable),
            let info = hostBundleInspector(bundleURL),
            info.isValidSignature,
            info.bundleIdentifier == expectedBundleIdentifier
        else {
            return AuditTokenCallerVerifier(
                expectedBundleIdentifier: expectedBundleIdentifier,
                expectedTeamIdentifier: "",
                expectedCDHash: nil,
                hostAppBundleURL: nil,
                revalidatesHostBundlePerConnection: false,
                initialCache: nil,
                hostBundleInspector: hostBundleInspector,
                consoleUIDProvider: consoleUIDProvider
            )
        }
        let resolvedBundleURL = URL(fileURLWithPath: info.bundlePath, isDirectory: true)
        // Team-signed builds authenticate peers by `anchor apple generic` + bundle ID + Team ID,
        // which stays stable across updates without re-hashing the whole .app bundle per connection.
        // Ad-hoc builds revalidate on disk only when the bundle's Info.plist, CodeResources, or
        // main executable stat fingerprint changes (e.g. after an in-place update or re-sign).
        let shouldRevalidatePerConnection = info.teamIdentifier.isEmpty
        let initialCache: CachedHostBundle? =
            if shouldRevalidatePerConnection, let stamp = HostBundleStamp.capture(at: resolvedBundleURL) {
                CachedHostBundle(stamp: stamp, info: info)
            } else {
                nil
            }
        return AuditTokenCallerVerifier(
            expectedBundleIdentifier: expectedBundleIdentifier,
            expectedTeamIdentifier: info.teamIdentifier,
            expectedCDHash: info.cdhash,
            hostAppBundleURL: resolvedBundleURL,
            revalidatesHostBundlePerConnection: shouldRevalidatePerConnection,
            initialCache: initialCache,
            hostBundleInspector: hostBundleInspector,
            consoleUIDProvider: consoleUIDProvider
        )
    }

    public func authorize(_ connection: NSXPCConnection) -> Result<Void, CallerRejection> {
        guard let auditToken = Self.extractAuditToken(from: connection) else {
            return .failure(.missingAuditToken)
        }

        // Cheap console-UID gate BEFORE touching Security.framework to prevent unauthenticated CPU DoS.
        guard let consoleUID = consoleUIDProvider() else {
            return .failure(.noActiveConsoleUser)
        }
        let callerEUID = audit_token_to_euid(auditToken)
        guard callerEUID == consoleUID else {
            return .failure(.consoleUserMismatch(callerUID: callerEUID, consoleUID: consoleUID))
        }

        let resolvedExpected = resolveExpectedCaller(consoleUID: consoleUID)
        let caller = Self.inspectCaller(
            auditToken: auditToken,
            checkAppleGenericAnchor: !resolvedExpected.teamIdentifier.isEmpty
        )
        return CallerPolicy.evaluate(caller: caller, expected: resolvedExpected)
    }

    /// Resolves the active `ExpectedCaller` policy, refreshing the host bundle's CDHash/team ID
    /// when configured for per-connection revalidation (handling Sparkle in-place updates cleanly)
    /// while caching the full `SecStaticCodeCheckValidity` result until the bundle's signature
    /// files change on disk.
    public func resolveExpectedCaller(consoleUID: uid_t?) -> ExpectedCaller {
        if revalidatesHostBundlePerConnection, let hostAppBundleURL {
            let currentStamp = HostBundleStamp.capture(at: hostAppBundleURL)
            if let currentStamp,
                let cachedInfo = cachedHostBundle.withLock({ cached -> HostBundleSigningInfo? in
                    guard let cached, cached.stamp == currentStamp else { return nil }
                    return cached.info
                })
            {
                return ExpectedCaller(
                    bundleIdentifier: expectedBundleIdentifier,
                    teamIdentifier: cachedInfo.teamIdentifier,
                    expectedCDHash: cachedInfo.cdhash,
                    consoleUID: consoleUID
                )
            }

            guard let info = hostBundleInspector(hostAppBundleURL),
                info.isValidSignature,
                info.bundleIdentifier == expectedBundleIdentifier
            else {
                cachedHostBundle.withLock { $0 = nil }
                return ExpectedCaller(
                    bundleIdentifier: expectedBundleIdentifier,
                    teamIdentifier: "",
                    expectedCDHash: nil,
                    consoleUID: consoleUID
                )
            }
            if let currentStamp {
                cachedHostBundle.withLock { $0 = CachedHostBundle(stamp: currentStamp, info: info) }
            }
            return ExpectedCaller(
                bundleIdentifier: expectedBundleIdentifier,
                teamIdentifier: info.teamIdentifier,
                expectedCDHash: info.cdhash,
                consoleUID: consoleUID
            )
        }
        return ExpectedCaller(
            bundleIdentifier: expectedBundleIdentifier,
            teamIdentifier: expectedTeamIdentifier,
            expectedCDHash: expectedCDHash,
            consoleUID: consoleUID
        )
    }

    /// Resolves `<App>.app` 3 levels above `<App>.app/Contents/Helpers/network-helper`.
    public static func resolveHostAppBundleURL(fromHelperExecutableURL executableURL: URL) -> URL? {
        let resolved = executableURL.standardizedFileURL.resolvingSymlinksInPath()
        let helpersDir = resolved.deletingLastPathComponent()
        let contentsDir = helpersDir.deletingLastPathComponent()
        let appBundle = contentsDir.deletingLastPathComponent()

        guard helpersDir.lastPathComponent == "Helpers",
            contentsDir.lastPathComponent == "Contents",
            appBundle.pathExtension == "app"
        else {
            return nil
        }
        return appBundle
    }

    public static func inspectHostAppBundle(at bundleURL: URL) -> HostBundleSigningInfo? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
            let staticCode
        else {
            return nil
        }
        let checkFlags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        let isValid = SecStaticCodeCheckValidity(staticCode, checkFlags, nil) == errSecSuccess
        var infoRef: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, infoFlags, &infoRef) == errSecSuccess,
            let info = infoRef as? [String: Any]
        else {
            return nil
        }
        return HostBundleSigningInfo(
            bundlePath: bundleURL.path,
            bundleIdentifier: info[kSecCodeInfoIdentifier as String] as? String,
            teamIdentifier: (info[kSecCodeInfoTeamIdentifier as String] as? String) ?? "",
            cdhash: info[kSecCodeInfoUnique as String] as? Data,
            isValidSignature: isValid
        )
    }

    /// Returns the currently logged-in macOS GUI console user's non-root UID, or `nil` when at the login window.
    public static func currentConsoleUID() -> uid_t? {
        var uid: uid_t = 0
        guard let username = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) as String?,
            !username.isEmpty,
            username != "loginwindow",
            uid != 0
        else {
            return nil
        }
        return uid
    }

    /// Extracts the peer `audit_token_t` from `NSXPCConnection`.
    ///
    /// Note: `NSXPCConnection.auditToken` is an undocumented Foundation property on macOS;
    /// we verify `responds(to:)` before reading via KVC so a future SDK removal fails closed
    /// with `nil` (`.missingAuditToken`) instead of raising `NSUnknownKeyException`.
    public static func extractAuditToken(from connection: NSXPCConnection) -> audit_token_t? {
        let selector = NSSelectorFromString("auditToken")
        guard connection.responds(to: selector),
            let value = connection.value(forKey: "auditToken") as? NSValue
        else {
            return nil
        }
        var size = 0
        NSGetSizeAndAlignment(value.objCType, &size, nil)
        guard size == MemoryLayout<audit_token_t>.size else {
            return nil
        }
        var token = audit_token_t()
        value.getValue(&token, size: MemoryLayout<audit_token_t>.size)
        return token
    }

    public static func inspectCaller(
        auditToken: audit_token_t,
        checkAppleGenericAnchor: Bool = true
    ) -> CallerIdentity {
        let euid = audit_token_to_euid(auditToken)
        let tokenData = withUnsafeBytes(of: auditToken) { Data($0) }
        let attributes: [CFString: Any] = [kSecGuestAttributeAudit: tokenData]

        var guestCode: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &guestCode) == errSecSuccess,
            let guestCode
        else {
            return CallerIdentity(
                effectiveUID: euid,
                isValidSignature: false,
                bundleIdentifier: nil,
                teamIdentifier: nil,
                isAppleGenericAnchored: false,
                cdhash: nil
            )
        }

        let isValid = SecCodeCheckValidity(guestCode, [], nil) == errSecSuccess

        let isAppleAnchored: Bool
        if checkAppleGenericAnchor {
            var appleGenericReq: SecRequirement?
            if SecRequirementCreateWithString("anchor apple generic" as CFString, [], &appleGenericReq)
                == errSecSuccess,
                let appleGenericReq
            {
                isAppleAnchored = SecCodeCheckValidity(guestCode, [], appleGenericReq) == errSecSuccess
            } else {
                isAppleAnchored = false
            }
        } else {
            isAppleAnchored = false
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(guestCode, [], &staticCode) == errSecSuccess,
            let staticCode
        else {
            return CallerIdentity(
                effectiveUID: euid,
                isValidSignature: false,
                bundleIdentifier: nil,
                teamIdentifier: nil,
                isAppleGenericAnchored: isAppleAnchored,
                cdhash: nil
            )
        }

        var infoRef: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoRef) == errSecSuccess,
            let info = infoRef as? [String: Any]
        else {
            return CallerIdentity(
                effectiveUID: euid,
                isValidSignature: false,
                bundleIdentifier: nil,
                teamIdentifier: nil,
                isAppleGenericAnchored: isAppleAnchored,
                cdhash: nil
            )
        }

        return CallerIdentity(
            effectiveUID: euid,
            isValidSignature: isValid,
            bundleIdentifier: info[kSecCodeInfoIdentifier as String] as? String,
            teamIdentifier: info[kSecCodeInfoTeamIdentifier as String] as? String,
            isAppleGenericAnchored: isAppleAnchored,
            cdhash: info[kSecCodeInfoUnique as String] as? Data
        )
    }
}

public typealias LiveConnectionAuthorizer = AuditTokenCallerVerifier
