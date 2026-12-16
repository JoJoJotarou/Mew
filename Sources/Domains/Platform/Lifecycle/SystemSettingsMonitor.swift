import Foundation

/// Read-only observer for macOS System Settings (`com.apple.systempreferences`) running state
/// and termination events. Uses only public `NSRunningApplication` and `NSWorkspace` APIs
/// without requiring Accessibility or Screen Recording permissions.
public protocol SystemSettingsMonitor: Sendable {
    /// Whether macOS System Settings is currently running.
    var isSystemSettingsRunning: Bool { get }
    /// Stream emitting whenever macOS System Settings terminates.
    var systemSettingsTerminations: AsyncStream<Void> { get }
}
