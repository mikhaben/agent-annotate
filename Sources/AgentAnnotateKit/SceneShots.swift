import AppKit

struct LandedShot: Sendable {
    let frame: CapturedFrame
    let small: CGImage
    fileprivate let lease: PixelLease

    static let smallHeight = 100

    @concurrent
    static func prepare(_ frame: CapturedFrame, budget: PixelBudget) async throws -> LandedShot {
        let lease = await budget.lease(frame.image.bytesPerRow * frame.image.height)
        return LandedShot(frame: frame, small: try shrink(frame), lease: lease)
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
    private final class Scene {
        let size: CGSize
        let target: CaptureTarget
        let small: CGImage
        var waiting: LandedShot?
        var encoding: Task<Data, any Error>?
        var png: Data?
        var composed: (marks: [InkMark], png: Data)?
        var composing: (marks: [InkMark], job: Task<Data, any Error>)?
        var shown: CGImage
        var drawn: [InkMark]?
        var drawing: [InkMark]?

        init(_ shot: LandedShot, target: CaptureTarget, shown: CGImage?) {
            size = shot.frame.frame.size
            self.target = target
            small = shot.small
            waiting = shot
            self.shown = shown ?? shot.small
        }
    }

    let budget: PixelBudget
    var thumbnailDrawn: (() -> Void)?
    private(set) var drawnThumbnails = 0
    private var scenes: [UInt64: Scene] = [:]

    init(budget: PixelBudget = PixelBudget()) { self.budget = budget }

    var isDrawing: Bool { scenes.values.contains { $0.drawing != nil } }

    func holds(_ id: UInt64) -> Bool { scenes[id] != nil }

    func holds(_ id: UInt64, size: CGSize, on target: CaptureTarget) -> Bool {
        scenes[id].map { $0.size == size && $0.target == target } ?? false
    }

    func land(_ shot: LandedShot, as id: UInt64, on target: CaptureTarget) {
        let scene = Scene(shot, target: target, shown: scenes[id]?.shown)
        scenes[id] = scene
        Task { _ = try? await source(scene) }
    }

    func keep(_ kept: (UInt64) -> Bool) { scenes = scenes.filter { kept($0.key) } }

    func removeAll() { scenes.removeAll() }

    func ready(_ id: UInt64, _ marks: [InkMark]) -> Bool { composed(id, marks) != nil }

    private func composed(_ id: UInt64, _ marks: [InkMark]) -> Data? {
        guard let composed = scenes[id]?.composed, composed.marks == marks else { return nil }
        return composed.png
    }

    func compose(_ id: UInt64, _ marks: [InkMark]) -> Task<Data, any Error> {
        guard let scene = scenes[id] else { return Task { throw CaptureIssue.noImage } }
        if let ready = composed(id, marks) { return Task { ready } }
        if let composing = scene.composing, composing.marks == marks { return composing.job }
        let job = Task { [budget] in
            defer { if scene.composing?.marks == marks { scene.composing = nil } }
            let png = try await Self.compose(source(scene), size: scene.size, marks: marks, budget: budget)
            if scene.composing?.marks == marks { scene.composed = (marks, png) }
            return png
        }
        scene.composing = (marks, job)
        return job
    }

    func composeNow(_ id: UInt64, _ marks: [InkMark]) throws -> Data {
        if let ready = composed(id, marks) { return ready }
        guard let scene = scenes[id],
              let source = try scene.png ?? scene.waiting.map({ try InkDrawing.png($0.frame.image) }) else {
            throw CaptureIssue.noImage
        }
        let png = try InkDrawing.png(InkDrawing.composite(InkDrawing.image(source), size: scene.size, marks: marks))
        scene.composed = (marks, png)
        return png
    }

    func thumbnail(_ id: UInt64, _ marks: [InkMark], height: CGFloat) -> NSImage? {
        guard let scene = scenes[id] else { return nil }
        if scene.drawn != marks, scene.drawing != marks {
            scene.drawing = marks
            Task { await drawThumbnail(scene, marks, height: height) }
        }
        let size = NSSize(width: (height * scene.size.width / scene.size.height).rounded(), height: height)
        return NSImage(cgImage: scene.shown, size: size)
    }

    private func drawThumbnail(_ scene: Scene, _ marks: [InkMark], height: CGFloat) async {
        let image = await Self.mark(scene.small, size: scene.size, marks: marks, height: height)
        guard scene.drawing == marks else { return }
        scene.drawing = nil
        scene.drawn = marks
        scene.shown = image
        drawnThumbnails += 1
        thumbnailDrawn?()
    }

    private func source(_ scene: Scene) async throws -> Data {
        if let png = scene.png { return png }
        if let encoding = scene.encoding { return try await encoding.value }
        guard let shot = scene.waiting else { throw CaptureIssue.noImage }
        let encoding = Task {
            defer { scene.encoding = nil }
            let png = try await Self.encode(shot.frame.image)
            scene.png = png
            scene.waiting = nil
            return png
        }
        scene.encoding = encoding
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
