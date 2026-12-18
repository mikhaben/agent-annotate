@testable import AgentAnnotateKit
import AppKit

@MainActor
extension JourneyCheck {
    static let quitChecks: [(String, @MainActor () async throws -> Void)] = [
        ("quit keeps a live take", quitKeepsLiveTake), ("quit question", quitQuestion), ("quit from review", quitFromReview),
        ("quit declined", quitDeclined), ("discard while quitting", discardWhileQuitting),
        ("result closed behind the quit question", closedBehindQuestion),
    ]

    static func quitKeepsLiveTake() async throws {
        let root = try videoRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let spoken = tone(1, loudAt: [0.6])
        let rig = try VoiceRig(takes: [(spoken, clock(10))], replies: [.text("Never arrives.")])
        defer { rig.finish() }
        let (app, session, _) = try await recording(rig, voice: true)
        session.text = "Fix the header."
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        let video = try SilentVideo(temporaryRoot: root)
        try await video.addClip("1.mov", from: 10, to: 11, frames: [(10.1, 60)])
        app.video = video
        let movie = root.appending(path: "kept.mov")
        rig.archive.inspect = { session in
            if let video = session.video { try FileManager.default.copyItem(at: video, to: movie) }
        }
        rig.quitChoice = .keep
        rig.script.hold()
        var replies: [Bool] = []
        try VoiceCheck.expect(app.decideQuit { replies.append($0) } == .terminateLater, "Quit and keep must wait for the take")
        try await VoiceCheck.waitUntil("History keeps the session without the transcript") { !replies.isEmpty }
        let saved = rig.archive.saved.first
        try VoiceCheck.expect(replies == [true] && saved?.voice.first?.samples.prefix(spoken.count).elementsEqual(spoken) == true
                              && saved?.voice.first?.transcript == nil,
                              "Quit must keep the live take's audio, got \(saved?.voice.map(\.samples.count) ?? [])")
        try VoiceCheck.expect(saved?.copiedText == "Fix the header.",
                              "The kept session must hold the composed text, got \(saved?.copiedText ?? "nil")")
        try await expectLoud(in: movie, at: [0.6], "A video kept by Quit must have its soundtrack")
        app.teardown()
        rig.script.release()
    }

