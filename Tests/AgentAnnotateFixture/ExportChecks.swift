@testable import AgentAnnotateKit
import AppKit

extension AnnotateApp {
    static func checkExport() async throws {
        let checks: [(String, @MainActor () async throws -> Void)] = [
            ("budget", capturesStayInBudget), ("oversized capture", oversizedCaptureIsGranted),
            ("ordered Finish", finishCopiesEveryImageInOrder), ("failed image", failedImageIsShown),
        ] + exportRaces
        var failures: [String] = []
        for (name, check) in checks {
            do { try await check() } catch { failures.append("\(name): \(error.localizedDescription)") }
        }
        if !failures.isEmpty { throw VoiceFailure(message: failures.joined(separator: "\n")) }
        print("Decoded capture budget, oversized captures, ordered Finish with late marks, a failed image, "
              + "the newest picture out of order and Finish, Review and Quit while a picture is made passed")
    }

    private static let shotSize = CGSize(width: 400, height: 260)
    private static let shotScale: CGFloat = 2

    private static func shot(_ number: Int) throws -> CapturedFrame {
        CapturedFrame(image: try ShotSource.render(number, size: shotSize, scale: shotScale),
                      frame: CGRect(origin: .zero, size: shotSize), captured: 0)
    }

    private static func expected(_ number: Int, _ marks: [InkMark]) throws -> Data {
        let stored = try InkDrawing.image(InkDrawing.png(shot(number).image))
        return try InkDrawing.png(InkDrawing.composite(stored, size: shotSize, marks: marks))
    }

    private static func capturesStayInBudget() async throws {
        let image = try shot(0).image
        let bytes = image.bytesPerRow * image.height
        let budget = PixelBudget(limit: bytes * 5 / 2)
        let shots = SceneShots(budget: budget)
        let count = 12
        let ink = Marks()
        var landed = 0
        var failure: (any Error)?
        for number in 0..<count {
            let frame = try shot(number)
            _ = ink.add(scene: UInt64(number), tool: .pen, points: [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 20 + number * 5)])
            Task {
                do {
                    shots.land(try await LandedShot.prepare(frame, budget: budget), as: UInt64(number),
                               on: .display(1, region: nil))
                    landed += 1
                } catch { failure = error }
            }
        }
        try await VoiceCheck.waitUntil("\(count) captures pass a budget of 2.5 captures") { landed == count || failure != nil }
        if let failure { throw failure }
        let jobs = (0..<count).map { number in
            shots.compose(UInt64(number), ink.active.filter { $0.scene == UInt64(number) })
        }
        for (number, job) in jobs.enumerated() {
            try VoiceCheck.expect(try await job.value == expected(number, ink.active.filter { $0.scene == UInt64(number) }),
                                  "Capture \(number) must keep its own pixels and marks")
        }
        try VoiceCheck.expect(budget.peak > bytes && budget.peak <= budget.limit,
                              "\(count) captures of \(bytes) bytes held \(budget.peak) decoded bytes, over the budget of \(budget.limit)")
        try await VoiceCheck.waitUntil("every decoded capture is released") { budget.used == 0 }
    }

    private static func oversizedCaptureIsGranted() async throws {
        let budget = PixelBudget(limit: 1_000)
        var finished = 0
        var failure: (any Error)?
        for number in 0..<3 {
            let frame = try shot(number)
            Task {
                do {
                    _ = try await LandedShot.prepare(frame, budget: budget)
                    finished += 1
                } catch { failure = error }
            }
        }
        try await VoiceCheck.waitUntil("captures larger than the whole budget land one at a time") { finished == 3 || failure != nil }
        if let failure { throw failure }
    }

    private static func recording(_ rig: VoiceRig, scenes: Int) async throws -> (app: AnnotateApp, session: CaptureSession) {
        let app = rig.app(voice: false)
        let source = ShotSource(size: shotSize, scale: shotScale)
        let frame = CGRect(origin: .zero, size: shotSize)
        let session = CaptureSession(target: .display(1, region: frame), frame: frame) { bounds in
            CapturedFrame(image: try await source.next(), frame: bounds, captured: 0)
        }
        _ = app.attachVoiceFixture(session)
        for _ in 0..<scenes {
            try await VoiceCheck.mark(session)
            source.advance()
        }
        try VoiceCheck.expect(session.screenshotCount == scenes, "The session must hold \(scenes) screenshots")
        return (app, session)
    }

    private static func finishCopiesEveryImageInOrder() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let scenes = 6
        let (app, session) = try await recording(rig, scenes: scenes)
        try VoiceCheck.expect(session.shots.budget.limit == PixelBudget.decodedCaptures, "A session must use the named budget")
        try await session.prepareExport()
        let order = session.marks.orderedScenes
        _ = session.marks.add(scene: order[1], tool: .arrow, points: [CGPoint(x: 20, y: 90), CGPoint(x: 150, y: 30)])
        try VoiceCheck.expect(!session.exportIsReady, "A new mark must make its screenshot stale")
        let before = rig.pasteboard.changeCount
        app.finish()
        try VoiceCheck.expect(app.landing == nil && app.landingJob != nil && rig.pasteboard.changeCount == before,
                              "Finish must not touch the clipboard before every image is ready")
        _ = session.marks.add(scene: order[4], tool: .rectangle, points: [CGPoint(x: 30, y: 30), CGPoint(x: 120, y: 80)])
        let marks = session.marks.active
        try await VoiceCheck.waitUntil("Finish lands") { app.landing != nil && app.landingJob == nil }
        let copied = (rig.pasteboard.pasteboardItems ?? []).compactMap { $0.data(forType: .png) }
        let wanted = try order.enumerated().map { index, scene in try expected(index, marks.filter { $0.scene == scene }) }
        try VoiceCheck.expect(copied == wanted, "Finish must copy all \(scenes) images with their latest marks, in order")
        app.teardown()
    }

    private static func failedImageIsShown() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let (app, session) = try await recording(rig, scenes: 2)
        var alerts: [String] = []
        app.showAlert = { alerts.append($0.messageText) }
        session.shots.removeAll()
        let before = rig.pasteboard.changeCount
        app.finish()
        try await VoiceCheck.waitUntil("the failed Finish is shown") { !alerts.isEmpty && app.landingJob == nil }
        try VoiceCheck.expect(alerts.count == 1 && app.landing == nil && rig.pasteboard.changeCount == before
                              && app.session === session && session.phase == .recording && session.marks.count == 2,
                              "A failed image must be shown once and leave the clipboard and the session alone")
        app.handle(.viewer)
        try await VoiceCheck.waitUntil("the failed viewer is shown") { alerts.count == 2 && app.openingCaptures == nil }
        app.teardown()
    }
}
