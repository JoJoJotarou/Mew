import AppKit

/// The status item's template image: the cat, a template the menu bar can tint. An
/// available update shows only inside the panel, on 检查更新…, so the menu bar never nags.
enum StatusIcon {
    static let symbolName = "cat"

    static func image() -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        guard
            let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Mew")?
                .withSymbolConfiguration(configuration)
        else { return nil }
        symbol.isTemplate = true
        return symbol
    }
}
