import Foundation
import os

enum Log {
    static let runtime = Logger(subsystem: Bundle.main.bundleIdentifier ?? "unbundled", category: "runtime")
}
