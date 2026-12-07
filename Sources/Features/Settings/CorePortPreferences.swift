import Foundation
import Platform

extension PreferenceKey where Value == Int {
    /// Port for the core's combined HTTP/SOCKS5 listener on loopback.
    public static var mixedPort: Self { Self("mixedPort", default: 7890) }
    /// Port for the core's local REST/WebSocket controller API on loopback.
    public static var controllerPort: Self { Self("controllerPort", default: 9090) }
}

/// Validation failure when editing core ports in Settings.
public enum PortValidationError: Error, Equatable, Sendable {
    case invalidMixedPort
    case invalidControllerPort
    case samePort(UInt16)
}

/// A validated pair of distinct mixed and controller ports.
public struct CorePortPair: Equatable, Sendable {
    public let mixed: UInt16
    public let controller: UInt16

    public init(mixed: UInt16, controller: UInt16) {
        self.mixed = mixed
        self.controller = controller
    }
}

/// Pure validation helpers for core listener and controller port preferences.
public enum CorePortSettings {
    public static let validRange = 1...Int(UInt16.max)

    /// Parses a port number from text (`1...65535`).
    public static func parsePort(_ text: String) -> UInt16? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            trimmed.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.decimalDigits.contains($0) }),
            let value = Int(trimmed),
            validRange.contains(value)
        else { return nil }
        return UInt16(value)
    }

    /// Validates port strings from text fields, ensuring both are `1...65535` and distinct.
    public static func validate(mixedText: String, controllerText: String) throws(PortValidationError) -> CorePortPair {
        guard let mixed = parsePort(mixedText) else {
            throw .invalidMixedPort
        }
        guard let controller = parsePort(controllerText) else {
            throw .invalidControllerPort
        }
        return try validate(mixed: Int(mixed), controller: Int(controller))
    }

    /// Validates integer port values, ensuring both are `1...65535` and distinct.
    public static func validate(mixed: Int, controller: Int) throws(PortValidationError) -> CorePortPair {
        guard validRange.contains(mixed) else {
            throw .invalidMixedPort
        }
        guard validRange.contains(controller) else {
            throw .invalidControllerPort
        }
        let mixedPort = UInt16(mixed)
        let controllerPort = UInt16(controller)
        guard mixedPort != controllerPort else {
            throw .samePort(mixedPort)
        }
        return CorePortPair(mixed: mixedPort, controller: controllerPort)
    }
}
