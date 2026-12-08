import AppKit
import Foundation
import Runtime

/// Discrete visual states for the menu bar status item icon.
///
/// `.stopped`, `.running`, and `.error` are driven by `CoreState`, and `.active` is driven
/// by `TakeoverCoordinator.isTakingOverTraffic` when System Proxy or TUN Mode is active.
enum StatusIconState: Equatable, Hashable, CaseIterable {
    /// Core is stopped or still starting up.
    case stopped
    /// Core is running without taking over system traffic.
    case running
    /// Core is running and taking over system traffic (System Proxy or TUN Mode).
    case active
    /// Core failed or has a blocking configuration/runtime issue.
    case error

    /// Pure mapping from live `CoreState`, blocking issue status, and active traffic takeover
    /// to the menu bar icon state.
    ///
    /// Intentional `.stopped` always resolves to `.stopped` so a stopped core is never
    /// misreported as an error.
    static func resolve(
        coreState: CoreState,
        hasBlockingIssue: Bool = false,
        isActive: Bool = false
    ) -> StatusIconState {
        switch coreState {
        case .stopped:
            return .stopped
        case .failed:
            return .error
        case .running:
            if hasBlockingIssue {
                return .error
            }
            return isActive ? .active : .running
        case .starting:
            return hasBlockingIssue ? .error : .stopped
        }
    }

    var appearsDisabled: Bool {
        self == .stopped
    }

    var accessibilityDescription: String {
        switch self {
        case .stopped:
            String(localized: "Mew — Stopped", bundle: .module)
        case .running:
            String(localized: "Mew — Running", bundle: .module)
        case .active:
            String(localized: "Mew — Active", bundle: .module)
        case .error:
            String(localized: "Mew — Error", bundle: .module)
        }
    }
}

/// Rendered template image, dimming flag, and localized VoiceOver label for a `StatusIconState`.
struct StatusIconPresentation {
    let image: NSImage
    let appearsDisabled: Bool
    let accessibilityDescription: String
}

/// Loads and composites the menu bar status item's template icon for each `StatusIconState`.
enum StatusIcon {
    static let assetName = "MenuBarIcon"

    static func presentation(for state: StatusIconState, baseImage: NSImage? = nil) -> StatusIconPresentation? {
        guard let resolvedBase = baseImage ?? NSImage(named: assetName) else { return nil }
        let size = resolvedBase.size
        guard size.width > 0, size.height > 0 else { return nil }

        let description = state.accessibilityDescription
        let image: NSImage
        switch state {
        case .stopped, .running:
            image = (resolvedBase.copy() as? NSImage) ?? resolvedBase
        case .active, .error:
            image = compositeBadge(on: resolvedBase, size: size, state: state)
        }
        image.isTemplate = true
        image.accessibilityDescription = description

        return StatusIconPresentation(
            image: image,
            appearsDisabled: state.appearsDisabled,
            accessibilityDescription: description
        )
    }

    private static func compositeBadge(on baseImage: NSImage, size: NSSize, state: StatusIconState) -> NSImage {
        // Capture an unshared copy with template mode disabled so the drawing handler only
        // reads immutable image state and never mutates the shared catalog NSImage.
        let baseCopy = (baseImage.copy() as? NSImage) ?? baseImage
        baseCopy.isTemplate = false

        // NSStatusBarButton draws on the main thread; the handler only reads `baseCopy` and `state`.
        return NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            defer {
                context.endTransparencyLayer()
                context.restoreGState()
            }

            baseCopy.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)

            let scale = min(rect.width, rect.height) / 18.0
            switch state {
            case .stopped, .running:
                break
            case .active:
                drawActiveDot(in: rect, scale: scale, context: context)
            case .error:
                drawErrorBadge(in: rect, scale: scale, context: context)
            }
            return true
        }
    }

    private static func drawActiveDot(in rect: CGRect, scale: CGFloat, context: CGContext) {
        let center = CGPoint(x: rect.maxX - 3.0 * scale, y: rect.minY + 3.0 * scale)
        let dotRadius = 2.25 * scale
        let knockoutRadius = 3.5 * scale

        context.setBlendMode(.destinationOut)
        context.setFillColor(NSColor.black.cgColor)
        context.fillEllipse(in: ellipseRect(center: center, radius: knockoutRadius))

        context.setBlendMode(.normal)
        context.setFillColor(NSColor.black.cgColor)
        context.fillEllipse(in: ellipseRect(center: center, radius: dotRadius))
    }

    private static func drawErrorBadge(in rect: CGRect, scale: CGFloat, context: CGContext) {
        // Match `.active`'s exact center and knockout footprint so both cat eyes stay unobstructed.
        let center = CGPoint(x: rect.maxX - 3.0 * scale, y: rect.minY + 3.0 * scale)
        let badgeRadius = 2.6 * scale
        let knockoutRadius = 3.5 * scale

        context.setBlendMode(.destinationOut)
        context.setFillColor(NSColor.black.cgColor)
        context.fillEllipse(in: ellipseRect(center: center, radius: knockoutRadius))

        context.setBlendMode(.normal)
        context.setFillColor(NSColor.black.cgColor)
        context.fillEllipse(in: ellipseRect(center: center, radius: badgeRadius))

        context.setBlendMode(.destinationOut)
        context.setFillColor(NSColor.black.cgColor)
        let markWidth = 1.0 * scale
        let stemRect = CGRect(
            x: center.x - markWidth / 2,
            y: center.y - 0.05 * scale,
            width: markWidth,
            height: 1.7 * scale
        )
        let stemPath = CGPath(
            roundedRect: stemRect,
            cornerWidth: markWidth / 2,
            cornerHeight: markWidth / 2,
            transform: nil
        )
        context.addPath(stemPath)
        context.fillPath()

        let dotCenter = CGPoint(x: center.x, y: center.y - 1.15 * scale)
        context.fillEllipse(in: ellipseRect(center: dotCenter, radius: markWidth / 2))
    }

    private static func ellipseRect(center: CGPoint, radius: CGFloat) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    }
}
