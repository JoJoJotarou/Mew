import Dispatch
import Foundation
import SystemConfiguration
import os

/// Snapshot of an enabled macOS `SCNetworkService` that supports the Proxies protocol.
public struct SystemProxyServiceRecord: Sendable, Equatable {
    public let id: String
    public let name: String
    public let proxies: ServiceProxyState

    public init(id: String, name: String, proxies: ServiceProxyState) {
        self.id = id
        self.name = name
        self.proxies = proxies
    }
}

public enum SystemProxyBackendError: Error, Sendable, Equatable {
    case lockFailed(String)
    case readFailed(String)
    case writeFailed(String)
    case commitFailed(String)
    case applyFailed(String)
}

/// Locked transactional session over macOS system proxy preferences.
public protocol SystemProxySession {
    func enabledServices() throws(SystemProxyBackendError) -> [SystemProxyServiceRecord]
    func readProxies(serviceID: String) throws(SystemProxyBackendError) -> ServiceProxyState?
    func writeProxies(serviceID: String, state: ServiceProxyState) throws(SystemProxyBackendError)
    func commitAndApply() throws(SystemProxyBackendError)
}

/// Abstraction over macOS `SCPreferences` so `SystemProxyExecutor` can be tested in full isolation.
public protocol SystemProxyBackend: Sendable {
    func withLockedSession<T: Sendable>(
        _ body: @Sendable (any SystemProxySession) throws(SystemProxyBackendError) -> T
    ) throws(SystemProxyBackendError) -> T
}

/// Production `SCPreferences` backend for the root helper.
///
/// Only mutates HTTP, HTTPS, SOCKS, `ExceptionsList`, `ExcludeSimpleHostnames`,
/// `ProxyAutoConfigEnable`, and `ProxyAutoDiscoveryEnable` keys; all unrelated proxy keys
/// (PAC URL, FTP, etc.) are preserved verbatim.
public final class LiveSCPreferencesBackend: SystemProxyBackend {
    private let preferencesName: String

    public init(preferencesName: String = HelperIdentity.machServiceName) {
        self.preferencesName = preferencesName
    }

    public func withLockedSession<T: Sendable>(
        _ body: @Sendable (any SystemProxySession) throws(SystemProxyBackendError) -> T
    ) throws(SystemProxyBackendError) -> T {
        guard let preferences = SCPreferencesCreate(nil, preferencesName as CFString, nil) else {
            throw .lockFailed(Self.lastSCErrorDescription())
        }
        guard SCPreferencesLock(preferences, true) else {
            throw .lockFailed(Self.lastSCErrorDescription())
        }
        defer {
            SCPreferencesUnlock(preferences)
        }

        let session = LiveSCPreferencesSession(preferences: preferences)
        return try body(session)
    }

    /// Decodes the fields Mew manages from a raw `kSCNetworkProtocolTypeProxies` dictionary.
    public static func decodeServiceProxyState(from dictionary: [String: Any]) -> ServiceProxyState {
        let http = ProtocolProxySetting(
            enabled: parseBool(dictionary[kSCPropNetProxiesHTTPEnable as String]) ?? false,
            host: parseHost(dictionary[kSCPropNetProxiesHTTPProxy as String]),
            port: parsePort(dictionary[kSCPropNetProxiesHTTPPort as String])
        )
        let https = ProtocolProxySetting(
            enabled: parseBool(dictionary[kSCPropNetProxiesHTTPSEnable as String]) ?? false,
            host: parseHost(dictionary[kSCPropNetProxiesHTTPSProxy as String]),
            port: parsePort(dictionary[kSCPropNetProxiesHTTPSPort as String])
        )
        let socks = ProtocolProxySetting(
            enabled: parseBool(dictionary[kSCPropNetProxiesSOCKSEnable as String]) ?? false,
            host: parseHost(dictionary[kSCPropNetProxiesSOCKSProxy as String]),
            port: parsePort(dictionary[kSCPropNetProxiesSOCKSPort as String])
        )

        let bypassDomains: [String]?
        if let rawExceptions = dictionary[kSCPropNetProxiesExceptionsList as String] {
            if let strings = rawExceptions as? [String] {
                bypassDomains = strings
            } else if let array = rawExceptions as? [Any] {
                bypassDomains = array.compactMap { $0 as? String }
            } else {
                bypassDomains = nil
            }
        } else {
            bypassDomains = nil
        }

        let excludeSimpleHostnames = parseBool(
            dictionary[kSCPropNetProxiesExcludeSimpleHostnames as String]
        )
        let autoConfigEnabled = parseBool(
            dictionary[kSCPropNetProxiesProxyAutoConfigEnable as String]
        )
        let autoDiscoveryEnabled = parseBool(
            dictionary[kSCPropNetProxiesProxyAutoDiscoveryEnable as String]
        )

        return ServiceProxyState(
            http: http,
            https: https,
            socks: socks,
            bypassDomains: bypassDomains,
            excludeSimpleHostnames: excludeSimpleHostnames,
            autoConfigEnabled: autoConfigEnabled,
            autoDiscoveryEnabled: autoDiscoveryEnabled
        )
    }

