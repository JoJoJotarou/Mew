import AppKit

/// The status item's image: the m-cat mark from the app's asset catalog
/// (`App/Application/Assets.xcassets/MenuBarIcon`), a template the menu bar can tint. An
/// available update shows only inside the panel, on 检查更新…, so the menu bar never nags.
enum StatusIcon {
    static let assetName = "MenuBarIcon"

    static func image() -> NSImage? {
        guard let image = NSImage(named: assetName) else { return nil }
        image.isTemplate = true
        image.accessibilityDescription = "Mew"
        return image
    }
}
