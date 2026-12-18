import AnnotateCore
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum InkTool: Int, CaseIterable {
    case pen, arrow, rectangle, pin, eraser, laser

    static let shapes: [InkTool] = [.pen, .arrow, .rectangle, .pin]

    var leavesMark: Bool { self != .eraser && self != .laser }

    var name: String {
        switch self {
        case .pen: "Pen"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .pin: "Pin"
        case .eraser: "Eraser"
        case .laser: "Laser"
        }
    }

    var glyph: Glyph {
        switch self {
        case .pen: .pencil
        case .arrow: .arrow
        case .rectangle: .rectangle
        case .pin: .pin
        case .eraser: .eraser
        case .laser: .laser
        }
    }
}

struct InkMark: Equatable {
    let scene: UInt64
    let tool: InkTool
    let points: [CGPoint]
    let pin: Int
    var doomed = false
}

@MainActor
final class Marks {
    private let history: OpaquePointer

    init() {
        guard let history = annotate_new() else { preconditionFailure("An empty history must allocate") }
        self.history = history
    }

    isolated deinit { annotate_free(history) }

    var canUndo: Bool { annotate_can_undo(history) }
    var canRedo: Bool { annotate_can_redo(history) }
    var count: Int { annotate_count(history) }

    var orderedScenes: ArraySlice<UInt64> {
        var ids = [UInt64](repeating: 0, count: count)
        let size = ids.withUnsafeMutableBufferPointer {
            annotate_scenes(history, $0.baseAddress, $0.count)
        }
        return ids.prefix(size)
    }

    var active: [InkMark] {
        (0..<count).compactMap { index in
            let mark = annotate_mark(history, index)
            guard let tool = InkTool(rawValue: mark.kind) else { return nil }
            let points = (0..<mark.point_count).map { offset in
                let point = annotate_point(history, index, offset)
                return CGPoint(x: point.x, y: point.y)
            }
            return InkMark(scene: mark.scene, tool: tool, points: points, pin: mark.pin)
        }
    }

    func add(scene: UInt64, tool: InkTool, points: [CGPoint]) -> Bool {
        let data = points.map { AnnotatePoint(x: $0.x, y: $0.y) }
        return annotate_add(history, scene, tool.rawValue, data, data.count)
    }

    func trailHits(scene: UInt64, trail: [CGPoint]) -> Set<Int> {
        let data = trail.map { AnnotatePoint(x: $0.x, y: $0.y) }
        var indices = [Int](repeating: 0, count: max(count, 1))
        let found = indices.withUnsafeMutableBufferPointer {
            annotate_trail_hits(history, scene, data, data.count, $0.baseAddress, $0.count)
        }
        return Set(indices.prefix(found))
    }

    func erase(scene: UInt64, trail: [CGPoint]) -> Bool {
        let data = trail.map { AnnotatePoint(x: $0.x, y: $0.y) }
        return annotate_erase_trail(history, scene, data, data.count)
    }

    @discardableResult
    func removeScene(_ scene: UInt64) -> Bool { annotate_remove_scene(history, scene) }
    func undo() { _ = annotate_undo(history) }
    func redo() { _ = annotate_redo(history) }
    func retains(_ scene: UInt64) -> Bool { annotate_retains_scene(history, scene) }
}

enum InkDrawing {
    static let ink = CGColor(red: 1, green: 0.26, blue: 0.28, alpha: 1)
    static let doomedInk = CGColor(gray: 0.62, alpha: 0.75)

    static func draw(_ marks: [InkMark], in context: CGContext, weight: CGFloat = 1) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(4 * weight)

