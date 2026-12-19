@testable import AgentAnnotateKit
import AppKit

@MainActor
final class ShotQueue {
    static let size = CGSize(width: 400, height: 260)
    private var images: [CGImage]
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var holding = false

    init(_ scales: [CGFloat]) throws {
        images = try scales.enumerated().map { try ShotSource.render($0.offset, size: Self.size, scale: $0.element) }
    }

    func next() async throws -> CGImage {
        guard !images.isEmpty else { throw CaptureIssue.noImage }
        let image = images.removeFirst()
        if holding { await withCheckedContinuation { waiting.append($0) } }
        return image
    }

    func release() {
        holding = false
        let held = waiting
        waiting = []
        for waiter in held { waiter.resume() }
    }
}

extension AnnotateApp {
    private static let light: CGFloat = 1
    private static let slow: CGFloat = 6
    private static let heavy: CGFloat = 12

    static let exportRaces: [(String, @MainActor () async throws -> Void)] = [
        ("newest picture", newestPictureOutrunsTheFirst), ("undone mark", undoneMarkKeepsTheNewestPicture),
        ("Finish while capturing", { @MainActor in try await keepsEverything("Finish", whileCapturing: true) }),
        ("Finish while encoding", { @MainActor in try await keepsEverything("Finish", whileCapturing: false) }),
        ("Review while capturing", { @MainActor in try await keepsEverything("Review", whileCapturing: true) }),
        ("Review while encoding", { @MainActor in try await keepsEverything("Review", whileCapturing: false) }),
        ("Quit while capturing", { @MainActor in try await keepsEverything("Quit", whileCapturing: true) }),
        ("Quit while encoding", { @MainActor in try await keepsEverything("Quit", whileCapturing: false) }),
    ]

    private static func queued(_ rig: VoiceRig, _ scales: [CGFloat]) throws
        -> (app: AnnotateApp, session: CaptureSession, queue: ShotQueue, pictures: [CGImage]) {
        let queue = try ShotQueue(scales)
        let app = rig.app(voice: false)
        let frame = CGRect(origin: .zero, size: ShotQueue.size)
        let session = CaptureSession(target: .display(1, region: frame), frame: frame) { bounds in
            CapturedFrame(image: try await queue.next(), frame: bounds, captured: 0)
        }
        _ = app.attachVoiceFixture(session)
        let pictures = try scales.enumerated().map { try ShotSource.render($0.offset, size: ShotQueue.size, scale: $0.element) }
        return (app, session, queue, pictures)
    }

    private static func draw(_ session: CaptureSession, y: CGFloat) {
        session.begin(at: CGPoint(x: 20, y: y))
        session.drag(to: CGPoint(x: 120, y: y))
        session.end(at: CGPoint(x: 120, y: y))
    }

    private static func copied(_ rig: VoiceRig) -> [Data] {
        (rig.pasteboard.pasteboardItems ?? []).compactMap { $0.data(forType: .png) }
    }

    private static func composed(_ picture: CGImage, _ marks: [InkMark]) throws -> Data {
        try InkDrawing.png(InkDrawing.composite(InkDrawing.image(InkDrawing.png(picture)), size: ShotQueue.size, marks: marks))
    }

    private static func newestPictureOutrunsTheFirst() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let (app, session, _, pictures) = try queued(rig, [heavy, light])
        draw(session, y: 60)
        await session.pendingMark?.value
        draw(session, y: 120)
        await session.pendingMark?.value
        _ = try await Task.detached { [slow = pictures[0]] in try InkDrawing.png(slow) }.value
        try await VoiceCheck.quiet()
        app.finish()
        try await VoiceCheck.waitUntil("Finish lands") { app.landing != nil && app.landingJob == nil }
        try VoiceCheck.expect(copied(rig) == [try composed(pictures[1], session.marks.active)] && session.marks.count == 2,
                              "A first picture that takes longer to make must not replace the newest one, got \(copied(rig).count) images")
        app.teardown()
    }

    private static func undoneMarkKeepsTheNewestPicture() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let (app, session, _, pictures) = try queued(rig, [slow, heavy])
        draw(session, y: 60)
        await session.pendingMark?.value
        let first = session.shots.compose(1, session.marks.active)
        draw(session, y: 120)
        await session.pendingMark?.value
        app.handle(.undo)
        app.finish()
        _ = try await first.value
        try await VoiceCheck.waitUntil("Finish lands") { app.landing != nil && app.landingJob == nil }
        try VoiceCheck.expect(session.marks.count == 1 && copied(rig) == [try composed(pictures[1], session.marks.active)],
                              "An image of the same marks over the older picture must not be copied")
        app.teardown()
    }

    private static func keepsEverything(_ press: String, whileCapturing: Bool) async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        rig.quitChoice = .keep
        let (app, session, queue, pictures) = try queued(rig, [light, heavy])
        draw(session, y: 60)
        await session.pendingMark?.value
        queue.holding = whileCapturing
        draw(session, y: 120)
        if !whileCapturing { await session.pendingMark?.value }
        let images: () -> [Data]?
        switch press {
        case "Finish":
            app.finish()
            images = { app.landing != nil && app.landingJob == nil ? copied(rig) : nil }
        case "Review":
            app.showReview()
            images = { app.review == nil ? nil : session.reviewImages }
        default:
            try VoiceCheck.expect(app.decideQuit { _ in } == .terminateLater, "Quit must wait for the picture")
            images = { rig.archive.saved.first?.screenshots }
        }
        if whileCapturing { try await VoiceCheck.quiet() }
        queue.release()
        try await VoiceCheck.waitUntil("\(press) is done") { images() != nil }
        let marks = session.marks.active
        try VoiceCheck.expect(marks.count == 2 && images() == [try composed(pictures[1], marks)],
                              "Both marks and the newest picture must survive, got \(marks.count) marks and \(images()?.count ?? 0) images")
        app.teardown()
    }
}
