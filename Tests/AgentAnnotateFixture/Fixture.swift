@testable import AgentAnnotateKit
import AppKit
import ImageIO

private enum FixtureFailure: LocalizedError {
    case check(String)
    var errorDescription: String? {
        switch self { case let .check(message): message }
    }
}

private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw FixtureFailure.check(message) }
}

@MainActor
private final class Fixtures {
    private let bounds = CGRect(x: 34, y: 58, width: 160, height: 100)
    private let inner = CGPoint(x: 50, y: 45)
    private let penEnd = CGPoint(x: 112, y: 45)
    private let arrowEnd = CGPoint(x: 108, y: 70)
    private let blue = CGColor(red: 0.13, green: 0.34, blue: 0.68, alpha: 1)
    private let yellow = CGColor(red: 0.96, green: 0.81, blue: 0.37, alpha: 1)
    private let green = CGColor(red: 0.24, green: 0.69, blue: 0.42, alpha: 1)
    private let target = CaptureTarget.display(1, region: nil)

    func geometry() throws {
        let display = CGRect(x: -980, y: 125, width: 980, height: 650)
        let region = CGRect(x: -954.75, y: 543.25, width: 176.75, height: 160.5)
        let result = try CaptureGeometry.display(frame: display, region: region, scale: 2)
        try require(result.sourceRect == CGRect(x: 25.5, y: 71.5, width: 176.5, height: 160), "Region must map once into top-left display coordinates and align inside the selection")
        try require(result.frame == CGRect(x: -954.5, y: 543.5, width: 176.5, height: 160), "Aligned overlay must cover exactly the captured pixels")
        try require(result.width == 353 && result.height == 320, "The region must use Retina pixel dimensions")
        do {
            _ = try CaptureGeometry.display(frame: display, region: region.offsetBy(dx: -30, dy: 0), scale: 2)
        } catch CaptureIssue.targetLost { return }
        throw FixtureFailure.check("An out-of-display region must never fall back to the full display")
    }