    /// Merges `state` into `existing` without altering any unrelated proxy dictionary keys.
    public static func mergeServiceProxyState(
        _ state: ServiceProxyState,
        into existing: [String: Any]
    ) -> [String: Any] {
        var result = existing

        applyProtocol(
            state.http,
            enableKey: kSCPropNetProxiesHTTPEnable as String,
            hostKey: kSCPropNetProxiesHTTPProxy as String,
            portKey: kSCPropNetProxiesHTTPPort as String,
            into: &result
        )
        applyProtocol(
            state.https,
            enableKey: kSCPropNetProxiesHTTPSEnable as String,
            hostKey: kSCPropNetProxiesHTTPSProxy as String,
            portKey: kSCPropNetProxiesHTTPSPort as String,
            into: &result
        )
        applyProtocol(
            state.socks,
            enableKey: kSCPropNetProxiesSOCKSEnable as String,
            hostKey: kSCPropNetProxiesSOCKSProxy as String,
            portKey: kSCPropNetProxiesSOCKSPort as String,
            into: &result
        )

        if let bypassDomains = state.bypassDomains {
            result[kSCPropNetProxiesExceptionsList as String] = bypassDomains
        } else {
            result.removeValue(forKey: kSCPropNetProxiesExceptionsList as String)
        }

        if let excludeSimpleHostnames = state.excludeSimpleHostnames {
            result[kSCPropNetProxiesExcludeSimpleHostnames as String] = excludeSimpleHostnames ? 1 : 0
        } else {
            result.removeValue(forKey: kSCPropNetProxiesExcludeSimpleHostnames as String)
        }

        if let autoConfigEnabled = state.autoConfigEnabled {
            result[kSCPropNetProxiesProxyAutoConfigEnable as String] = autoConfigEnabled ? 1 : 0
        } else {
            result.removeValue(forKey: kSCPropNetProxiesProxyAutoConfigEnable as String)
        }

        if let autoDiscoveryEnabled = state.autoDiscoveryEnabled {
            result[kSCPropNetProxiesProxyAutoDiscoveryEnable as String] = autoDiscoveryEnabled ? 1 : 0
        } else {
            result.removeValue(forKey: kSCPropNetProxiesProxyAutoDiscoveryEnable as String)
        }

        return result
    }

    private static func applyProtocol(
        _ setting: ProtocolProxySetting,
        enableKey: String,
        hostKey: String,
        portKey: String,
        into dictionary: inout [String: Any]
    ) {
        dictionary[enableKey] = setting.enabled ? 1 : 0
        if let host = setting.host, !host.isEmpty {
            dictionary[hostKey] = host
        } else {
            dictionary.removeValue(forKey: hostKey)
        }
        if let port = setting.port {
            dictionary[portKey] = port
        } else {
            dictionary.removeValue(forKey: portKey)
        }
    }

    private static func parseBool(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        if let bool = value as? Bool {
            return bool
        }
        if let int = value as? Int {
            return int != 0
        }
        if let number = value as? NSNumber {
            return number.intValue != 0
        }
        return nil
    }

