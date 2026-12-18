import AppKit
import CryptoKit

struct LandedShot: Sendable {
    let frame: CapturedFrame
    let digest: SHA256.Digest
    let small: CGImage
    fileprivate let lease: PixelLease

    static let smallHeight = 100

    @concurrent
    static func prepare(_ frame: CapturedFrame, budget: PixelBudget) async throws -> LandedShot {
        let lease = await budget.lease(frame.image.bytesPerRow * frame.image.height)
        return LandedShot(frame: frame, digest: try digest(frame.image), small: try shrink(frame), lease: lease)
    }

    private static func digest(_ image: CGImage) throws -> SHA256.Digest {
        guard let pixels = image.dataProvider?.data as Data? else { throw CaptureIssue.noImage }
        let row = image.width * image.bitsPerPixel / 8
        var hash = SHA256()
        hash.update(data: Data("\(image.width) \(image.height) \(image.bitsPerPixel) \(image.bitmapInfo.rawValue)".utf8))
        if row == image.bytesPerRow, pixels.count == row * image.height {
            hash.update(data: pixels)
        } else {
            for line in 0..<image.height {
                let start = pixels.startIndex + line * image.bytesPerRow
                guard start + row <= pixels.endIndex else { throw CaptureIssue.noImage }
                hash.update(data: pixels[start..<(start + row)])
            }
        }
        return hash.finalize()
    }

    private static func shrink(_ frame: CapturedFrame) throws -> CGImage {
        let size = frame.frame.size
        guard size.width > 0, size.height > 0 else { throw CaptureIssue.noImage }
        let context = try SceneShots.canvas(width: max(1, Int((CGFloat(smallHeight) * size.width / size.height).rounded())),
                                            height: smallHeight)
        context.interpolationQuality = .medium
        context.draw(frame.image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let image = context.makeImage() else { throw CaptureIssue.noImage }
        return image
    }
}

@MainActor
final class SceneShots {
    private struct Scene {
        let size: CGSize
        let digest: SHA256.Digest
        let small: CGImage
        var waiting: LandedShot?
        var encoding: Task<Data, any Error>?
        var png: Data?
        var composed: (marks: [InkMark], png: Data)?
        var thumbnail: (marks: [InkMark], image: CGImage)?
        var composing: (marks: [InkMark], job: Task<Data, any Error>)?
        var drawing: [InkMark]?
    }

    let budget: PixelBudget
    var thumbnailDrawn: (() -> Void)?
    private var scenes: [UInt64: Scene] = [:]

    init(budget: PixelBudget = PixelBudget()) { self.budget = budget }

    var isDrawing: Bool { scenes.values.contains { $0.drawing != nil } }

    func holds(_ id: UInt64) -> Bool { scenes[id] != nil }

    func matches(_ id: UInt64, _ shot: LandedShot) -> Bool {
        scenes[id].map { $0.size == shot.frame.frame.size && $0.digest == shot.digest } ?? false
    }

    func land(_ shot: LandedShot, as id: UInt64) {
        scenes[id] = Scene(size: shot.frame.frame.size, digest: shot.digest, small: shot.small, waiting: shot)
        Task { _ = try? await source(id) }
    }

    func keep(_ kept: (UInt64) -> Bool) { scenes = scenes.filter { kept($0.key) } }

    func removeAll() { scenes.removeAll() }

    func ready(_ id: UInt64, _ marks: [InkMark]) -> Bool { composed(id, marks) != nil }

    private func composed(_ id: UInt64, _ marks: [InkMark]) -> Data? {
        guard let composed = scenes[id]?.composed, composed.marks == marks else { return nil }
        return composed.png
    }

