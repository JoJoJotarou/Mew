import AppKit
import Foundation
import SwiftUI
import Testing

/// Draws the view and writes it to `.build/renders/<test file>/<test>.png`, for an agent
/// or a person to look at. Nothing compares the image; each run replaces it.
///
/// Renders at 2x on every Mac, whatever the main display's scale: a CI runner's virtual
/// display would otherwise give 1x images.
///
/// `inWindow` hosts the view in an off-screen window and lets the run loop settle first:
/// a scroll view set to start scrolled (and the lazy rows it reveals) only draws right
/// there.
public func render(
    _ view: some View,
    size: CGSize? = nil,
    appearance: NSAppearance.Name = .aqua,
    inWindow: Bool = false,
    filePath: String = #filePath,
    function: String = #function
) throws {
    // Controls follow the Mac's settings, so a Mac set to a purple accent or to always
    // show scroll bars would draw them. Pin what a CI runner draws, for this process
    // only: the blue accent (4) and scroll bars only while scrolling.
    let previousArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    defer {
        UserDefaults.standard.setVolatileDomain(previousArguments, forName: UserDefaults.argumentDomain)
    }
    var arguments = previousArguments
    arguments["AppleAccentColor"] = 4
    arguments["AppleShowScrollBars"] = "WhenScrolling"
    UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    // Outside a window nothing draws the window background, and dark text would sit on
    // transparent pixels.
    let hosting = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
    hosting.appearance = NSAppearance(named: appearance)
    let renderSize = size ?? hosting.fittingSize
    try #require(renderSize.width > 0 && renderSize.height > 0, "Render size must be non-empty: \(renderSize)")
    hosting.frame = CGRect(origin: .zero, size: renderSize)
    var window: NSWindow?
    if inWindow {
        let host = NSWindow(
            contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        host.appearance = hosting.appearance
        host.contentView = hosting
        window = host
        for _ in 0..<4 {
            _ = CFRunLoopRunInMode(.defaultMode, 0, true)
            hosting.layoutSubtreeIfNeeded()
        }
    }
    defer { window?.contentView = nil }
    hosting.layoutSubtreeIfNeeded()
    let bitmap = try #require(
        NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(renderSize.width * 2),
            pixelsHigh: Int(renderSize.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
    )
    bitmap.size = renderSize
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)

    let data = try #require(bitmap.bitmapData)
    let bytesPerPixel = bitmap.bitsPerPixel / 8
    let bytesPerRow = bitmap.bytesPerRow
    let width = bitmap.pixelsWide
    let height = bitmap.pixelsHigh
    try #require(bytesPerPixel == 4 && width > 0 && height > 0)
    let firstPixel = (data[0], data[1], data[2], data[3])
    var hasDistinctPixels = false
    scan: for y in 0..<height {
        let row = y * bytesPerRow
        for x in 0..<width {
            let offset = row + x * bytesPerPixel
            if (data[offset], data[offset + 1], data[offset + 2], data[offset + 3]) != firstPixel {
                hasDistinctPixels = true
                break scan
            }
        }
    }
    #expect(hasDistinctPixels, "Rendered image is completely uniform")

    let png = try #require(bitmap.representation(using: .png, properties: [:]))

    let file = URL(filePath: filePath)
    var root = file.deletingLastPathComponent()
    while root.lastPathComponent != "Tests" {
        try #require(root.pathComponents.count > 1, "\(filePath) is not under Tests/")
        root.deleteLastPathComponent()
    }
    let directory = root.deletingLastPathComponent()
        .appending(path: ".build/renders/\(file.deletingPathExtension().lastPathComponent)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try png.write(to: directory.appending(path: "\(function.prefix { $0 != "(" }).png"))
}