    func regionSelection() throws {
        let left = DisplayArea(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let right = DisplayArea(id: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
        var reported: CaptureTarget?
        var mode = PickMode.region
        let window = WindowChoice(id: 77, owner: 9, frame: CGRect(x: 1600, y: 200, width: 400, height: 300), app: "Notes",
                                  bundle: "com.example.notes")
        let view = SelectionView(mode: .region, displays: [left, right], windows: [window],
                                 globalFrame: left.frame.union(right.frame),
                                 report: { target, picked, _ in reported = target; mode = picked })
        func drag(from start: CGPoint, to end: CGPoint) throws {
            for (type, point) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                     windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1,
                                                     pressure: 1)
                else { throw FixtureFailure.check("Could not make a mouse event") }
                switch type {
                case .leftMouseDown: view.mouseDown(with: event)
                case .leftMouseDragged: view.mouseDragged(with: event)
                default: view.mouseUp(with: event)
                }
            }
        }
        try drag(from: CGPoint(x: 1300, y: 500), to: CGPoint(x: 1700, y: 300))
        try require(reported == .display(1, region: CGRect(x: 1300, y: 300, width: 140, height: 200)),
                    "A drag across a display edge must stop at the display it started on")
        try drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 100))
        try require(reported == .display(1, region: nil) && mode == .screen, "A click on the desktop must pick that screen")
        try drag(from: CGPoint(x: 1700, y: 300), to: CGPoint(x: 1700, y: 300))
        try require(reported == .window(77, owner: 9) && mode == .window, "A click on a window must pick that window")
        try drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 103, y: 101))
        try require(reported == .display(1, region: nil), "A jitter under 4 points is a click, not a region")
        try drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 105, y: 105))
        let tiny = CGRect(x: 100, y: 100, width: 5, height: 5)
        try require(reported == .display(1, region: tiny) && mode == .region, "A short drag must select a small region")
        for scale: CGFloat in [1, 2] {
            let geometry = try CaptureGeometry.display(frame: left.frame, region: tiny, scale: scale)
            try require(geometry.width == 5 * Int(scale) && geometry.height == 5 * Int(scale) && geometry.frame == tiny,
                        "A five-point region at \(scale)x must capture \(5 * Int(scale)) px square")
        }
    }

    func flow() async throws -> CaptureExport {
        let first = try frame(blue)
        let second = try frame(yellow)
        let clean = try frame(green)
        var current = first
        var requests = 0
        var reviewError: (any Error)?
        let session = CaptureSession(target: target, frame: bounds) { expected in
            try require(expected == self.bounds, "Gesture must request the selected bounds")
            requests += 1
            return current
        }
        let overlay = DrawingOverlay(session: session, validateStart: { true })
        let dock = RecordingDock(video: false) { action in
            switch action {
            case let .tool(tool): session.select(tool, at: session.frame)
            case .pause: session.togglePause()
            case .undo: session.undo()
            case .redo: session.redo()
            case .cancel: session.discard()
            case .viewer:
                do { try session.review() } catch { reviewError = error }
            case .finish:
                break
            }
        }
        session.changed = { [weak session, weak overlay, weak dock] in
            if let session { overlay?.update(session); dock?.update(session, state: DockState()) }
        }
        dock.update(session, state: DockState())
        overlay.update(session)
        try require(!overlay.panel.ignoresMouseEvents && session.tool == .pen, "A new capture starts with the pen armed")
        try click("Use the app", in: dock.view)
        try require(overlay.panel.ignoresMouseEvents, "The pointer tool must pass clicks to the app")
        try click("Pen", in: dock.view)
        try require(!overlay.panel.ignoresMouseEvents, "An armed annotation tool must accept a gesture")
        overlay.canvas.start?(inner)
        overlay.canvas.move?(penEnd)
        overlay.canvas.end?(penEnd)
        try require(!overlay.panel.ignoresMouseEvents && session.tool == .pen, "The pen must stay armed after a stroke")
        await session.pendingMark?.value
        try require(session.marks.count == 1, "The first gesture must survive the pass-through transition")

        current = second
        try click("Arrow", in: dock.view)
        overlay.canvas.start?(inner)
        overlay.canvas.move?(arrowEnd)
        overlay.canvas.end?(arrowEnd)
        await session.pendingMark?.value
        try require(session.marks.count == 2, "Two marks must survive on two distinct scenes")

        try click("Eraser", in: dock.view)
        overlay.canvas.start?(inner)
        overlay.canvas.end?(inner)
        try require(!overlay.panel.ignoresMouseEvents && session.tool == .eraser, "The eraser must stay armed")
        try click("Captures", in: dock.view)
        if let reviewError { throw reviewError }
        try require(session.reviewImages.count == 1 && requests == 2, "Erasing the last mark removes its scene without recapturing pixels")
        try require(tryImage(session.reviewImages.first, x: 8, y: 8)[2] > 160, "The older blue scene must survive")
        session.resume()
        try click("Undo", in: dock.view)
        try click("Redo", in: dock.view)
        try click("Captures", in: dock.view)
        if let reviewError { throw reviewError }
        try require(session.reviewImages.count == 1, "Redo must remove the reintroduced scene again")
        session.resume()
        try click("Undo", in: dock.view)
        session.text = "Move the date closer to Today."
        try click("Captures", in: dock.view)
        if let reviewError { throw reviewError }
        let result = session.export
        try require(result.images.count == 2, "Undo must restore the second scene")
        let blueCorner = try pixel(result.images[0], x: 8, y: 8)
        let yellowCorner = try pixel(result.images[1], x: 8, y: 8)
        try require(blueCorner[0] < 60 && blueCorner[2] > 160 && yellowCorner[0] > 225,
                    "Review images must remain in capture order and preserve different background pixels")
        let penPixel = try pixel(result.images[0], x: 140, y: 90)
        let abovePen = try pixel(result.images[0], x: 140, y: 99)
        try require(penPixel[0] > 240 && penPixel[1] < 95 && abovePen[0] < 60,
                    "Pen ink must be placed at the correct Retina pixel and width")

        session.resume()
        try require(session.clearScreen() == 1, "Clear must remove the marks on the screen shown last")
        try click("Captures", in: dock.view)
        if let reviewError { throw reviewError }
        try require(session.reviewImages.count == 1 && tryImage(session.reviewImages.first, x: 8, y: 8)[2] > 160,
                    "Clear must remove only the screen shown last")
        _ = session.removeReviewCapture(at: 0)
        try require(session.reviewImages.isEmpty, "Clear must never resurrect or automatically refresh old images")
        current = clean
        session.captureClean(at: bounds)
        await session.waitForCleanShot()
        let cleanPixel = try pixel(session.reviewImages[0], x: 140, y: 90)
        try require(cleanPixel[1] > 160 && cleanPixel[0] < 90 && requests == 3,
                    "A clean screenshot requires its own capture and cannot contain previous ink")
        try click("Cancel", in: dock.view)
        try require(session.export.isEmpty && session.phase == .closed && overlay.panel.ignoresMouseEvents,
                    "Cancel must release the pointer and clear all export bytes")
        return result
    }

    func pausedFrame() async throws {
        var source: CheckedContinuation<CapturedFrame, Never>?
        var started: CheckedContinuation<Void, Never>?
        let data = try frame(blue)
        let session = CaptureSession(target: target, frame: bounds) { _ in
            await withCheckedContinuation { pending in
                source = pending
                started?.resume()
                started = nil
            }
        }
        let overlay = DrawingOverlay(session: session, validateStart: { true })
        let dock = RecordingDock(video: false) { action in
            if case .pause = action { session.togglePause() }
        }
        session.changed = { [weak session, weak overlay, weak dock] in
            if let session { overlay?.update(session); dock?.update(session, state: DockState()) }
        }
        for cancel in [false, true] {
            if session.phase == .paused { session.togglePause() }
            session.select(.pen, at: bounds)
            overlay.canvas.start?(inner)
            overlay.canvas.end?(inner)
            if source == nil {
                await withCheckedContinuation { started = $0 }
            }
            let late = session.pendingMark
            if cancel {
                session.discard()
            } else {
                try click("Pause", in: dock.view)
            }
            try require(overlay.panel.ignoresMouseEvents, "Pausing or cancelling a pending mark must pass clicks through")
            source?.resume(returning: data)
            source = nil
            await late?.value
            try require(session.marks.count == 0 && session.export.images.isEmpty,
                        "A frame that returns after pause or cancel must never become a surviving mark")
        }
    }

    func render(to path: String) throws {
        let frame = CGRect(x: 0, y: 0, width: 1120, height: 650)
        let scene = DockFixtureBackdrop(frame: frame)
        let dock = RecordingDock(video: false) { _ in }
        let session = CaptureSession(target: target, frame: frame) { _ in throw CaptureIssue.noImage }
        _ = session.marks.add(scene: 1, tool: .arrow, points: [CGPoint(x: 10, y: 10)])
        _ = session.marks.add(scene: 1, tool: .pin, points: [CGPoint(x: 70, y: 30)])
        dock.update(session, state: DockState())
        let fit = dock.view.fittingSize
        dock.view.frame = CGRect(x: round(frame.midX - fit.width / 2), y: 26, width: fit.width, height: fit.height)
        scene.addSubview(dock.view)
        scene.layoutSubtreeIfNeeded()
        try require(fit.width >= 560 && fit.width < 760 && fit.height == 49,
                    "The centered dock must fit the approved control scale, got \(fit.width)×\(fit.height)")
        guard let bitmap = scene.bitmapImageRepForCachingDisplay(in: frame) else {
            throw FixtureFailure.check("Offscreen AppKit rendering could not create a bitmap")
        }
        scene.cacheDisplay(in: frame, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw FixtureFailure.check("Offscreen AppKit rendering could not produce PNG")
        }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private func click(_ id: String, in view: NSView) throws {
        if let button = find(id, in: view) {
            try require(button.isEnabled, "Expected \(id) to be enabled")
            button.performClick(nil)
        } else {
            throw FixtureFailure.check("Expected an AppKit button with identifier \(id)")
        }
    }

    private func find(_ id: String, in view: NSView) -> DockButton? {
        if let button = view as? DockButton, button.identifier?.rawValue == id { return button }
        return view.subviews.lazy.compactMap { self.find(id, in: $0) }.first
    }

    private func frame(_ color: CGColor) throws -> CapturedFrame {
        guard let context = CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw FixtureFailure.check("Could not allocate synthetic frame") }
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        context.setFillColor(CGColor(gray: 0.85, alpha: 1))
        context.fill(CGRect(x: 16, y: 150, width: 65, height: 26))
        guard let image = context.makeImage() else { throw FixtureFailure.check("Could not create synthetic frame") }
        return CapturedFrame(image: image, frame: bounds, captured: 0)
    }

    private func tryImage(_ data: Data?, x: Int, y: Int) -> [UInt8] {
        (try? data.map { try pixel($0, x: x, y: y) }) ?? [0, 0, 0, 0]
    }

    private func pixel(_ data: Data, x: Int, y: Int) throws -> [UInt8] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw FixtureFailure.check("Export must contain PNG image bytes") }
        try require(image.width == 320 && image.height == 200, "PNG pixel bounds must match the Retina capture")
        var pixel: [UInt8] = .init(repeating: 0, count: 4)
        return try pixel.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw FixtureFailure.check("Could not inspect synthetic PNG") }
            context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
            return Array(bytes)
        }
    }
}

