import AppKit
import Profiles
import Runtime
import Testing

@testable import AppRoot

@MainActor
struct StatusIconTests {
    private static let sampleInfo = CoreRunningInfo(
        profile: .standby,
        ports: CorePorts(mixed: 7890, controller: 9090),
        mode: .rule,
        overrides: []
    )
    private static let sampleProfile = CoreProfileSummary.standby
    private static let samplePorts = CorePorts(mixed: 7890, controller: 9090)

    @Test func resolveMapsAllCoreStates() {
        #expect(StatusIconState.resolve(coreState: .stopped) == .stopped)
        #expect(
            StatusIconState.resolve(
                coreState: .starting(profile: Self.sampleProfile, ports: Self.samplePorts)
            ) == .stopped
        )
        #expect(StatusIconState.resolve(coreState: .running(Self.sampleInfo)) == .running)
        #expect(StatusIconState.resolve(coreState: .running(Self.sampleInfo), isActive: true) == .active)
        #expect(
            StatusIconState.resolve(
                coreState: .failed(.samePort(7890))
            ) == .error
        )
        #expect(
            StatusIconState.resolve(
                coreState: .running(Self.sampleInfo),
                hasBlockingIssue: true,
                isActive: true
            ) == .error
        )
        #expect(
            StatusIconState.resolve(
                coreState: .starting(profile: Self.sampleProfile, ports: Self.samplePorts),
                hasBlockingIssue: true
            ) == .error
        )
        #expect(
            StatusIconState.resolve(
                coreState: .stopped,
                hasBlockingIssue: true,
                isActive: true
            ) == .stopped
        )
    }

    @Test func presentationProducesTemplateImagesDistinctStatesAndLabels() throws {
        let baseImage = Self.loadMenuBarIconOrFallback()
        var descriptions: Set<String> = []
        var bitmapsByState: [StatusIconState: [UInt8]] = [:]

        for state in StatusIconState.allCases {
            let presentation = try #require(StatusIcon.presentation(for: state, baseImage: baseImage))
            #expect(presentation.image.isTemplate)
            #expect(presentation.image.size == baseImage.size)
            #expect(presentation.appearsDisabled == (state == .stopped))
            #expect(!presentation.accessibilityDescription.isEmpty)
            #expect(presentation.image.accessibilityDescription == presentation.accessibilityDescription)
            descriptions.insert(presentation.accessibilityDescription)

            let alphaBytes2x = try Self.alphaBitmap(for: presentation.image, scale: 2)
            #expect(alphaBytes2x.contains { $0 > 0 }, "Rendered 2x bitmap for \(state) must be non-empty")
            let alphaBytes1x = try Self.alphaBitmap(for: presentation.image, scale: 1)
            #expect(alphaBytes1x.contains { $0 > 0 }, "Rendered 1x bitmap for \(state) must be non-empty")
            bitmapsByState[state] = alphaBytes2x
        }

        #expect(descriptions.count == StatusIconState.allCases.count)
        #expect(bitmapsByState[.stopped] == bitmapsByState[.running])
        #expect(bitmapsByState[.running] != bitmapsByState[.active])
        #expect(bitmapsByState[.running] != bitmapsByState[.error])
        #expect(bitmapsByState[.active] != bitmapsByState[.error])
    }

    @Test func presentationRejectsEmptyBaseImage() {
        let empty = NSImage(size: .zero)
        #expect(StatusIcon.presentation(for: .running, baseImage: empty) == nil)
    }

    static func loadMenuBarIconOrFallback(filePath: String = #filePath) -> NSImage {
        var root = URL(filePath: filePath).deletingLastPathComponent()
        while root.lastPathComponent != "Tests", root.pathComponents.count > 1 {
            root.deleteLastPathComponent()
        }
        let pdfURL =
            root
            .deletingLastPathComponent()
            .appending(path: "App/Application/Assets.xcassets/MenuBarIcon.imageset/MenuBarIcon.pdf")
        if let loaded = NSImage(contentsOf: pdfURL), loaded.size.width > 0, loaded.size.height > 0 {
            loaded.isTemplate = true
            return loaded
        }

        let fallback = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let path = NSBezierPath()
            path.windingRule = .evenOdd
            path.move(to: NSPoint(x: 3, y: 16))
            path.line(to: NSPoint(x: 9, y: 10.5))
            path.line(to: NSPoint(x: 15, y: 16))
            path.line(to: NSPoint(x: 16.2, y: 7.5))
            path.curve(
                to: NSPoint(x: 9, y: 1.5),
                controlPoint1: NSPoint(x: 16.2, y: 3.7),
                controlPoint2: NSPoint(x: 13, y: 1.5)
            )
            path.curve(
                to: NSPoint(x: 1.8, y: 7.5),
                controlPoint1: NSPoint(x: 5, y: 1.5),
                controlPoint2: NSPoint(x: 1.8, y: 3.7)
            )
            path.close()
            path.appendOval(in: NSRect(x: 5.35, y: 5.5, width: 2.3, height: 3.0))
            path.appendOval(in: NSRect(x: 10.35, y: 5.5, width: 2.3, height: 3.0))
            NSColor.black.setFill()
            path.fill()
            return true
        }
        fallback.isTemplate = true
        return fallback
    }

    private static func alphaBitmap(for image: NSImage, scale: Int) throws -> [UInt8] {
        let pixelsWide = Int(image.size.width) * scale
        let pixelsHigh = Int(image.size.height) * scale
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelsWide,
                pixelsHigh: pixelsHigh,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        rep.size = image.size

        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }

        let copy = (image.copy() as? NSImage) ?? image
        copy.isTemplate = false
        copy.draw(in: NSRect(origin: .zero, size: image.size), from: .zero, operation: .sourceOver, fraction: 1.0)

        #expect(rep.bitsPerPixel == 32)
        #expect(rep.samplesPerPixel == 4)
        let data = try #require(rep.bitmapData)
        var alphas: [UInt8] = []
        alphas.reserveCapacity(pixelsWide * pixelsHigh)
        for y in 0..<pixelsHigh {
            let row = y * rep.bytesPerRow
            for x in 0..<pixelsWide {
                alphas.append(data[row + x * 4 + 3])
            }
        }
        return alphas
    }
}
