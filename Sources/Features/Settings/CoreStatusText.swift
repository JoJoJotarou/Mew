import Foundation
import Profiles
import Runtime

/// Formats core lifecycle states, failures, and port validation errors for Settings.
enum CoreStatusText {
    /// Human-readable status text for the current `CoreState`.
    static func status(_ state: CoreState) -> String {
        switch state {
        case .stopped:
            return String(localized: "Stopped", bundle: .module)
        case .starting:
            return String(localized: "Starting…", bundle: .module)
        case .running(let info):
            let portText = String(info.ports.mixed)
            switch info.profile {
            case .standby:
                return String(localized: "Running (Port \(portText)) · Standby", bundle: .module)
            case .subscription(_, let name):
                return String(localized: "Running (Port \(portText)) · \(name)", bundle: .module)
            }
        case .failed(let failure):
            return self.failure(failure)
        }
    }

    /// Sentence-case explanation of a `CoreFailure`.
    static func failure(_ failure: CoreFailure) -> String {
        switch failure {
        case .samePort(let port):
            let portText = String(port)
            return String(localized: "Mixed and controller ports cannot both be \(portText).", bundle: .module)
        case .invalidPort(let port, let use):
            let portText = String(port)
            switch use {
            case .mixed:
                return String(
                    localized: "Mixed port \(portText) is invalid. Choose a port from 1 to 65535.",
                    bundle: .module)
            case .controller:
                return String(
                    localized: "Controller port \(portText) is invalid. Choose a port from 1 to 65535.",
                    bundle: .module)
            }
        case .compositionFailed(let error):
            return compositionFailure(error)
        case .profileReadFailed(let error):
            return profileReadFailure(error)
        case .process(let error):
            return processFailure(error)
        case .verificationFailed(let reason):
            return String(localized: "Core configuration check failed: \(reason)", bundle: .module)
        }
    }

    /// Sentence-case explanation of a `PortValidationError`.
    static func portValidation(_ error: PortValidationError) -> String {
        switch error {
        case .invalidMixedPort:
            return String(localized: "Mixed port must be a number from 1 to 65535.", bundle: .module)
        case .invalidControllerPort:
            return String(localized: "Controller port must be a number from 1 to 65535.", bundle: .module)
        case .samePort(let port):
            let portText = String(port)
            return String(localized: "Mixed and controller ports cannot both be \(portText).", bundle: .module)
        }
    }

    private static func processFailure(_ error: CoreProcessError) -> String {
        switch error {
        case .portInUse(let port, let use):
            let portText = String(port)
            switch use {
            case .mixed:
                return String(localized: "Mixed port \(portText) is already in use by another app.", bundle: .module)
            case .controller:
                return String(
                    localized: "Controller port \(portText) is already in use by another app.", bundle: .module)
            }
        case .missing(let part, _):
            switch part {
            case .core:
                return String(localized: "The bundled mihomo core is missing from the app.", bundle: .module)
            case .supervisor:
                return String(localized: "The bundled core supervisor is missing from the app.", bundle: .module)
            case .geoData:
                return String(localized: "Bundled GEO data files are missing from the app.", bundle: .module)
            }
        case .launchFailed(let reason):
            return String(localized: "Core failed to launch: \(reason)", bundle: .module)
        case .notReady(let reason, _):
            return String(localized: "Core did not become ready: \(reason)", bundle: .module)
        case .exitedDuringStart(let status, _):
            let statusText = String(status)
            return String(
                localized: "Core exited unexpectedly during startup (status \(statusText)).",
                bundle: .module)
        case .cancelled:
            return String(localized: "Core startup was cancelled.", bundle: .module)
        }
    }

    private static func compositionFailure(_ error: ProfileComposerError) -> String {
        switch error {
        case .notYAML(let problem, let line):
            if let line {
                let lineText = String(line)
                return String(localized: "Profile YAML is invalid on line \(lineText): \(problem)", bundle: .module)
            }
            return String(localized: "Profile YAML is invalid: \(problem)", bundle: .module)
        case .rootNotMapping:
            return String(localized: "Profile configuration must be a YAML mapping.", bundle: .module)
        case .duplicateKey(let path, let line):
            let pathText = path.isEmpty ? "root" : path.joined(separator: ".")
            if let line {
                let lineText = String(line)
                return String(
                    localized: "Profile configuration has a duplicate key at \(pathText) (line \(lineText)).",
                    bundle: .module)
            }
            return String(localized: "Profile configuration has a duplicate key at \(pathText).", bundle: .module)
        case .nonStringKey(let path):
            let pathText = path.isEmpty ? "root" : path.joined(separator: ".")
            return String(localized: "Profile configuration has a non-string key at \(pathText).", bundle: .module)
        case .fileProvider(let section, let name):
            return String(
                localized: "Profile uses an unsupported local file provider (\(section): \(name)).",
                bundle: .module)
        case .invalidProfileID(let id):
            return String(localized: "Profile ID \"\(id)\" is invalid.", bundle: .module)
        case .unserializable(let problem):
            return String(localized: "Profile configuration could not be serialized: \(problem)", bundle: .module)
        case .tooLarge(let limit):
            let limitText = String(limit)
            return String(localized: "Profile configuration exceeds the \(limitText)-node limit.", bundle: .module)
        case .invalidMerge(let path):
            let pathText = path.isEmpty ? "root" : path.joined(separator: ".")
            return String(localized: "Profile configuration has an invalid YAML merge at \(pathText).", bundle: .module)
        case .unsupportedTag(let path):
            let pathText = path.isEmpty ? "root" : path.joined(separator: ".")
            return String(
                localized: "Profile configuration has an unsupported YAML tag at \(pathText).", bundle: .module)
        }
    }

    private static func profileReadFailure(_ error: ProfileStoreError) -> String {
        switch error {
        case .invalidID(let id):
            return String(localized: "Profile ID \"\(id)\" is invalid.", bundle: .module)
        case .duplicateID(let id):
            return String(localized: "Two subscriptions share the ID \"\(id)\".", bundle: .module)
        case .unreadable(let path, let problem):
            return String(localized: "Profile data could not be read (\(path)): \(problem)", bundle: .module)
        case .corrupt(let path, let problem):
            return String(localized: "Profile data is damaged (\(path)): \(problem)", bundle: .module)
        case .unwritable(let path, let problem):
            return String(localized: "Profile data could not be saved (\(path)): \(problem)", bundle: .module)
        }
    }
}