        for mark in marks {
            guard let start = mark.points.first, let end = mark.points.last else { continue }
            let color = mark.doomed ? doomedInk : ink
            context.setStrokeColor(color)
            context.setFillColor(color)
            switch mark.tool {
            case .pen:
                if mark.points.allSatisfy({ $0 == start }) {
                    context.fillEllipse(in: CGRect(x: start.x - 2 * weight, y: start.y - 2 * weight,
                                                    width: 4 * weight, height: 4 * weight))
                } else {
                    context.beginPath()
                    context.addLines(between: mark.points)
                    context.strokePath()
                }
            case .arrow:
                let angle = atan2(end.y - start.y, end.x - start.x)
                guard start != end else { continue }
                context.beginPath()
                context.move(to: start)
                context.addLine(to: end)
                for offset in [-Double.pi / 6, Double.pi / 6] {
                    context.move(to: end)
                    context.addLine(to: CGPoint(x: end.x - 14 * weight * cos(angle + offset),
                                                 y: end.y - 14 * weight * sin(angle + offset)))
                }
                context.strokePath()
            case .rectangle:
                let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                                  width: abs(end.x - start.x), height: abs(end.y - start.y))
                context.addPath(CGPath(roundedRect: rect, cornerWidth: 3 * weight, cornerHeight: 3 * weight, transform: nil))
                context.strokePath()
            case .pin:
                pin(mark.pin, at: start, in: context, weight: weight)
            case .eraser, .laser:
                break
            }
        }
    }

    static func pin(_ number: Int, at center: CGPoint, in context: CGContext, weight: CGFloat) {
        let label = String(number) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13 * weight, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let size = label.size(withAttributes: attributes)
        let height = 24 * weight
        let width = number > 0 ? max(height, size.width + 7 * weight) : height
        let badge = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        context.addPath(CGPath(roundedRect: badge, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil))
        context.fillPath()
        guard number > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        label.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
    }

    static let agentLongEdge = 2576
    static let agentVisualTokens = 4784
    static let agentPatch = 28

    static func agentSize(width: Int, height: Int) -> (width: Int, height: Int) {
        func tiles(_ side: Int) -> Int { (side + agentPatch - 1) / agentPatch }
        func fits(_ width: Int, _ height: Int) -> Bool {
            tiles(width) * agentPatch <= agentLongEdge && tiles(height) * agentPatch <= agentLongEdge
                && tiles(width) * tiles(height) <= agentVisualTokens
        }
        guard width > 0, height > 0, !fits(width, height) else { return (width, height) }
        if height > width {
            let turned = agentSize(width: height, height: width)
            return (turned.height, turned.width)
        }
        let aspect = Double(width) / Double(height)
        func short(_ long: Int) -> Int { max(Int((Double(long) / aspect).rounded(.toNearestOrEven)), 1) }
        var fitting = 1
        var tooLarge = width
        while fitting + 1 < tooLarge {
            let middle = (fitting + tooLarge) / 2
            if fits(middle, short(middle)) { fitting = middle } else { tooLarge = middle }
        }
        return (fitting, short(fitting))
    }

    static func composite(_ source: CGImage, size: CGSize, marks: [InkMark]) throws -> CGImage {
        let output = agentSize(width: source.width, height: source.height)
        guard let context = CGContext(data: nil, width: output.width, height: output.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CaptureIssue.noImage }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: output.width, height: output.height))
        let scale = CGFloat(output.width) / size.width
        context.scaleBy(x: scale, y: CGFloat(output.height) / size.height)
        draw(marks, in: context, weight: max(1, 1 / scale))
        guard let image = context.makeImage() else { throw CaptureIssue.noImage }
        return image
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw CaptureIssue.noImage }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CaptureIssue.noImage }
        return data as Data
    }

    static func image(_ png: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw CaptureIssue.noImage }
        return image
    }
}

struct CaptureExport: Encodable {
    let text: String
    let images: [Data]

    var isEmpty: Bool { text.isEmpty && images.isEmpty }

    @MainActor func copy(to pasteboard: NSPasteboard) -> Bool {
        var items: [NSPasteboardItem] = []
        if !text.isEmpty {
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            items.append(item)
        }
        for image in images {
            let item = NSPasteboardItem()
            item.setData(image, forType: .png)
            items.append(item)
        }
        guard !items.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects(items)
    }
}