    private static func parseHost(_ value: Any?) -> String? {
        guard let host = value as? String, !host.isEmpty else {
            return nil
        }
        return host
    }

    private static func parsePort(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if value is Bool {
            return nil
        }
        if let int = value as? Int {
            return (1...65535).contains(int) ? int : nil
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return nil
            }
            let int = number.intValue
            return (1...65535).contains(int) ? int : nil
        }
        return nil
    }

    fileprivate static func lastSCErrorDescription() -> String {
        let code = SCError()
        let message = String(cString: SCErrorString(code))
        return "\(message) (\(code))"
    }
}

private final class LiveSCPreferencesSession: SystemProxySession {
    private let preferences: SCPreferences

    init(preferences: SCPreferences) {
        self.preferences = preferences
    }

    func enabledServices() throws(SystemProxyBackendError) -> [SystemProxyServiceRecord] {
        guard let currentSet = SCNetworkSetCopyCurrent(preferences) else {
            throw .readFailed(LiveSCPreferencesBackend.lastSCErrorDescription())
        }
        guard let services = SCNetworkSetCopyServices(currentSet) as? [SCNetworkService] else {
            throw .readFailed(LiveSCPreferencesBackend.lastSCErrorDescription())
        }

        var records: [SystemProxyServiceRecord] = []
        for service in services {
            guard SCNetworkServiceGetEnabled(service) else { continue }
            guard let serviceID = SCNetworkServiceGetServiceID(service) as String? else { continue }
            guard let proxyProtocol = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies),
                SCNetworkProtocolGetEnabled(proxyProtocol)
            else {
                continue
            }
            let name = (SCNetworkServiceGetName(service) as String?) ?? serviceID
            let configuration = (SCNetworkProtocolGetConfiguration(proxyProtocol) as? [String: Any]) ?? [:]
            let proxies = LiveSCPreferencesBackend.decodeServiceProxyState(from: configuration)
            records.append(SystemProxyServiceRecord(id: serviceID, name: name, proxies: proxies))
        }
        return records
    }

    func readProxies(serviceID: String) throws(SystemProxyBackendError) -> ServiceProxyState? {
        guard let service = SCNetworkServiceCopy(preferences, serviceID as CFString) else {
            return nil
        }
        guard let proxyProtocol = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies) else {
            return nil
        }
        let configuration = (SCNetworkProtocolGetConfiguration(proxyProtocol) as? [String: Any]) ?? [:]
        return LiveSCPreferencesBackend.decodeServiceProxyState(from: configuration)
    }

    func writeProxies(serviceID: String, state: ServiceProxyState) throws(SystemProxyBackendError) {
        guard let service = SCNetworkServiceCopy(preferences, serviceID as CFString) else {
            throw .writeFailed("Network service \(serviceID) not found")
        }
        guard let proxyProtocol = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies) else {
            throw .writeFailed("Proxies protocol missing for service \(serviceID)")
        }
        let existing = (SCNetworkProtocolGetConfiguration(proxyProtocol) as? [String: Any]) ?? [:]
        let merged = LiveSCPreferencesBackend.mergeServiceProxyState(state, into: existing)
        guard SCNetworkProtocolSetConfiguration(proxyProtocol, merged as CFDictionary) else {
            throw .writeFailed(LiveSCPreferencesBackend.lastSCErrorDescription())
        }
    }

    func commitAndApply() throws(SystemProxyBackendError) {
        guard SCPreferencesCommitChanges(preferences) else {
            throw .commitFailed(LiveSCPreferencesBackend.lastSCErrorDescription())
        }
        guard SCPreferencesApplyChanges(preferences) else {
            throw .applyFailed(LiveSCPreferencesBackend.lastSCErrorDescription())
        }
        SCPreferencesSynchronize(preferences)
    }
}

