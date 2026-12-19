@testable import AgentAnnotateKit
import AppKit
import AVFoundation

struct StageDisplay {
    let name: String
    let size: CGSize
    let scale: CGFloat

    static let all = [
        StageDisplay(name: "1512x982 @2x", size: CGSize(width: 1512, height: 982), scale: 2),
        StageDisplay(name: "2560x1440 @1x", size: CGSize(width: 2560, height: 1440), scale: 1),
    ]

    @MainActor var frame: CGRect? {
        NSScreen.screens.first { $0.backingScaleFactor == scale }.map { CGRect(origin: $0.frame.origin, size: size) }
    }
}

@MainActor
final class FrameStage {
    let rig: VoiceRig
    let app: AnnotateApp
    let session: CaptureSession
    let overlay: DrawingOverlay
    let recording: RecordingDock
    let display: StageDisplay
    let frame: CGRect
    private let shots: ShotSource

    init(_ display: StageDisplay, frame: CGRect, video: Bool = false, voice: Bool = false) throws {
        self.display = display
        self.frame = frame
        rig = try VoiceRig()
        app = rig.app(voice: voice)
        let shots = ShotSource(size: frame.size, scale: display.scale)
        self.shots = shots
        session = CaptureSession(target: .display(1, region: frame), frame: frame) { bounds in
            CapturedFrame(image: try await shots.next(), frame: bounds, captured: 0)
        }
        if video { app.video = try SilentVideo(temporaryRoot: URL(fileURLWithPath: "build", isDirectory: true)) }
        overlay = DrawingOverlay(session: session, validateStart: { true })
        app.overlay = overlay
        DrawCount.overlay = overlay.panel
        recording = app.attachVoiceFixture(session)
        app.updateSession()
    }

    func meter() -> FrameMeter {
        let meter = FrameMeter([overlay.panel, app.dock, app.rail])
        meter.settle()
        return meter
    }

    func close() {
        app.teardown()
        rig.finish()
    }

    func point(_ fraction: Double) -> CGPoint {
        CGPoint(x: frame.width * (0.5 + 0.42 * sin(fraction * 4 * .pi)),
                y: frame.height * (0.5 + 0.38 * sin(fraction * 6 * .pi + 0.6)))
    }

    private func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: overlay.panel.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1) else {
            preconditionFailure("AppKit makes a synthetic mouse event")
        }
        return event
    }

    func press(_ point: CGPoint) { overlay.canvas.mouseDown(with: event(.leftMouseDown, point)) }
    func drag(_ point: CGPoint) { overlay.canvas.mouseDragged(with: event(.leftMouseDragged, point)) }
    func lift(_ point: CGPoint) { overlay.canvas.mouseUp(with: event(.leftMouseUp, point)) }

    func take(screenshots: Int, marks: Int) async throws {
        session.select(.pen, at: session.frame)
        for index in session.screenshotCount..<screenshots {
            shots.advance()
            session.newScreenshot()
            let start = CGPoint(x: 40 + Double(index) * 20, y: 40)
            press(start)
            drag(CGPoint(x: start.x + 12, y: 52))
            lift(CGPoint(x: start.x + 12, y: 52))
            await session.pendingMark?.value
        }
        guard let scene = session.marks.active.last?.scene else { throw CaptureIssue.noImage }
        for index in 0..<max(0, marks - 1) { Self.add(index, to: session.marks, scene: scene, size: frame.size) }
        app.updateSession()
        try VoiceCheck.expect(session.screenshotCount == screenshots && session.visibleMarks.count == max(1, marks),
                              "The stage holds \(screenshots) screenshots and \(marks) marks on the last")
    }

    private static func add(_ index: Int, to marks: Marks, scene: UInt64, size: CGSize) {
        let column = Double(index % 10) / 10
        let row = Double(index / 10) / 10
        let origin = CGPoint(x: size.width * (0.04 + column * 0.94), y: size.height * (0.06 + row * 0.9))
        let reach = CGSize(width: size.width * 0.08, height: size.height * 0.07)
        let end = CGPoint(x: origin.x + reach.width, y: origin.y + reach.height)
        let tool = [InkTool.pen, .pen, .arrow, .pen, .rectangle, .pen, .pin, .pen, .pen, .arrow][index % 10]
        let points = switch tool {
        case .pen: (0..<180).map { step in
            CGPoint(x: origin.x + reach.width * Double(step) / 180,
                    y: origin.y + reach.height * (0.5 + 0.5 * sin(Double(step) / 9)))
        }
        case .pin: [origin]
        default: [origin, end]
        }
        _ = marks.add(scene: scene, tool: tool, points: points)
    }
}

