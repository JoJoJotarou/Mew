import AppKit

/// Loads the menu bar status item's template icon from the app's asset catalog.
enum StatusIcon {
    static let assetName = "MenuBarIcon"

    static func image() -> NSImage? {
        guard let image = NSImage(named: assetName) else { return nil }
        image.isTemplate = true
        image.accessibilityDescription = "Mew"
        return image
    }
}
