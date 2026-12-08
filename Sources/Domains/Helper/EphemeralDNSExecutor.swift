import CoreFoundation
import Foundation
import SystemConfiguration
import os

/// Errors raised by an `EphemeralDNSBackend` while publishing or clearing ephemeral DNS state.
public enum EphemeralDNSError: Error, Sendable, Equatable {
    case storeUnavailable
    case publishFailed(String)
    case clearFailed(String)
}

/// DNS resolver payload published under `State:/Network/Service/<service>/DNS` while TUN is active.
public struct EphemeralDNSPayload: Sendable, Equatable {
    public let serverAddresses: [String]
    public let supplementalMatchDomains: [String]
    public let supplementalMatchOrders: [Int]

    public init(
        serverAddresses: [String],
        supplementalMatchDomains: [String] = [""],
        supplementalMatchOrders: [Int] = [1]
    ) {
        self.serverAddresses = serverAddresses
        self.supplementalMatchDomains = supplementalMatchDomains
        self.supplementalMatchOrders = supplementalMatchOrders
    }

    public var isValid: Bool {
        !serverAddresses.isEmpty
            && !supplementalMatchDomains.isEmpty
            && supplementalMatchDomains.count == supplementalMatchOrders.count
    }

    public func toDynamicStoreDictionary() -> [String: Any] {
        [
            kSCPropNetDNSServerAddresses as String: serverAddresses,
            kSCPropNetDNSSupplementalMatchDomains as String: supplementalMatchDomains,
            kSCPropNetDNSSupplementalMatchOrders as String: supplementalMatchOrders,
        ]
    }
}

/// Low-level store abstraction for ephemeral `SCDynamicStore` DNS entries so unit tests never touch live macOS state.
public protocol EphemeralDNSBackend: Sendable {
    func publishDNS(key: String, payload: EphemeralDNSPayload) throws(EphemeralDNSError)
    func clearDNS(key: String) throws(EphemeralDNSError)
}

/// Production `SCDynamicStore` backend using session keys (`kSCDynamicStoreUseSessionKeys`) so `configd`
/// automatically removes the ephemeral DNS key if `network-helper` crashes or exits unexpectedly.
public final class LiveSCDynamicStoreDNSBackend: EphemeralDNSBackend {
    private let storeName: String
    private let storeLock = OSAllocatedUnfairLock<SCDynamicStore?>(uncheckedState: nil)

    public init(storeName: String = HelperIdentity.machServiceName) {
        self.storeName = storeName
    }

    public func publishDNS(key: String, payload: EphemeralDNSPayload) throws(EphemeralDNSError) {
        guard payload.isValid else {
            throw .publishFailed("Ephemeral DNS payload has mismatched supplemental match domains and orders")
        }
        let result: Result<Void, EphemeralDNSError> = storeLock.withLockUnchecked { stored in
            let store: SCDynamicStore
            if let existing = stored {
                store = existing
            } else {
                guard let created = openSessionStore() else {
                    return .failure(.storeUnavailable)
                }
                stored = created
                store = created
            }

            let dictionary = payload.toDynamicStoreDictionary() as CFDictionary
            guard SCDynamicStoreSetValue(store, key as CFString, dictionary) else {
                return .failure(.publishFailed(Self.scErrorDescription()))
            }
            guard SCDynamicStoreCopyValue(store, key as CFString) != nil else {
                return .failure(
                    .publishFailed("Published ephemeral DNS key not readable (\(Self.scErrorDescription()))"))
            }
            return .success(())
        }
        try result.get()
    }

    public func clearDNS(key: String) throws(EphemeralDNSError) {
        let result: Result<Void, EphemeralDNSError> = storeLock.withLockUnchecked { stored in
            guard let store = stored ?? openSessionStore() else {
                return .failure(.storeUnavailable)
            }
            if !SCDynamicStoreRemoveValue(store, key as CFString) {
                let code = SCError()
                if code != kSCStatusNoKey {
                    return .failure(.clearFailed(Self.scErrorDescription(for: code)))
                }
            }
            stored = nil
            return .success(())
        }
        try result.get()
    }

    private func openSessionStore() -> SCDynamicStore? {
        let options: CFDictionary =
            [
                kSCDynamicStoreUseSessionKeys: kCFBooleanTrue as Any
            ] as CFDictionary
        return SCDynamicStoreCreateWithOptions(
            nil,
            storeName as CFString,
            options,
            nil,
            nil
        )
    }

    private static func scErrorDescription(for code: Int32 = SCError()) -> String {
        let message = String(cString: SCErrorString(code))
        return "\(message) (\(code))"
    }
}

/// Validates and executes ephemeral `State:/` DNS publishing and cleanup for TUN mode.
///
/// Writing a session-scoped key under `State:/Network/Service/<service>/DNS` ensures `configd`
/// automatically cleans up DNS if the helper exits abnormally. During normal teardown, callers
/// must still invoke `clearDNS()` before stopping TUN.
public actor EphemeralDNSExecutor {
    public static let serviceIdentifier = HelperIdentity.appBundleIdentifier + ".tun"
    public static let dynamicStoreKey = "State:/Network/Service/\(serviceIdentifier)/DNS"

    private let backend: any EphemeralDNSBackend
    private var published = false

    public var isPublished: Bool {
        published
    }

    public init(backend: any EphemeralDNSBackend = LiveSCDynamicStoreDNSBackend()) {
        self.backend = backend
    }

    public func publishDNS(_ request: PublishDNSRequest) async -> HelperResponse<HelperAck> {
        if case .failure(let error) = HelperValidator.validatePublishDNSRequest(request) {
            return .failure(code: .invalidRequest, message: "Invalid publishDNS request: \(error)")
        }

        let payload = EphemeralDNSPayload(serverAddresses: request.serverAddresses)
        do {
            try backend.publishDNS(key: Self.dynamicStoreKey, payload: payload)
            published = true
            return .ok(HelperAck())
        } catch {
            let message = Self.errorMessage(for: error)
            Log.helper.error("\(message, privacy: .public)")
            return .failure(code: .dnsFailed, message: message)
        }
    }

    public func clearDNS() async -> HelperResponse<HelperAck> {
        do {
            try backend.clearDNS(key: Self.dynamicStoreKey)
            published = false
            return .ok(HelperAck())
        } catch {
            let message = Self.errorMessage(for: error)
            Log.helper.error("\(message, privacy: .public)")
            return .failure(code: .dnsFailed, message: message)
        }
    }

    private static func errorMessage(for error: EphemeralDNSError) -> String {
        switch error {
        case .storeUnavailable:
            "Failed to open SCDynamicStore session"
        case .publishFailed(let detail):
            "Failed to publish ephemeral DNS: \(detail)"
        case .clearFailed(let detail):
            "Failed to clear ephemeral DNS: \(detail)"
        }
    }
}
