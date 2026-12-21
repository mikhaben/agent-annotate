@testable import AgentAnnotateKit
import AppKit

@MainActor
extension JourneyCheck {
    static let asideChecks: [(String, @MainActor () async throws -> Void)] = [
        ("finish aside", finishAside), ("finish aside failure", finishAsideFailure),
    ]

    private static func finishWhileTranscribing(_ rig: VoiceRig, focused: @escaping (Bool) -> Void) async throws -> AnnotateApp {
        rig.defaults.set(FinishDestination.paste.rawValue, forKey: FinishDestination.defaultsKey)
        let app = rig.app(voice: true) { _, key in focused(key) }
        let session = try rig.session()
        _ = app.attachVoiceFixture(session)
        try await VoiceCheck.mark(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        app.pasteTarget = rig.frontmost
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("Finish sends the take") { rig.script.received.count == 1 }
        return app
    }

    static func finishAside() async throws {
        for movesOn in [false, true] {
            let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("Held note.")])
            defer { rig.finish() }
            rig.script.hold()
            var focused: [Bool] = []
            let app = try await finishWhileTranscribing(rig) { focused.append($0) }
            try VoiceCheck.expect(app.finishingAside && app.resultNotice?.text == "Transcribing…"
                                  && app.resultNotice?.kind == .working && app.resultNotice?.actionTitles == [],
                                  "Finish must leave the screen and show Transcribing… in a pill, got \(app.resultNotice?.text ?? "nil")")
            try VoiceCheck.expect(!focused.isEmpty && !focused.contains(true), "The pill must not take the keyboard, got \(focused)")
            try VoiceCheck.expect(!app.key(try VoiceCheck.escape()) && app.session?.phase == .recording && !app.askingDiscard,
                                  "Keys must go to the other app while the pill waits")
            if movesOn { rig.frontmost = PasteTarget(pid: 77, name: "Safari") }
            rig.script.release()
            try await VoiceCheck.waitUntil("the result lands") { app.landing != nil && app.landingJob == nil }
            try VoiceCheck.expect(VoiceCheck.copiedText(rig) == VoiceCheck.notes("Held note.") && !focused.contains(true),
                                  "The result must be copied without taking the keyboard, got \(focused)")
            guard movesOn else {
                try VoiceCheck.expect(rig.pastes.map(\.name) == ["Notes"]
                                      && app.resultNotice?.text == "Pasted 1 screenshot and notes into Notes",
                                      "Still in the app, the result must be pasted, got \(app.resultNotice?.text ?? "nil")")
                app.teardown()
                continue
            }
            try VoiceCheck.expect(rig.pastes.isEmpty && app.resultNotice?.text == "Copied 1 screenshot and notes"
                                  && app.resultNotice?.actionTitles.first == "Paste into Notes",
                                  "After moving to another app the result must wait for Paste into Notes, got \(app.resultNotice?.actionTitles ?? [])")
            try VoiceCheck.button("Paste into Notes", in: try unwrap(app.resultNotice)).performClick(nil)
            try await VoiceCheck.waitUntil("the paste runs") { app.landing?.pasted != nil }
            try VoiceCheck.expect(rig.pastes.map(\.name) == ["Notes"] && app.resultNotice?.text == "Pasted 1 screenshot and notes into Notes",
                                  "Paste into Notes must paste there, got \(app.resultNotice?.text ?? "nil")")
            app.teardown()
        }
    }

    static func finishAsideFailure() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.failure("Server unavailable.")])
        defer { rig.finish() }
        rig.script.hold()
        let app = try await finishWhileTranscribing(rig) { _ in }
        rig.script.release()
        try await VoiceCheck.waitUntil("the take fails") { app.finishFailed && app.pendingCopy == nil }
        try VoiceCheck.expect(app.finishingAside && app.resultNotice?.kind == .alert
                              && app.resultNotice?.actionTitles.contains("Back to capture") == true
                              && app.resultNotice?.actionTitles.contains("Copy without voice") == true
                              && rig.pasteboard.pasteboardItems?.isEmpty != false,
                              "A failed take must show in the pill with its actions, got \(app.resultNotice?.actionTitles ?? [])")
        try VoiceCheck.button("Back to capture", in: try unwrap(app.resultNotice)).performClick(nil)
        try VoiceCheck.expect(!app.finishingAside && app.dock.contentView === app.recording?.view
                              && app.recording?.noticeActions.contains("Copy without voice") == true,
                              "Back to capture must bring the toolbar back with the failure, got \(app.recording?.noticeText ?? "nil")")
        app.teardown()
    }
}