@MainActor
final class ShotSource {
    private let size: CGSize
    private let scale: CGFloat
    private var number = 0
    private var rendered: (number: Int, image: CGImage)?

    init(size: CGSize, scale: CGFloat) {
        self.size = size
        self.scale = scale
    }

    func advance() { number += 1 }

    func next() async throws -> CGImage {
        if let rendered, rendered.number == number { return rendered.image }
        let image = try Self.render(number, size: size, scale: scale)
        rendered = (number, image)
        return image
    }

    static func render(_ number: Int, size: CGSize, scale: CGFloat) throws -> CGImage {
        let width = Int(size.width * scale)
        let height = Int(size.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw CaptureIssue.noImage }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let bounds = CGRect(origin: .zero, size: size)
        NSGradient(starting: NSColor(srgbRed: 0.62, green: 0.82, blue: 0.86, alpha: 1),
                   ending: NSColor(srgbRed: 1, green: 0.84, blue: 0.63, alpha: 1))?.draw(in: bounds, angle: -75)
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.darkGray,
        ]
        for column in 0..<2 {
            let panel = CGRect(x: 60 + Double(column) * size.width / 2, y: 50, width: size.width / 2 - 100, height: size.height - 110)
            NSColor(srgbRed: 0.99, green: 0.985, blue: 0.96, alpha: 1).setFill()
            panel.fill()
            for line in 0..<Int(panel.height / 17) - 1 {
                let words = (0..<9).map { String((number * 7_919 + line * 104_729 + $0 * 1_299_709 + column) % 99_991, radix: 36) }
                words.joined(separator: " ").draw(at: CGPoint(x: panel.minX + 14, y: panel.maxY - 22 - Double(line) * 17),
                                                  withAttributes: body)
            }
        }
        guard let image = context.makeImage() else { throw CaptureIssue.noImage }
        return image
    }
}

@MainActor
final class ScreenFeed {
    private let writer: ClipWriter
    private let frames: [CVPixelBuffer]
    private var sent = 0

    init(url: URL, width: Int, height: Int) throws {
        writer = try ClipWriter(url: url, width: width, height: height, opened: 0)
        frames = try (0..<4).map { index in
            var buffer: CVPixelBuffer?
            guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                      [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer) == kCVReturnSuccess,
                  let buffer else { throw CaptureIssue.noVideo }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let pixels = CVPixelBufferGetBaseAddress(buffer) {
                memset(pixels, Int32(60 + index * 40), CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            return buffer
        }
    }

    func send() throws {
        let buffer = frames[sent % frames.count]
        sent += 1
        writer.append(try CMSampleBuffer(
            imageBuffer: buffer, formatDescription: CMVideoFormatDescription(imageBuffer: buffer),
            sampleTiming: CMSampleTimingInfo(duration: .invalid,
                                             presentationTimeStamp: CMTime(value: CMTimeValue(sent), timescale: 30),
                                             decodeTimeStamp: .invalid)))
    }

    func finish() async throws {
        guard try await writer.finish(at: clock(Double(sent + 1) / 30)) != nil else { throw CaptureIssue.noVideo }
    }
}
