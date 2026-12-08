import Foundation
import os

enum Log {
    static let helper = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? HelperIdentity.machServiceName,
        category: "helper"
    )
}