@MainActor
final class DockFixtureBackdrop: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let sky = NSGradient(starting: NSColor(srgbRed: 0.62, green: 0.82, blue: 0.86, alpha: 1),
                             ending: NSColor(srgbRed: 1, green: 0.84, blue: 0.63, alpha: 1))
        sky?.draw(in: bounds, angle: -75)
        NSColor(srgbRed: 0.26, green: 0.47, blue: 0.42, alpha: 1).setFill()
        NSBezierPath(ovalIn: CGRect(x: -140, y: -220, width: 1390, height: 470)).fill()
        NSColor(srgbRed: 0.99, green: 0.985, blue: 0.96, alpha: 1).setFill()
        let panel = CGRect(x: 220, y: 105, width: 680, height: 482)
        NSBezierPath(roundedRect: panel, xRadius: 16, yRadius: 16).fill()
        for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            color.setFill()
            NSBezierPath(ovalIn: CGRect(x: 238 + 18 * index, y: 560, width: 12, height: 12)).fill()
        }
        let heading: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 33, weight: .semibold),
            .foregroundColor: NSColor(srgbRed: 0.13, green: 0.12, blue: 0.11, alpha: 1),
        ]
        let row: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.darkGray,
        ]
        "Today".draw(at: CGPoint(x: 274, y: 493), withAttributes: heading)
        "Wednesday, 16 December".draw(at: CGPoint(x: 633, y: 500), withAttributes: row)
        let tasks = ["Review the capture picker", "Select the desktop window", "Add notes and screenshots",
                     "Clean up release notes", "Verify undo and redo", "Prepare the next demo"]
        for (index, task) in tasks.enumerated() {
            let y = 425 - 43 * index
            NSColor.lightGray.setStroke()
            NSBezierPath(roundedRect: CGRect(x: 275, y: y + 3, width: 13, height: 13),
                         xRadius: 3, yRadius: 3).stroke()
            task.draw(at: CGPoint(x: 302, y: y), withAttributes: row)
        }
        if let context = NSGraphicsContext.current?.cgContext {
            InkDrawing.draw([
                InkMark(scene: 1, tool: .arrow, points: [CGPoint(x: 724, y: 457), CGPoint(x: 755, y: 491)], pin: 0),
                InkMark(scene: 1, tool: .pin, points: [CGPoint(x: 248, y: 432)], pin: 1),
            ], in: context)
        }
    }
}

