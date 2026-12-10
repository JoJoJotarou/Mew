import Foundation
import Platform

extension PreferenceKey where Value == Int {
    /// Port for the core's combined HTTP/SOCKS5 listener on loopback.
    public static var mixedPort: Self { Self("mixedPort", default: 7890) }
    /// Port for the core's local REST/WebSocket controller API on loopback (`0` = auto-assign).
    public static var controllerPort: Self { Self("controllerPort", default: 0) }
}

/// Validation failure when editing core ports in Settings.
public enum PortValidationError: Error, Equatable, Sendable {
    case invalidMixedPort
    case invalidControllerPort
    case samePort(UInt16)
}

/// A validated pair of mixed port and optional explicit controller port (`nil` = auto-assign).
public struct CorePortPair: Equatable, Sendable {
    public let mixed: UInt16
    public let controller: UInt16?

    public init(mixed: UInt16, controller: UInt16?) {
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

    /// Validates port strings from text fields (`mixedText` in `1...65535`; empty `controllerText`
    /// means auto-assign, otherwise `1...65535` and distinct from `mixedText`).
    public static func validate(mixedText: String, controllerText: String) throws(PortValidationError) -> CorePortPair {
        guard let mixed = parsePort(mixedText) else {
            throw .invalidMixedPort
        }
        let trimmedController = controllerText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedController.isEmpty {
            return try validate(mixed: Int(mixed), controller: 0)
        }
        guard let controller = parsePort(trimmedController) else {
            throw .invalidControllerPort
        }
        return try validate(mixed: Int(mixed), controller: Int(controller))
    }

    /// Validates integer port values (`mixed` in `1...65535`; `controller == 0` means auto-assign,
    /// otherwise `1...65535` and distinct from `mixed`).
    public static func validate(mixed: Int, controller: Int) throws(PortValidationError) -> CorePortPair {
        guard validRange.contains(mixed) else {
            throw .invalidMixedPort
        }
        let mixedPort = UInt16(mixed)
        if controller == 0 {
            return CorePortPair(mixed: mixedPort, controller: nil)
        }
        guard validRange.contains(controller) else {
            throw .invalidControllerPort
        }
        let controllerPort = UInt16(controller)
        guard mixedPort != controllerPort else {
            throw .samePort(mixedPort)
        }
        return CorePortPair(mixed: mixedPort, controller: controllerPort)
    }
}
