import AppKit

/// The status item's template image: the cat, with a dot cut into its corner when an
/// update waits. The dotted one draws on demand at whatever scale the menu bar uses, and
/// stays a template the menu bar can tint.
enum StatusIcon {
    static let symbolName = "cat"

    static func image(showsDot: Bool) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        guard
            let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Mew")?
                .withSymbolConfiguration(configuration)
        else { return nil }
        guard showsDot else {
            symbol.isTemplate = true
            return symbol
        }
        let image = NSImage(size: symbol.size, flipped: false) { bounds in
            guard let context = NSGraphicsContext.current else { return false }
            symbol.draw(in: bounds)
            let diameter: CGFloat = 6
            let dot = NSRect(x: bounds.maxX - diameter, y: bounds.maxY - diameter, width: diameter, height: diameter)
            context.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            context.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Mew"
        return image
    }
}