/// Serialized executor applying and restoring macOS system proxy settings with write-before-mutate
/// crash recovery and per-protocol preservation of third-party edits.
public actor SystemProxyExecutor {
    private enum ApplyOutcome: Sendable {
        case applied
        case noEligibleServices
        case journalWriteFailed(SystemProxyJournalError)
    }

    private let backend: any SystemProxyBackend
    private let journalStore: SystemProxyJournalStore
    private let executionQueue = DispatchQueue(
        label: "io.github.jojojotarou.mew.helper.system-proxy-executor",
        qos: .userInitiated
    )

    public init(
        backend: any SystemProxyBackend = LiveSCPreferencesBackend(),
        journalStore: SystemProxyJournalStore = SystemProxyJournalStore()
    ) {
        self.backend = backend
        self.journalStore = journalStore
    }

    public func setSystemProxy(_ request: SetSystemProxyRequest) async -> HelperResponse<HelperAck> {
        if case .failure(let validationError) = HelperValidator.validateSetSystemProxyRequest(request) {
            return .failure(
                code: .invalidRequest,
                message: "Invalid setSystemProxy request: \(validationError)"
            )
        }

        let backend = self.backend
        let store = self.journalStore
        return await runSerialized {
            let existingJournal: SystemProxyJournal?
            do {
                existingJournal = try store.read()
            } catch {
                Log.helper.error(
                    "Failed to read existing system proxy journal: \(String(describing: error), privacy: .public)"
                )
                return .failure(
                    code: .proxyFailed,
                    message: "Failed to read system proxy recovery journal: \(error)"
                )
            }

            let endpoint = ProtocolProxySetting(
                enabled: true,
                host: request.host,
                port: request.mixedPort
            )
            let appliedState = ServiceProxyState(
                http: endpoint,
                https: endpoint,
                socks: endpoint,
                bypassDomains: request.bypassDomains,
                excludeSimpleHostnames: true,
                autoConfigEnabled: false,
                autoDiscoveryEnabled: false
            )

            do throws(SystemProxyBackendError) {
                let outcome = try backend.withLockedSession { session throws(SystemProxyBackendError) -> ApplyOutcome in
                    let services = try session.enabledServices()
                    if services.isEmpty && existingJournal == nil {
                        return .noEligibleServices
                    }

                    let existingEntriesByID = Dictionary(
                        (existingJournal?.entries ?? []).map { ($0.serviceID, $0) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    let seenServiceIDs = Set(services.map(\.id))

                    var newEntries: [ServiceProxyJournalEntry] = []
                    newEntries.reserveCapacity(services.count + existingEntriesByID.count)

                    for service in services {
                        let existingEntry = existingEntriesByID[service.id]
                        let original = existingEntry?.original ?? service.proxies
                        var previousApplied: [ServiceProxyState] = []
                        if let existingEntry {
                            for state in existingEntry.allAppliedStates
                            where state != appliedState && !previousApplied.contains(state) {
                                previousApplied.append(state)
                                if previousApplied.count >= ServiceProxyJournalEntry.maxPreviousAppliedCount {
                                    break
                                }
                            }
                        }
                        newEntries.append(
                            ServiceProxyJournalEntry(
                                serviceID: service.id,
                                original: original,
                                applied: appliedState,
                                previousApplied: previousApplied
                            )
                        )
                    }

                    // Retain previously-journaled services that are temporarily disabled so recovery never loses them.
                    if let existingJournal {
                        for entry in existingJournal.entries where !seenServiceIDs.contains(entry.serviceID) {
                            newEntries.append(entry)
                        }
                    }

                    let newJournal = SystemProxyJournal(entries: newEntries)

                    // Write-before-mutate: persist journal before touching SCPreferences.
                    do throws(SystemProxyJournalError) {
                        try store.write(newJournal)
                    } catch {
                        return .journalWriteFailed(error)
                    }

                    for service in services {
                        try session.writeProxies(serviceID: service.id, state: appliedState)
                    }
                    if !services.isEmpty {
                        try session.commitAndApply()
                    }
                    return .applied
                }

                switch outcome {
                case .applied:
                    return .ok(HelperAck())
                case .noEligibleServices:
                    return .failure(
                        code: .proxyFailed,
                        message: "No eligible network services support system proxy settings"
                    )
                case .journalWriteFailed(let error):
                    Log.helper.error(
                        "Failed to write system proxy journal: \(String(describing: error), privacy: .public)"
                    )
                    return .failure(
                        code: .proxyFailed,
                        message: "Failed to persist system proxy recovery journal: \(error)"
                    )
                }
            } catch {
                Log.helper.error(
                    "System proxy apply failed: \(String(describing: error), privacy: .public)"
                )
                Self.reconcileJournalAfterApplyFailure(
                    error,
                    previousJournal: existingJournal,
                    journalStore: store
                )
                return .failure(
                    code: .proxyFailed,
                    message: "Failed to apply system proxy settings: \(error)"
                )
            }
        }
    }

    public func restoreSystemProxy() async -> HelperResponse<HelperAck> {
        await performRestore(isRecovery: false)
    }

    public func recoverIfNeeded() async -> HelperResponse<HelperAck> {
        await performRestore(isRecovery: true)
    }

    private func performRestore(isRecovery: Bool) async -> HelperResponse<HelperAck> {
        let backend = self.backend
        let store = self.journalStore
        return await runSerialized {
            let journal: SystemProxyJournal?
            do {
                journal = try store.read()
            } catch {
                Log.helper.error(
                    "Failed to read system proxy journal during restore: \(String(describing: error), privacy: .public)"
                )
                return .failure(
                    code: .proxyFailed,
                    message: "Failed to read system proxy recovery journal: \(error)"
                )
            }

            guard let journal else {
                return .ok(HelperAck())
            }

            if isRecovery {
                Log.helper.notice(
                    "Recovering system proxy settings for \(journal.entries.count, privacy: .public) service(s)"
                )
            }

            do {
                if !journal.entries.isEmpty {
                    try backend.withLockedSession { session throws(SystemProxyBackendError) in
                        var wroteAny = false
                        for entry in journal.entries {
                            guard let current = try session.readProxies(serviceID: entry.serviceID) else {
                                continue
                            }
                            let restored = SystemProxyJournal.computeRestoredState(
                                current: current,
                                entry: entry
                            )
                            if restored != current {
                                try session.writeProxies(serviceID: entry.serviceID, state: restored)
                                wroteAny = true
                            }
                        }
                        if wroteAny {
                            try session.commitAndApply()
                        }
                    }
                }
            } catch {
                Log.helper.error(
                    "System proxy restore failed (journal retained): \(String(describing: error), privacy: .public)"
                )
                return .failure(
                    code: .proxyFailed,
                    message: "Failed to restore system proxy settings: \(error)"
                )
            }

            do {
                try store.remove()
            } catch {
                Log.helper.error(
                    "Failed to remove system proxy journal after restore: \(String(describing: error), privacy: .public)"
                )
                return .failure(
                    code: .proxyFailed,
                    message: "Restored system proxy settings, but failed to remove recovery journal: \(error)"
                )
            }

            return .ok(HelperAck())
        }
    }

    private func runSerialized<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let queue = executionQueue
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }

    private static func reconcileJournalAfterApplyFailure(
        _ error: SystemProxyBackendError,
        previousJournal: SystemProxyJournal?,
        journalStore: SystemProxyJournalStore
    ) {
        switch error {
        case .lockFailed, .readFailed:
            // Journal was not written yet.
            return
        case .writeFailed, .commitFailed:
            // SCPreferencesCommitChanges is atomic; uncommitted writes did not take effect.
            if let previousJournal {
                do {
                    try journalStore.write(previousJournal)
                } catch {
                    Log.helper.error(
                        "Failed to restore previous system proxy journal after apply failure: \(String(describing: error), privacy: .public)"
                    )
                }
            } else {
                do {
                    try journalStore.remove()
                } catch {
                    Log.helper.error(
                        "Failed to remove uncommitted system proxy journal after apply failure: \(String(describing: error), privacy: .public)"
                    )
                }
            }
        case .applyFailed:
            // Commit already succeeded; keep the new journal so recovery can restore committed state.
            return
        }
    }
}