    static func quitQuestion() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let session = try rig.session(at: CGPoint(x: -20_000, y: -20_000))
        _ = app.attachVoiceFixture(session)
        let overlay = DrawingOverlay(session: session, validateStart: { true })
        app.overlay = overlay
        let dim = DimPanel()
        dim.panel.setFrame(session.frame, display: false)
        app.dim = dim
        overlay.panel.orderFrontRegardless()
        app.updateSession()
        try await VoiceCheck.mark(session)
        try VoiceCheck.expect(overlay.panel.isVisible && !overlay.panel.ignoresMouseEvents && dim.panel.isVisible,
                              "The pen must be armed over the target before Quit asks")
        var asked: [(paused: Bool, covered: Bool)] = []
        rig.quitAsked = { asked.append((session.phase == .paused, overlay.panel.isVisible || dim.panel.isVisible || app.dock.isVisible)) }
        _ = app.decideQuit { _ in }
        try VoiceCheck.expect(asked.count == 1 && asked[0].paused && !asked[0].covered,
                              "The quit question must come with recording paused and nothing of ours over it, got \(asked)")
        try VoiceCheck.expect(session.phase == .recording && overlay.panel.isVisible && dim.panel.isVisible,
                              "Cancel must bring the recording back")
        app.togglePause()
        _ = app.decideQuit { _ in }
        try VoiceCheck.expect(session.phase == .paused, "Cancel must leave a paused session paused")
        app.teardown()
    }

    static func quitFromReview() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        rig.quitChoice = .finish
        let (app, session, _) = try await recording(rig)
        await app.openReview()
        try VoiceCheck.expect(session.phase == .review && app.landing == nil, "The review must open before anything lands")
        var replies: [Bool] = []
        try VoiceCheck.expect(app.decideQuit { replies.append($0) } == .terminateLater, "Finish and Copy from review must land first")
        try await VoiceCheck.waitUntil("the review lands") { !replies.isEmpty }
        try VoiceCheck.expect(replies == [true] && rig.archive.saved.count == 1 && rig.pasteboard.pasteboardItems?.count == 1,
                              "Finish and Copy from review must copy, save and quit, got \(replies)")
        app.teardown()

        let (sheeted, _, _) = try await recording(rig)
        sheeted.dock.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        sheeted.dock.beginSheet(NSWindow(contentRect: CGRect(x: 0, y: 0, width: 40, height: 40), styleMask: .titled,
                                         backing: .buffered, defer: true), completionHandler: nil)
        try VoiceCheck.expect(sheeted.dock.attachedSheet != nil, "The dock must hold a sheet for this check")
        replies = []
        try VoiceCheck.expect(sheeted.decideQuit { replies.append($0) } == .terminateLater && sheeted.dock.attachedSheet == nil,
                              "Finish and Copy must close an error sheet and land")
        try await VoiceCheck.waitUntil("the finish lands") { !replies.isEmpty }
        try VoiceCheck.expect(replies == [true] && rig.archive.saved.count == 2, "A sheet must not stop Finish and Copy, got \(replies)")
        sheeted.teardown()
    }

    static func closedBehindQuestion() async throws {
        for (choice, expected) in [(QuitChoice.keep, NSApplication.TerminateReply.terminateNow),
                                   (.finish, .terminateNow), (.cancel, .terminateCancel)] {
            let rig = try VoiceRig(key: nil)
            defer { rig.finish() }
            rig.quitChoice = choice
            let app = rig.app(voice: false)
            let session = try rig.session(at: CGPoint(x: -20_000, y: -20_000))
            _ = app.attachVoiceFixture(session)
            let overlay = DrawingOverlay(session: session, validateStart: { true })
            app.overlay = overlay
            overlay.panel.orderFrontRegardless()
            app.updateSession()
            try await VoiceCheck.mark(session)
            rig.quitAsked = { app.teardown() }
            let reply = app.decideQuit { _ in }
            try VoiceCheck.expect(reply == expected && app.quitReply == nil && !app.keepingForQuit && !overlay.panel.isVisible,
                                  "A session that closed behind the quit question must neither hold Quit nor come back, got \(reply.rawValue) for \(choice), overlay \(overlay.panel.isVisible)")
        }
    }

    static func quitDeclined() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("")])
        defer { rig.finish() }
        rig.quitChoice = .finish
        let app = rig.app(voice: true)
        let session = try rig.session()
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        var replies: [Bool] = []
        try VoiceCheck.expect(app.decideQuit { replies.append($0) } == .terminateLater, "Finish and Copy must wait for the transcript")
        try await VoiceCheck.waitUntil("the finish is declined") { !replies.isEmpty }
        try VoiceCheck.expect(replies == [false] && app.quitReply == nil && dock.noticeText == "No speech heard",
                              "A finish with nothing to copy must abandon Quit and say why, got \(replies) \(dock.noticeText ?? "nil")")
        app.togglePause()
        try await VoiceCheck.mark(session)
        app.finish(voiceless: true)
        try await VoiceCheck.waitUntil("the next finish lands") { app.landing != nil && app.landingJob == nil }
        try VoiceCheck.expect(replies == [false], "A later finish must not answer the abandoned Quit")
        app.teardown()
    }

    static func discardWhileQuitting() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("Late.")])
        defer { rig.finish() }
        rig.quitChoice = .finish
        let (app, _, _) = try await recording(rig, voice: true)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        rig.script.hold()
        var replies: [Bool] = []
        _ = app.decideQuit { replies.append($0) }
        app.teardown()
        rig.script.release()
        try VoiceCheck.expect(replies == [true] && app.quitReply == nil, "Discarding the session must finish the Quit it was holding, got \(replies)")
    }
}
