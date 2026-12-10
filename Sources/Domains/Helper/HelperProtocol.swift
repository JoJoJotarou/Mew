import Foundation

/// Minimal XPC transport protocol exchanging only `NSSecureCoding`-safe `Data` payloads.
@objc public protocol HelperXPCProtocol {
    func ping(reply: @escaping @Sendable (Data) -> Void)
    func startCore(requestData: Data, reply: @escaping @Sendable (Data) -> Void)
    func stopCore(reply: @escaping @Sendable (Data) -> Void)
    func setSystemProxy(requestData: Data, reply: @escaping @Sendable (Data) -> Void)
    func restoreSystemProxy(reply: @escaping @Sendable (Data) -> Void)
    func publishDNS(requestData: Data, reply: @escaping @Sendable (Data) -> Void)
    func clearDNS(reply: @escaping @Sendable (Data) -> Void)
}

/// Builds the `NSXPCInterface` for `HelperXPCProtocol`.
public enum HelperXPCInterface {
    public static func make() -> NSXPCInterface {
        NSXPCInterface(with: HelperXPCProtocol.self)
    }
}

public enum HelperErrorCode: String, Codable, Sendable, Equatable {
    case invalidRequest
    case unauthorized
    case notImplemented
    case coreFailed
    case mixedPortInUse
    case controllerPortInUse
    case proxyFailed
    case dnsFailed
    case internalError
}

public struct HelperErrorPayload: Codable, Sendable, Equatable {
    public let code: HelperErrorCode
    public let message: String

    public init(code: HelperErrorCode, message: String) {
        self.code = code
        self.message = message
    }
}

public struct HelperResponse<Payload: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public let protocolVersion: Int
    public let payload: Payload?
    public let error: HelperErrorPayload?

    public var isSuccess: Bool {
        error == nil && payload != nil
    }

    public init(
        protocolVersion: Int = HelperIdentity.protocolVersion,
        payload: Payload? = nil,
        error: HelperErrorPayload? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.payload = payload
        self.error = error
    }

    public static func ok(
        _ payload: Payload,
        protocolVersion: Int = HelperIdentity.protocolVersion
    ) -> HelperResponse<Payload> {
        HelperResponse(protocolVersion: protocolVersion, payload: payload, error: nil)
    }

    public static func failure(
        code: HelperErrorCode,
        message: String,
        protocolVersion: Int = HelperIdentity.protocolVersion
    ) -> HelperResponse<Payload> {
        HelperResponse(
            protocolVersion: protocolVersion,
            payload: nil,
            error: HelperErrorPayload(code: code, message: message)
        )
    }
}

public struct HelperAck: Codable, Sendable, Equatable {
    public init() {}
}

public struct PingReply: Codable, Sendable, Equatable {
    public let protocolVersion: Int
    public let helperPID: Int32
    public let bundleIdentifier: String
    public let hostAppBundlePath: String?

    public init(
        protocolVersion: Int = HelperIdentity.protocolVersion,
        helperPID: Int32,
        bundleIdentifier: String = HelperIdentity.appBundleIdentifier,
        hostAppBundlePath: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.helperPID = helperPID
        self.bundleIdentifier = bundleIdentifier
        self.hostAppBundlePath = hostAppBundlePath
    }
}

public struct StartCoreRequest: Codable, Sendable, Equatable {
    public let protocolVersion: Int
    public let coreBinaryPath: String
    public let coreBinarySHA256: String
    public let configData: Data
    public let mixedPort: Int
    public let controllerPort: Int
    public let controllerSecret: String

    public init(
        protocolVersion: Int = HelperIdentity.protocolVersion,
        coreBinaryPath: String,
        coreBinarySHA256: String,
        configData: Data,
        mixedPort: Int,
        controllerPort: Int,
        controllerSecret: String
    ) {
        self.protocolVersion = protocolVersion
        self.coreBinaryPath = coreBinaryPath
        self.coreBinarySHA256 = coreBinarySHA256
        self.configData = configData
        self.mixedPort = mixedPort
        self.controllerPort = controllerPort
        self.controllerSecret = controllerSecret
    }
}

public struct StartCoreReply: Codable, Sendable, Equatable {
    public let pid: Int32
    public let controllerPort: Int
    public let forwardingMarkerPath: String?

    public init(pid: Int32, controllerPort: Int, forwardingMarkerPath: String? = nil) {
        self.pid = pid
        self.controllerPort = controllerPort
        self.forwardingMarkerPath = forwardingMarkerPath
    }
}

public struct SetSystemProxyRequest: Codable, Sendable, Equatable {
    public let protocolVersion: Int
    public let host: String
    public let mixedPort: Int
    public let bypassDomains: [String]

    public init(
        protocolVersion: Int = HelperIdentity.protocolVersion,
        host: String = "127.0.0.1",
        mixedPort: Int,
        bypassDomains: [String]
    ) {
        self.protocolVersion = protocolVersion
        self.host = host
        self.mixedPort = mixedPort
        self.bypassDomains = bypassDomains
    }
}

public struct PublishDNSRequest: Codable, Sendable, Equatable {
    public let protocolVersion: Int
    public let serverAddresses: [String]

    public init(
        protocolVersion: Int = HelperIdentity.protocolVersion,
        serverAddresses: [String]
    ) {
        self.protocolVersion = protocolVersion
        self.serverAddresses = serverAddresses
    }
}

public enum HelperWireError: Error, Sendable, Equatable {
    case emptyPayload
    case payloadTooLarge(actual: Int, limit: Int)
    case encodingFailed
    case decodingFailed
}

/// Bounded JSON wire codec enforcing strict payload size caps before decoding.
public enum HelperWireCodec {
    public static let maxConfigBytes = 4 * 1024 * 1024
    public static let maxControlMessageBytes = 64 * 1024
    /// Maximum wire size for `StartCoreRequest`, accommodating base64 encoding of up to `maxConfigBytes`.
    public static let maxStartCoreMessageBytes = ((maxConfigBytes + 2) / 3) * 4 + maxControlMessageBytes

    public static func encode<Value: Encodable>(
        _ value: Value,
        maxBytes: Int = maxControlMessageBytes
    ) throws(HelperWireError) -> Data {
        let data: Data
        do {
            data = try JSONEncoder().encode(value)
        } catch {
            throw .encodingFailed
        }
        guard data.count <= maxBytes else {
            throw .payloadTooLarge(actual: data.count, limit: maxBytes)
        }
        return data
    }

    public static func decode<Value: Decodable>(
        _ type: Value.Type,
        from data: Data,
        maxBytes: Int = maxControlMessageBytes
    ) throws(HelperWireError) -> Value {
        guard !data.isEmpty else {
            throw .emptyPayload
        }
        guard data.count <= maxBytes else {
            throw .payloadTooLarge(actual: data.count, limit: maxBytes)
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw .decodingFailed
        }
    }

    static func encodeResponse<Payload: Codable & Sendable & Equatable>(
        _ response: HelperResponse<Payload>
    ) -> Data {
        if let encoded = try? encode(response, maxBytes: maxControlMessageBytes) {
            return encoded
        }
        let fallback = HelperResponse<HelperAck>.failure(
            code: .internalError,
            message: "Failed to encode helper response"
        )
        return (try? JSONEncoder().encode(fallback)) ?? Data()
    }
}