@main
struct AgentAnnotateFixture {
    @MainActor static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.count == 4, args[0] == "--check-bundle-info" {
                try checkBundleInfo(args[1], binary: args[2], icon: args[3])
                return
            }
            if args.count == 2, args[0] == "--video-scratch" {
                try await videoScratch(args[1])
                return
            }
            _ = NSApplication.shared
            if args == ["--last-gesture"] {
                try await AnnotateApp.checkLastGestureCopy()
                return
            }
            if args == ["--review-regressions"] {
                try await AnnotateApp.checkReviewRegressions()
                return
            }
            if args == ["--voice"] {
                try await AnnotateApp.checkVoice()
                return
            }
            if args == ["--settings"] {
                try await AnnotateApp.checkSettings()
                return
            }
            if args == ["--journey"] {
                try await AnnotateApp.checkJourney()
                return
            }
            if args == ["--screenshots"] {
                try await AnnotateApp.checkExport()
                return
            }
            if args == ["--shortcuts"] {
                try await AnnotateApp.checkShortcuts()
                return
            }
            if args == ["--history"] {
                try await AnnotateApp.checkHistory()
                return
            }
            if args.first == "--frames", args.count < 3 {
                try await AnnotateApp.checkFrames(only: args.dropFirst().first)
                return
            }
            if args == ["--transformations"] {
                try await AnnotateApp.checkTransformations()
                return
            }
            if args.count == 2, args[0] == "--export-settings" {
                try await AnnotateApp.exportSettings(args[1])
                return
            }
            if args == ["--public-interface"] {
                try await AnnotateApp.checkPublicInterface()
                return
            }
            let fixture = Fixtures()
            try fixture.geometry()
            try fixture.regionSelection()
            let output = try await fixture.flow()
            try await fixture.pausedFrame()
            if args == ["--check"] {
                print("Swift geometry, gesture, history, review, pause and cancellation checks passed")
            } else if args.count == 2, args[0] == "--export" {
                try fixture.render(to: args[1])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                try FileHandle.standardOutput.write(contentsOf: encoder.encode(output))
            } else {
                throw FixtureFailure.check("Use --check, --last-gesture, --review-regressions, --public-interface, --voice, --settings, --transformations, --journey, --screenshots, --shortcuts, --history, --frames [pen|finish|eraser|laser|voice|video|history], --export-settings <dir>, or --export <dock.png>")
            }
        } catch {
            FileHandle.standardError.write(Data("Fixture failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    @MainActor private static func checkBundleInfo(_ path: String, binary: String, icon: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let routes = info?["CFBundleURLTypes"] as? [[String: Any]]
        try require(info?["CFBundleIdentifier"] as? String == "com.mikeben.agent-annotate"
                    && info?["CFBundleDisplayName"] as? String == "Annotate"
                    && info?["CFBundleName"] as? String == "Annotate",
                    "The bundle must keep its identifier and show the name Annotate")
        try require(info?["CFBundleIconFile"] as? String == "AppIcon", "The bundle must name the AppIcon icon file")
        let widths = Set((NSImage(contentsOfFile: icon)?.representations ?? []).map(\.pixelsWide))
        try require(widths.isSuperset(of: [16, 32, 64, 128, 256, 512, 1024]),
                    "The app icon must carry every size from 16 to 1024 pixels, found \(widths.sorted())")
        let menuBar = MenuBarIcon.image()
        try require(menuBar.isTemplate && menuBar.size == NSSize(width: 18, height: 18)
                    && menuBar.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil,
                    "The menu bar icon must be an 18-point template image that renders")
        try require(routes?.compactMap { $0["CFBundleURLSchemes"] as? [String] } == [["agent-annotate"]],
                    "The bundle must declare the agent-annotate URL scheme")
        let microphone = info?["NSMicrophoneUsageDescription"] as? String ?? ""
        try require(!microphone.isEmpty && microphone.contains("chose in Settings")
                    && !Provider.allCases.contains { microphone.contains($0.name) },
                    "The microphone prompt must name the voice provider chosen in Settings, not one provider")
        try require(info?["CFBundleExecutable"] as? String == URL(fileURLWithPath: binary).lastPathComponent
                    && FileManager.default.isExecutableFile(atPath: binary),
                    "The compiled binary must match the bundle executable name")
    }

    @MainActor
    private static func videoScratch(_ path: String) async throws {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let manager = FileManager.default
        let existing = Set(try manager.contentsOfDirectory(atPath: path))
        let video = try SilentVideo(temporaryRoot: root)
        let created = Set(try manager.contentsOfDirectory(atPath: path)).subtracting(existing)
        guard created.count == 1, let directory = created.first else {
            throw FixtureFailure.check("Expected one private video directory")
        }
        let privatePath = root.appending(path: directory, directoryHint: .isDirectory)
        let attributes = try manager.attributesOfItem(atPath: privatePath.path)
        try require((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700,
                    "Video scratch must be private")
        try Data("Synthetic video placeholder".utf8).write(to: privatePath.appending(path: "1.mov"))
        let signal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        Darwin.signal(SIGTERM, SIG_IGN)
        signal.setEventHandler {
            MainActor.assumeIsolated {
                video.discard()
                exit(0)
            }
        }
        signal.resume()
        try FileHandle.standardOutput.write(contentsOf: Data((directory + "\n").utf8))
        try await Task.sleep(for: .seconds(30))
        video.discard()
        throw FixtureFailure.check("No termination signal reached the video scratch fixture")
    }
}