    func compose(_ id: UInt64, _ marks: [InkMark]) -> Task<Data, any Error> {
        if let ready = composed(id, marks) { return Task { ready } }
        if let composing = scenes[id]?.composing, composing.marks == marks { return composing.job }
        let job = Task { [budget] in
            defer { if scenes[id]?.composing?.marks == marks { scenes[id]?.composing = nil } }
            guard let size = scenes[id]?.size else { throw CaptureIssue.noImage }
            let png = try await Self.compose(source(id), size: size, marks: marks, budget: budget)
            if scenes[id]?.composing?.marks == marks { scenes[id]?.composed = (marks, png) }
            return png
        }
        scenes[id]?.composing = (marks, job)
        return job
    }

    func composeNow(_ id: UInt64, _ marks: [InkMark]) throws -> Data {
        if let ready = composed(id, marks) { return ready }
        guard let scene = scenes[id] else { throw CaptureIssue.noImage }
        guard let source = try scene.png ?? scene.waiting.map({ try InkDrawing.png($0.frame.image) }) else {
            throw CaptureIssue.noImage
        }
        let png = try InkDrawing.png(InkDrawing.composite(InkDrawing.image(source), size: scene.size, marks: marks))
        scenes[id]?.composed = (marks, png)
        return png
    }

    func thumbnail(_ id: UInt64, _ marks: [InkMark], height: CGFloat) -> NSImage? {
        guard let scene = scenes[id] else { return nil }
        if scene.thumbnail?.marks != marks, scene.drawing != marks {
            scenes[id]?.drawing = marks
            Task { await drawThumbnail(id, marks, height: height) }
        }
        let size = NSSize(width: (height * scene.size.width / scene.size.height).rounded(), height: height)
        return NSImage(cgImage: scene.thumbnail?.image ?? scene.small, size: size)
    }

    private func drawThumbnail(_ id: UInt64, _ marks: [InkMark], height: CGFloat) async {
        guard let scene = scenes[id] else { return }
        let image = await Self.mark(scene.small, size: scene.size, marks: marks, height: height)
        guard scenes[id]?.drawing == marks else { return }
        scenes[id]?.drawing = nil
        scenes[id]?.thumbnail = (marks, image)
        thumbnailDrawn?()
    }

    private func source(_ id: UInt64) async throws -> Data {
        guard let scene = scenes[id] else { throw CaptureIssue.noImage }
        if let png = scene.png { return png }
        if let encoding = scene.encoding { return try await encoding.value }
        guard let image = scene.waiting?.frame.image else { throw CaptureIssue.noImage }
        let encoding = Task {
            defer { scenes[id]?.encoding = nil }
            let png = try await Self.encode(image)
            scenes[id]?.png = png
            scenes[id]?.waiting = nil
            return png
        }
        scenes[id]?.encoding = encoding
        return try await encoding.value
    }

    @concurrent
    private static func encode(_ image: CGImage) async throws -> Data { try InkDrawing.png(image) }

    @concurrent
    private static func compose(_ source: Data, size: CGSize, marks: [InkMark], budget: PixelBudget) async throws -> Data {
        let image = try InkDrawing.image(source)
        let output = InkDrawing.agentSize(width: image.width, height: image.height)
        let lease = await budget.lease((image.width * image.height + output.width * output.height) * 4)
        defer { withExtendedLifetime(lease) {} }
        return try InkDrawing.png(InkDrawing.composite(image, size: size, marks: marks))
    }

    @concurrent
    static func compose(_ image: CGImage, size: CGSize) async throws -> Data {
        try InkDrawing.png(InkDrawing.composite(image, size: size, marks: []))
    }

    @concurrent
    private static func mark(_ small: CGImage, size: CGSize, marks: [InkMark], height: CGFloat) async -> CGImage {
        guard let context = try? canvas(width: small.width, height: small.height) else { return small }
        context.draw(small, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
        let scale = height / size.height
        context.scaleBy(x: CGFloat(small.width) / size.width, y: CGFloat(small.height) / size.height)
        InkDrawing.draw(marks, in: context, weight: max(0.5, 1 / scale / 4))
        return context.makeImage() ?? small
    }

    nonisolated static func canvas(width: Int, height: Int) throws -> CGContext {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CaptureIssue.noImage }
        return context
    }
}
