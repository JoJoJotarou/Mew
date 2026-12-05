#if DEBUG
    import AppKit
    import CoreMedia
    import Foundation
    import ImageIO
    import MenuBarFeature
    import OSLog
    import ScreenCaptureKit
    import UniformTypeIdentifiers
    import os

    /// Films a flyout swap on the real windows, for `scripts/dev/bench-panel.sh swap`: opens
    /// list A's flyout, waits until it settles, clicks list B's row (as the model sees a
    /// click) and records every frame the display shows over the flyouts and a strip of the
    /// panel for `duration`.
    ///
    /// The display is filmed (ScreenCaptureKit) where a backdrop window of one known color
    /// lies behind the flyouts, so each frame is what the person would see over that color,
    /// the frosted material's blur included. The windows never take the keyboard or the mouse, and the
    /// app never activates. Each swap runs over black, gray and white backdrops: black and
    /// white give coverage (how much of the backdrop still shows through), gray gives
    /// brightness.
    @MainActor
    public final class FlyoutSwapCapture {
        public static let environmentValue = "swap"
        /// Starts the stdout line that names the folder with the frames and the report; the
        /// app is sandboxed, so it writes them into its own temporary folder and the script
        /// moves them.
        static let folderMarker = "MEW_SWAP_DIR "
        static let looksKey = "MEW_SWAP_LOOKS"

        private struct Pair {
            let name: String
            let a: (detail: MenuBarModel.Detail, anchor: CGFloat)
            let b: (detail: MenuBarModel.Detail, anchor: CGFloat)
        }

        /// A short list swapped for a long one lower down, and back: both leave room only one
        /// of them covers. A group's nodes push inside the groups' flyout, so the short list
        /// is the core submenu.
        private let pairs = [
            Pair(name: "short-to-long", a: (.menu(.core), 250), b: (.group("🤖 AI 服务"), 362)),
            Pair(name: "long-to-short", a: (.group("🤖 AI 服务"), 250), b: (.menu(.core), 362)),
        ]
        private let backdrops: [(name: String, white: CGFloat)] = [("black", 0), ("gray", 0.5), ("white", 1)]
        private let repeats = 3
        /// Past the old flyout's teardown, which waits for its mask's spring to settle.
        private let duration: Duration = .milliseconds(1200)
        /// Material and appearance: the default, and the frosted material, whose
        /// behind-window blur a layer mask may not reach, each in light and dark.
        private let looks: [(name: String, material: PanelMaterial, appearance: NSAppearance.Name)] = [
            ("gradient-light", .gradient, .aqua), ("frosted-light", .frosted, .aqua),
            ("gradient-dark", .gradient, .darkAqua), ("frosted-dark", .frosted, .darkAqua),
        ]

        enum Failure: Error, CustomStringConvertible {
            case noScreen
            case noDisplay
            case noFlyout(String)
            case disturbed(String)

            var description: String {
                switch self {
                case .noScreen: "no screen to place the panel on"
                case .noDisplay: "ScreenCaptureKit lists no display for the panel's screen"
                case .noFlyout(let detail): "\(detail) opened no flyout window"
                case .disturbed(let run): "\(run): the panel kept leaving the film (Space switch, screen lock?)"
                }
            }
        }

        private let model: MenuBarModel
        private let controller: MenuBarController
        private let stopwatch: any Clock<Duration>
        private let output = FileManager.default.temporaryDirectory.appending(
            path: "swap-capture-\(ProcessInfo.processInfo.processIdentifier)")

        public init(model: MenuBarModel, stopwatch: any Clock<Duration>) {
            self.model = model
            self.stopwatch = stopwatch
            controller = MenuBarController(model: model)
            controller.showsWindowsPassively = true
        }

        /// Films every swap, writes the frames, the table and `report.json`, then quits.
        public func run() async {
            do {
                try await captureAll()
                NSApp.terminate(nil)
            } catch {
                Log.menuBar.fault("swap capture failed: \(String(describing: error), privacy: .public)")
                writeLine("swap capture failed: \(error)")
                exit(1)
            }
        }

        // MARK: Capture

        private func captureAll() async throws {
            guard let screen = NSScreen.screens.first else { throw Failure.noScreen }
            let visible = screen.visibleFrame
            controller.open(
                at: PanelPlacement(
                    statusItemFrame: NSRect(x: visible.maxX - 320, y: visible.maxY, width: 24, height: 24),
                    visibleFrame: visible,
                    panelWidth: PanelMetrics.width,
                    shadowInsets: PanelMetrics.shadowInsets
                ))
            await pause(.milliseconds(600))

            // Flyouts open on the left here; the strip is the panel's left edge.
            let panelFrame = controller.panelFrameOnScreen
            // Room for the flyout's shadow too.
            let flyoutRoom = PanelMetrics.flyoutGap + PanelMetrics.flyoutWidth + 40
            let region = NSRect(
                x: panelFrame.minX - flyoutRoom,
                y: visible.minY,
                width: flyoutRoom + 80,
                height: visible.height
            ).integral
            let backdrop = NSWindow(contentRect: region, styleMask: .borderless, backing: .buffered, defer: false)
            backdrop.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
            backdrop.ignoresMouseEvents = true
            backdrop.isReleasedWhenClosed = false
            // On every Space, as the panel is for the run: switching Spaces while it films
            // would leave them behind while new flyouts open on the active one.
            backdrop.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            controller.window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            backdrop.orderFrontRegardless()
            defer { backdrop.orderOut(nil) }
            await pause(.milliseconds(300))

            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw Failure.noDisplay
            }
            // The display as the person sees it, less other apps' windows on it now (another
            // copy of Mew, say): a filter that keeps only this app's windows renders the
            // frosted material's behind-window blur over nothing.
            let pid = ProcessInfo.processInfo.processIdentifier
            let filter = SCContentFilter(
                display: display,
                excludingWindows: content.windows.filter { $0.owningApplication?.processID != pid })
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = CGRect(
                x: region.minX - screen.frame.minX,
                y: screen.frame.maxY - region.maxY,
                width: region.width,
                height: region.height
            )
            configuration.width = Int(region.width)
            configuration.height = Int(region.height)
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            configuration.colorSpaceName = CGColorSpace.sRGB
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 240)
            configuration.showsCursor = false
            configuration.queueDepth = 8

            var runs: [SwapRun] = []
            // `MEW_SWAP_LOOKS=frosted-dark,…` films only those looks.
            let chosen = ProcessInfo.processInfo.environment[Self.looksKey]?.split(separator: ",").map(String.init)
            for look in looks where chosen.map({ $0.isEmpty || $0.contains(look.name) }) ?? true {
                model.material = look.material
                NSApp.appearance = NSAppearance(named: look.appearance)
                await pause(.milliseconds(400))
                for pair in pairs {
                    for index in 0..<repeats {
                        for shade in backdrops {
                            runs.append(
                                try await disturbanceFreeRun(
                                    pair, look: look.name, backdrop: (shade.name, shade.white, backdrop),
                                    index: index, filter: filter, configuration: configuration, region: region))
                        }
                    }
                }
            }
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let report = SwapReport(screen: screen, runs: runs)
            report.write(to: output, line: writeLine)
            saveFrames(of: runs)
            writeLine(Self.folderMarker + output.path)
        }

        /// One run over one backdrop, filmed again if a Space switch or a screen lock took
        /// the windows off the film.
        private func disturbanceFreeRun(
            _ pair: Pair, look: String, backdrop shade: (name: String, white: CGFloat, window: NSWindow), index: Int,
            filter: SCContentFilter, configuration: SCStreamConfiguration, region: NSRect
        ) async throws -> SwapRun {
            shade.window.backgroundColor = NSColor(white: shade.white, alpha: 1)
            shade.window.displayIfNeeded()
            var run = try await capture(
                pair, look: look, backdrop: shade.name, index: index, filter: filter, configuration: configuration,
                region: region)
            var attempts = 1
            while run.isDisturbed, attempts < 4 {
                let edge = String(format: "%.3f-%.3f", run.edgeRange.low, run.edgeRange.high)
                FileHandle.standardError.write(
                    Data("==> \(run.name): disturbed (edge \(edge), \(run.times.count) frames), again\n".utf8))
                attempts += 1
                run = try await capture(
                    pair, look: look, backdrop: shade.name, index: index, filter: filter,
                    configuration: configuration, region: region)
            }
            guard !run.isDisturbed else { throw Failure.disturbed(run.name) }
            FileHandle.standardError.write(Data("==> \(run.name): \(run.times.count) frames\n".utf8))
            return run
        }

        /// Opens A, waits, starts filming, clicks B, films `duration`, closes.
        private func capture(
            _ pair: Pair, look: String, backdrop: String, index: Int, filter: SCContentFilter,
            configuration: SCStreamConfiguration, region: NSRect
        ) async throws -> SwapRun {
            model.benchmarkClick(pair.a.detail, anchor: pair.a.anchor)
            guard let aPlacement = controller.flyoutPlacement else { throw Failure.noFlyout("\(pair.a.detail)") }
            await pause(.milliseconds(600))

            let sink = FrameSink()
            let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "swap-capture"))
            try await stream.startCapture()
            await pause(.milliseconds(120))
            let swapTime = mach_absolute_time()
            model.benchmarkClick(pair.b.detail, anchor: pair.b.anchor)
            guard let bPlacement = controller.flyoutPlacement else { throw Failure.noFlyout("\(pair.b.detail)") }
            await pause(duration)
            try await stream.stopCapture()

            model.benchmarkClose()
            await pause(.milliseconds(500))
            var run = SwapRun(
                pair: "\(look)-\(pair.name)", backdrop: backdrop,
                backdropLevel: backdrops.first { $0.name == backdrop }.map { Double($0.white) } ?? 0, index: index,
                swapTime: swapTime, frames: sink.frames,
                region: region, a: aPlacement.openingFrame, b: bPlacement.openingFrame,
                panel: controller.panelFrameOnScreen)
            if !run.keepsFrames { run.dropFrames() }
            return run
        }

        /// Writes every frame of the first gray run of each pair as a PNG.
        private func saveFrames(of runs: [SwapRun]) {
            for run in runs where run.keepsFrames {
                let folder = output.appending(path: run.name)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                } catch {
                    writeLine("cannot create \(folder.path): \(error)")
                    continue
                }
                for (offset, frame) in run.frames.enumerated() {
                    let name = String(format: "frame-%+07.1fms.png", run.times[offset])
                    frame.writePNG(to: folder.appending(path: name))
                }
            }
        }

        private func pause(_ duration: Duration) async {
            do {
                try await stopwatch.sleep(for: duration)
            } catch {
                Log.menuBar.error("swap capture pause cancelled")
            }
        }

        private func writeLine(_ line: String) {
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
    }

    // MARK: Frames

    /// One frame the display showed: BGRA, 8 bits a channel, one pixel a point.
    nonisolated struct CapturedFrame: Sendable {
        /// `mach_absolute_time` when it reached the display.
        let displayTime: UInt64
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let pixels: Data

        /// The byte offsets of the pixels where `include` holds.
        func offsets(where include: (Int, Int) -> Bool) -> [Int] {
            var result: [Int] = []
            for y in 0..<height {
                for x in 0..<width where include(x, y) {
                    result.append(y * bytesPerRow + x * 4)
                }
            }
            return result
        }

        /// The mean luminance (0-1) of the pixels at `offsets`.
        func meanLuminance(at offsets: [Int]) -> Double? {
            guard !offsets.isEmpty else { return nil }
            var sum = 0
            pixels.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for offset in offsets {
                    // Rec. 709 weights over 10 000, on the encoded values.
                    sum += 722 * Int(bytes[offset]) + 7152 * Int(bytes[offset + 1]) + 2126 * Int(bytes[offset + 2])
                }
            }
            return Double(sum) / 10_000 / 255 / Double(offsets.count)
        }

        func writePNG(to url: URL) {
            guard let provider = CGDataProvider(data: pixels as CFData),
                let image = CGImage(
                    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(
                        rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                let destination = CGImageDestinationCreateWithURL(
                    url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else {
                Log.menuBar.error("cannot encode \(url.lastPathComponent, privacy: .public)")
                return
            }
            CGImageDestinationAddImage(destination, image, nil)
            if !CGImageDestinationFinalize(destination) {
                Log.menuBar.error("cannot write \(url.path, privacy: .public)")
            }
        }
    }

    /// Keeps every complete frame the stream delivers; idle frames repeat the last one.
    nonisolated final class FrameSink: NSObject, SCStreamOutput, Sendable {
        private let stored = OSAllocatedUnfairLock<[CapturedFrame]>(initialState: [])

        var frames: [CapturedFrame] { stored.withLock { $0 } }

        func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType)
        {
            guard type == .screen,
                let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                let info = attachments.first,
                let status = (info[.status] as? Int).flatMap(SCFrameStatus.init(rawValue:)), status == .complete,
                let time = info[.displayTime] as? UInt64,
                let buffer = CMSampleBufferGetImageBuffer(sampleBuffer)
            else { return }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            let height = CVPixelBufferGetHeight(buffer)
            let frame = CapturedFrame(
                displayTime: time, width: CVPixelBufferGetWidth(buffer), height: height, bytesPerRow: bytesPerRow,
                pixels: Data(bytes: base, count: bytesPerRow * height))
            stored.withLock { $0.append(frame) }
        }
    }

    // MARK: Analysis

    /// One filmed swap, measured as it lands: each area's brightness per frame. Only the
    /// runs whose frames are saved keep them; the rest would take gigabytes.
    struct SwapRun {
        let pair: String
        let backdrop: String
        let index: Int
        /// Each frame's time from the click, in ms.
        let times: [Double]
        /// Each area's mean luminance per frame; an area one list leaves empty is missing.
        let measured: [(area: String, values: [Double])]
        /// Whether the backdrop at the film's leading edge is not its color in every frame:
        /// a Space switch or a screen lock took the windows off the film. (The panel strip
        /// can change: the frosted panel's blur picks up the flyouts beside it.)
        let isDisturbed: Bool
        /// What the leading edge showed, for the log.
        let edgeRange: (low: Double, high: Double)
        private(set) var frames: [CapturedFrame]

        var name: String { "\(pair)-\(backdrop)-\(index)" }

        init(
            pair: String, backdrop: String, backdropLevel: Double, index: Int, swapTime: UInt64,
            frames: [CapturedFrame], region: NSRect, a: NSRect, b: NSRect, panel: NSRect
        ) {
            self.pair = pair
            self.backdrop = backdrop
            self.index = index
            self.frames = frames
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            times = frames.map { frame in
                let delta = Double(Int64(bitPattern: frame.displayTime &- swapTime))
                return delta * Double(timebase.numer) / Double(timebase.denom) / 1e6
            }
            var measured: [(area: String, values: [Double])] = []
            for area in Self.areas(region: region, a: a, b: b, panel: panel) {
                let offsets = frames.first?.offsets(where: area.contains) ?? []
                guard !offsets.isEmpty else { continue }
                measured.append((area.name, frames.map { $0.meanLuminance(at: offsets) ?? 0 }))
            }
            self.measured = measured
            let edgeOffsets = frames.first?.offsets { x, _ in x < 8 } ?? []
            let edges = frames.compactMap { $0.meanLuminance(at: edgeOffsets) }
            edgeRange = (edges.min() ?? 0, edges.max() ?? 0)
            isDisturbed =
                frames.isEmpty || edges.count < frames.count || edges.contains { abs($0 - backdropLevel) > 0.02 }
        }

        /// The first gray run of each pair keeps its frames as PNGs.
        var keepsFrames: Bool { backdrop == "gray" && index == 0 }

        mutating func dropFrames() {
            frames = []
        }

        /// When the swap first shows: the first frame where a flyout area leaves its value
        /// in the first frame. Runs line up on it; the click's own lag varies a frame or two.
        var onset: Double {
            let flyoutAreas = measured.filter { $0.area != "panel strip" }
            for index in times.indices
            where flyoutAreas.contains(where: { abs($0.values[index] - $0.values[0]) > 0.004 }) {
                return times[index]
            }
            return 0
        }

        /// Away from corners, outlines and the slide, so each area shows one window's
        /// surface; in the frame's pixels (top-left origin).
        private static func areas(region: NSRect, a: NSRect, b: NSRect, panel: NSRect)
            -> [(name: String, contains: (Int, Int) -> Bool)]
        {
            func pixels(_ rect: NSRect) -> CGRect {
                CGRect(x: rect.minX - region.minX, y: region.maxY - rect.maxY, width: rect.width, height: rect.height)
            }
            // Past the 22pt corners.
            let margin: CGFloat = 24
            let slide = FlyoutView.slideDistance + 2
            let aInner = pixels(a).insetBy(dx: margin, dy: margin)
            let bInner = pixels(b).insetBy(dx: margin + slide, dy: margin)
            let bOuter = pixels(b).insetBy(dx: -(slide + 2), dy: -2)
            let aOuter = pixels(a).insetBy(dx: -2, dy: -2)
            let overlap = aInner.intersection(bInner)
            let strip = pixels(panel).intersection(
                CGRect(x: pixels(panel).minX, y: min(aInner.minY, bInner.minY), width: 60, height: 10_000)
            )
            .intersection(CGRect(x: 0, y: 0, width: 10_000, height: max(aInner.maxY, bInner.maxY)))
            func inside(_ rect: CGRect) -> (Int, Int) -> Bool {
                { x, y in rect.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) }
            }
            return [
                ("A only", { x, y in inside(aInner)(x, y) && !inside(bOuter)(x, y) }),
                ("B only", { x, y in inside(bInner)(x, y) && !inside(aOuter)(x, y) }),
                ("overlap", inside(overlap)),
                ("panel strip", inside(strip)),
            ]
        }
    }

    /// Per area and frame: brightness over gray, coverage from the black and white runs.
    struct SwapReport {
        let screen: NSScreen
        let runs: [SwapRun]

        private struct Series: Encodable {
            let run: String
            let area: String
            let milliseconds: [Double]
            let luminance: [Double]
        }

        private struct Coverage: Encodable {
            let pair: String
            let index: Int
            let area: String
            let milliseconds: [Double]
            let coverage: [Double]
        }

        private struct Verdict: Encodable {
            let run: String
            let area: String
            let start: Double
            let end: Double
            /// How far the worst frame leaves the range between start and end.
            let excursion: Double
            let excursionAtMs: Double
            /// Frames brighter or darker than both neighbors, by more than `spikeLimit` from
            /// their mean.
            let spikes: [Double]
            /// The biggest change from one frame to the next once the swap has settled
            /// (`settledAfterMs`): a window leaving there pops.
            let lateStep: Double
            let lateStepAtMs: Double
        }

        static let spikeLimit = 0.03
        static let excursionLimit = 0.01
        /// The fades have settled by then: 0.25s of motion after a click lag under 100ms.
        static let settledAfterMs = 400.0

        func write(to folder: URL, line: (String) -> Void) {
            var series: [Series] = []
            var verdicts: [Verdict] = []
            for run in runs {
                for (area, values) in run.measured {
                    series.append(Series(run: run.name, area: area, milliseconds: run.times, luminance: values))
                    if let verdict = Self.verdict(run: run.name, area: area, times: run.times, values: values) {
                        verdicts.append(verdict)
                    }
                }
            }
            let coverage = coverages(from: series)
            line(
                "screen: \(screen.localizedName), \(screen.maximumFramesPerSecond) Hz; captured 1pt a pixel, "
                    + "times from the click, in ms")
            line("brightness per area, gray backdrop (run 0):")
            for run in runs where run.backdrop == "gray" && run.index == 0 {
                line("  \(run.pair):")
                let rows = series.filter { $0.run == run.name }
                guard let times = rows.first?.milliseconds else { continue }
                line(
                    "    "
                        + (["ms"] + rows.map(\.area)).map { $0.padding(toLength: 12, withPad: " ", startingAt: 0) }
                        .joined())
                for (index, time) in times.enumerated() {
                    let cells =
                        [String(format: "%+.1f", time)] + rows.map { String(format: "%.3f", $0.luminance[index]) }
                    line("    " + cells.map { $0.padding(toLength: 12, withPad: " ", startingAt: 0) }.joined())
                }
            }
            line("coverage per area (1 - (white - black)), run 0:")
            for entry in coverage where entry.index == 0 {
                let values = zip(entry.milliseconds, entry.coverage).map { String(format: "%+.0f:%.3f", $0, $1) }
                line("  \(entry.pair) \(entry.area): " + values.joined(separator: " "))
            }
            line(
                "verdicts (excursion beyond the start..end range; spikes; late steps after +\(Int(Self.settledAfterMs))ms):"
            )
            for verdict in verdicts {
                let status =
                    verdict.excursion > Self.excursionLimit || !verdict.spikes.isEmpty
                        || verdict.lateStep > Self.excursionLimit ? "FAIL" : "ok"
                line(
                    "  \(status) \(verdict.run) \(verdict.area): start \(String(format: "%.3f", verdict.start)) "
                        + "end \(String(format: "%.3f", verdict.end)) excursion "
                        + "\(String(format: "%.3f", verdict.excursion)) at \(String(format: "%+.1f", verdict.excursionAtMs))ms"
                        + String(format: " late step %.3f at %+.1fms", verdict.lateStep, verdict.lateStepAtMs)
                        + (verdict.spikes.isEmpty
                            ? ""
                            : " spikes at " + verdict.spikes.map { String(format: "%+.1f", $0) }.joined(separator: ","))
                )
            }
            for entry in coverage {
                let start = entry.coverage.first ?? 0
                let end = entry.coverage.last ?? 0
                guard let low = entry.coverage.enumerated().min(by: { $0.element < $1.element }) else { continue }
                let dip = min(start, end) - low.element
                line(
                    "  \(dip > Self.excursionLimit ? "FAIL" : "ok") coverage \(entry.pair)-\(entry.index) "
                        + "\(entry.area): start \(String(format: "%.3f", start)) end \(String(format: "%.3f", end)) "
                        + "min \(String(format: "%.3f", low.element)) at "
                        + "\(String(format: "%+.1f", entry.milliseconds[low.offset]))ms")
            }
            struct Output: Encodable {
                let series: [Series]
                let coverage: [Coverage]
                let verdicts: [Verdict]
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            do {
                let json = try encoder.encode(Output(series: series, coverage: coverage, verdicts: verdicts))
                try json.write(to: folder.appending(path: "report.json"))
            } catch {
                line("cannot write report.json: \(error)")
            }
        }

        /// Lines the white and black runs up on their onsets and reads the black run's
        /// brightness at each white frame's time, between its two nearest frames.
        private func coverages(from series: [Series]) -> [Coverage] {
            var result: [Coverage] = []
            for run in runs where run.backdrop == "white" {
                guard let blackRun = runs.first(where: { $0.name == "\(run.pair)-black-\(run.index)" }) else {
                    continue
                }
                let shift = blackRun.onset - run.onset
                for area in run.measured.map(\.area) {
                    guard
                        let white = series.first(where: { $0.run == run.name && $0.area == area }),
                        let black = series.first(where: { $0.run == blackRun.name && $0.area == area })
                    else { continue }
                    var times: [Double] = []
                    var values: [Double] = []
                    for (index, time) in white.milliseconds.enumerated() {
                        let target = time + shift
                        guard let after = black.milliseconds.firstIndex(where: { $0 >= target }) else { continue }
                        let before = max(after - 1, 0)
                        let span = black.milliseconds[after] - black.milliseconds[before]
                        let weight = span > 0 ? (target - black.milliseconds[before]) / span : 1
                        let level =
                            black.luminance[before] + (black.luminance[after] - black.luminance[before]) * weight
                        times.append(time)
                        values.append(1 - (white.luminance[index] - level))
                    }
                    result.append(
                        Coverage(pair: run.pair, index: run.index, area: area, milliseconds: times, coverage: values))
                }
            }
            return result
        }

        private static func verdict(run: String, area: String, times: [Double], values: [Double]) -> Verdict? {
            guard let startIndex = times.lastIndex(where: { $0 <= 0 }) ?? times.indices.first,
                let start = values[safe: startIndex], let end = values.last, !start.isNaN, !end.isNaN
            else { return nil }
            let low = min(start, end)
            let high = max(start, end)
            var excursion = 0.0
            var at = 0.0
            for (time, value) in zip(times, values) where !value.isNaN {
                let out = max(low - value, value - high, 0)
                if out > excursion {
                    excursion = out
                    at = time
                }
            }
            var spikes: [Double] = []
            if values.count >= 3 {
                for index in 1..<(values.count - 1) {
                    let up = values[index] - values[index - 1]
                    let down = values[index] - values[index + 1]
                    if up.sign == down.sign, abs(up + down) / 2 > spikeLimit {
                        spikes.append(times[index])
                    }
                }
            }
            var lateStep = 0.0
            var lateStepAt = 0.0
            for index in values.indices.dropFirst() where times[index] > settledAfterMs {
                let step = abs(values[index] - values[index - 1])
                if step > lateStep {
                    lateStep = step
                    lateStepAt = times[index]
                }
            }
            return Verdict(
                run: run, area: area, start: start, end: end, excursion: excursion, excursionAtMs: at, spikes: spikes,
                lateStep: lateStep, lateStepAtMs: lateStepAt)
        }
    }

    extension Array {
        fileprivate subscript(safe index: Int) -> Element? {
            indices.contains(index) ? self[index] : nil
        }
    }
#endif
