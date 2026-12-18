@testable import AgentAnnotateKit
import AppKit
import VikyEngineCore

extension AnnotateApp {
    static func checkVoice() async throws {
        var failures: [String] = []
        let checks: [(String, @MainActor () async throws -> Void)] = [
            ("spoken notes", checkSpokenNotesCopy), ("timed notes", checkTimedNotes), ("copy wait", checkCopyWaits),
            ("failed take", checkFailedTake), ("voice off", checkVoiceOff), ("missing key", checkMissingKey),
            ("denied microphone", checkDeniedMicrophone), ("discard", checkDiscard),
            ("pause before open", checkPauseBeforeOpen), ("capture failure", checkCaptureFailure),
            ("take limit", checkTakeLimit), ("voice-only copy", checkVoiceOnlyCopy),
            ("cancel with failure", checkCancelWithFailure), ("key changes", checkKeyChanges),
            ("key removal", checkRemoveWins), ("upload encoding", checkUploadEncoding),
            ("line breaks", checkLineBreaks), ("review height", checkReviewHeight),
            ("action cutoff", checkActionCutoff), ("ended before click", checkEndedBeforeClick),
            ("key change stops sends", checkKeyChangeStopsSends), ("short and quiet takes", checkShortAndQuietTakes),
        ]
        for (name, check) in checks {
            do { try await check() } catch { failures.append("\(name): \(error.localizedDescription)") }
        }
        if !failures.isEmpty { throw VoiceFailure(message: failures.joined(separator: "\n")) }
        print("Voice notes, pause boundary, copy wait, retry, capture failure, take limit, keys, upload encoding, review layout, action cutoff, key changes and short takes passed")
    }

    private static func checkSpokenNotesCopy() async throws {
        let first = speech(0.5, frequency: 0.1)
        let later = speech(0.5, frequency: 0.15)
        let second = speech(0.5, frequency: 0.2)
        let rig = try VoiceRig(takes: [(first, 1_000_000_000), (second, 5_000_000_000)],
                               replies: [.text("First note."), .text(" Second note. ")])
        defer { rig.finish() }
        let app = rig.app(voice: true)
        let session = try rig.session()
        session.text = "Fix the header."
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.mark(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        app.handle(.pause)
        rig.microphone.speak([Float](repeating: 0.9, count: 16_000))
        app.handle(.pause)
        rig.microphone.speak(later)
        app.showReview()
        try await VoiceCheck.waitUntil("review sends the first take") { rig.script.received.count == 1 }
        app.resume()
        try await VoiceCheck.waitUntil("resuming from review opens a new take") { rig.microphone.opened == 2 }
        try await VoiceCheck.mark(session)
        let voice = app.voice
        try VoiceCheck.expect(app.key(try VoiceCheck.enter()), "The recording dock must handle Return with voice")
        try VoiceCheck.expect(dock.noticeText == "Transcribing…" && dock.noticeKind == .busy,
                              "Copy must show Transcribing… with a spinner while takes finish")
        try await VoiceCheck.waitUntil("the copy finishes") { app.pendingCopy == nil && app.session == nil }
        let items = rig.pasteboard.pasteboardItems ?? []
        try VoiceCheck.expect(items.map(\.types) == [[VoiceCheck.textType], [.png], [.png]],
                              "Spoken notes must keep one text item followed by the PNG items")
        let expected = "Fix the header.\n\nSpoken notes:\nFirst note.\nSecond note."
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == expected, "Copied text was \(VoiceCheck.copiedText(rig) ?? "nil")")
        let received = rig.script.received
        try VoiceCheck.expect(received.joined().allSatisfy { abs($0) < 0.6 }, "Audio spoken after Pause reached a take")
        try VoiceCheck.expect(received.count == 2 && rig.microphone.opened == 2,
                              "Pause must keep the take and review must end it, got \(received.count) takes")
        try VoiceCheck.expect(Array(received[0].prefix(first.count)) == first && Array(received[0].suffix(later.count)) == later
                              && Array(received[1].prefix(second.count)) == second,
                              "Each take must send the audio recorded while not paused")
        await voice?.closing?.value
        try VoiceCheck.expect(!rig.microphone.isOpen && voice?.takes.isEmpty == true, "Closing must release the microphone and audio")
    }

    private static func checkTimedNotes() async throws {
        let rig = try VoiceRig(takes: [(speech(0.8, frequency: 0.1), 1_000_000_000), (speech(0.5, frequency: 0.2), 5_000_000_000)],
                               replies: [.words([WordTiming(word: "Hello", start: 0.1, end: 0.3),
                                                 WordTiming(word: "header", start: 0.6, end: 0.75)]),
                                         .words([WordTiming(word: "footer", start: 0.2, end: 0.4)])])
        defer { rig.finish() }
        let app = rig.app(voice: true)
        let session = try rig.session()
        _ = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        rig.holdingShots = true
        rig.clock = 1_400_000_000
        session.arm(.pen, at: session.frame)
        session.begin(at: CGPoint(x: 10, y: 10))
        session.end(at: CGPoint(x: 15, y: 15))
        rig.clock = 1_700_000_000
        rig.releaseShots()
        await session.pendingMark?.value
        app.showReview()
        try await VoiceCheck.waitUntil("review sends the first take") { rig.script.received.count == 1 }
        app.resume()
        try await VoiceCheck.waitUntil("resuming opens a second take") { rig.microphone.opened == 2 }
        rig.clock = 4_000_000_000
        try await VoiceCheck.mark(session)
        app.showReview()
        try await VoiceCheck.waitUntil("both takes are transcribed") { app.voice?.isPending == false && app.voice?.spoken.count == 2 }
        guard let review = app.review else { throw VoiceFailure(message: "Review must open") }
        try VoiceCheck.expect(review.spokenText == "Spoken notes:\nHello header\n[2] footer",
                              "A screenshot must take the time its image was requested, got \(review.spokenText ?? "nil")")
        try VoiceCheck.button("Remove capture", in: review.view).performClick(nil)
        try VoiceCheck.expect(review.spokenText == "Spoken notes:\nHello header footer",
                              "With one image left the words must share one line, got \(review.spokenText ?? "nil")")
        app.teardown()
    }

    private static func checkCopyWaits() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("Held note.")])
        defer { rig.finish() }
        rig.script.hold()
        let app = rig.app(voice: true)
        let session = try rig.session()
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.mark(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("copy sends the take") { rig.script.received.count == 1 }
        try VoiceCheck.expect(app.pendingCopy != nil && rig.pasteboard.pasteboardItems?.isEmpty != false && app.session === session,
                              "Copy must wait for the pending take")
        try VoiceCheck.expect(dock.noticeText == "Transcribing…", "The dock must say Transcribing… while copy waits")
        _ = app.key(try VoiceCheck.escape())
        app.handle(.review)
        try VoiceCheck.expect(app.review == nil && session.phase == .recording && app.pendingCopy != nil,
                              "Escape or Review must not cancel a waiting copy")
        rig.script.release()
        try await VoiceCheck.waitUntil("the copy finishes") { app.pendingCopy == nil }
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == "Spoken notes:\nHeld note.",
                              "Copy after waiting must include the take, got \(VoiceCheck.copiedText(rig) ?? "nil")")
        try VoiceCheck.expect(VoiceCheck.shows("Copied", in: app.dock.contentView), "Copy after waiting must show Copied")

        let held = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("Held in review.")])
        defer { held.finish() }
        held.script.hold()
        let reviewing = held.app(voice: true)
        let reviewed = try held.session()
        _ = reviewing.attachVoiceFixture(reviewed)
        try await VoiceCheck.mark(reviewed)
        try await VoiceCheck.waitUntil("the microphone opens") { held.microphone.isOpen }
        reviewing.showReview()
        guard let review = reviewing.review else { throw VoiceFailure(message: "Review must open") }
        try await VoiceCheck.waitUntil("review sends the take") { held.script.received.count == 1 }
        try VoiceCheck.button("Copy", in: review.view).performClick(nil)
        _ = reviewing.key(try VoiceCheck.escape())
        try VoiceCheck.expect(reviewed.phase == .review && reviewing.pendingCopy != nil,
                              "Escape must not cancel a waiting review copy")
        held.script.release()
        try await VoiceCheck.waitUntil("the review copy finishes") { reviewing.pendingCopy == nil }
        try VoiceCheck.expect(VoiceCheck.copiedText(held) == "Spoken notes:\nHeld in review.",
                              "Review copy after waiting produced \(VoiceCheck.copiedText(held) ?? "nil")")
        reviewing.teardown()
    }

    private static func checkFailedTake() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)],
                               replies: [.failure("Incorrect API key provided: \(fixtureKey)."), .text("Retried note.")])
        defer { rig.finish() }
        let app = rig.app(voice: true)
        let session = try rig.session()
        session.text = "Check this."
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.mark(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("a failed take opens review") { app.review != nil && session.phase == .review }
        guard let review = app.review else { throw VoiceFailure(message: "A failed take must open review") }
        let status = review.voiceStatusText ?? ""
        try VoiceCheck.expect(status.hasPrefix("Transcription failed: Incorrect API key provided"),
                              "Review must show the engine failure, got \(status)")
        try VoiceCheck.expect(try VoiceCheck.button("Retry", in: review.view).isHidden == false, "Review must offer Retry")
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == "Check this.", "Copy must still place what was transcribed")
        let visible = [status, app.voice?.failure ?? "", dock.noticeText ?? "", app.dockNotice ?? ""]
        try VoiceCheck.expect(visible.allSatisfy { !$0.contains(fixtureKey) }, "The API key leaked into a failure message")
        try VoiceCheck.button("Retry", in: review.view).performClick(nil)
        try await VoiceCheck.waitUntil("Retry finishes") { app.voice?.isPending == false }
        try VoiceCheck.expect(rig.script.received.count == 2 && rig.script.received[0] == rig.script.received[1],
                              "Retry must resend the kept audio")
        try VoiceCheck.expect(review.voiceStatusText == nil && review.spokenText == "Spoken notes:\nRetried note.",
                              "A successful retry must clear the failure and show the notes")
        try VoiceCheck.button("Copy", in: review.view).performClick(nil)
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == "Check this.\n\nSpoken notes:\nRetried note.",
                              "Review copy after retry produced \(VoiceCheck.copiedText(rig) ?? "nil")")
        try VoiceCheck.expect(rig.pasteboard.pasteboardItems?.count == 2, "Review copy must keep the PNG item")
        app.teardown()
    }

    private static func checkVoiceOff() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)])
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let session = try rig.session()
        _ = app.attachVoiceFixture(session)
        try await VoiceCheck.mark(session)
        app.handle(.pause)
        app.handle(.pause)
        _ = app.key(try VoiceCheck.enter())
        try VoiceCheck.expect(app.voice == nil && rig.inputs == 0 && rig.transcribers == 0 && rig.microphone.opened == 0,
                              "Voice off must use no audio input and no transport")
        try VoiceCheck.expect(rig.pasteboard.pasteboardItems?.map(\.types) == [[.png]], "Voice off must copy at once")
    }

    private static func checkMissingKey() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        try VoiceCheck.expect(!DisplayArea.available.isEmpty, "A display is required to exercise the offscreen picker")
        app.openPicker()
        guard let picker = app.picker else { throw VoiceFailure(message: "The picker must open") }
        try VoiceCheck.button("Voice", in: picker.view).performClick(nil)
        try VoiceCheck.expect(app.settings?.section == .providers, "Turning Voice on without a key must open Providers")
        try VoiceCheck.expect(!app.wantsVoice && (try VoiceCheck.button("Voice", in: picker.view)).caption == "Voice off",
                              "Voice must stay off until a key is saved")
        rig.verify = { _, key in .refused("Incorrect API key provided: \(key)") }
        try await SettingsCheck.saveKey("sk-refused-key", for: .openai, in: app)
        let page = try SettingsCheck.providers(app)
        guard let row = page.row(.openai) else { throw VoiceFailure(message: "The OpenAI row must exist") }
        try VoiceCheck.expect(!row.message.isHidden && row.message.label.stringValue.hasPrefix("Incorrect API key provided")
                              && !row.message.label.stringValue.contains("sk-refused-key"),
                              "A refused key must show the refusal without the key")
        try VoiceCheck.expect(rig.keys.key == nil && !app.wantsVoice, "A refused key must not be stored")
        rig.verify = { _, _ in .valid }
        try await SettingsCheck.saveKey(fixtureKey, for: .openai, in: app)
        try VoiceCheck.expect(rig.keys.key == fixtureKey && app.wantsVoice && rig.defaults.bool(forKey: AnnotateApp.voiceDefaultsKey),
                              "A verified key must be stored and turn Voice on")
        try VoiceCheck.expect((try VoiceCheck.button("Voice", in: picker.view)).caption == "Voice on", "The picker must show Voice on")
        app.teardown()

        rig.keys.key = nil
        let started = rig.app(voice: true)
        let session = try rig.session()
        let dock = started.attachVoiceFixture(session)
        try VoiceCheck.expect(dock.noticeText == "Voice is off: no OpenAI key is saved." && started.voice == nil
                              && rig.inputs == 0, "Starting with Voice on and no key must say so and record nothing")
        started.teardown()
    }

    private static func checkDeniedMicrophone() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)])
        defer { rig.finish() }
        rig.access = false
        let app = rig.app(voice: true)
        let session = try rig.session()
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("the dock names the denial") { dock.noticeText != nil }
        try VoiceCheck.expect(dock.noticeText == "Voice is off: microphone access is denied." && dock.noticeKind == .alert,
                              "A denied microphone must be named in the dock, got \(dock.noticeText ?? "nil")")
        try VoiceCheck.expect(app.dock.frame.height >= dock.view.fittingSize.height,
                              "The dock must grow to show its notice, \(app.dock.frame.height) < \(dock.view.fittingSize.height)")
        try VoiceCheck.expect(rig.inputs == 0 && rig.transcribers == 0, "A denied microphone must not open input")
        app.handle(.pause)
        app.handle(.pause)
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(rig.inputs == 0, "Resuming must not retry a denied microphone")
        try await VoiceCheck.mark(session)
        _ = app.key(try VoiceCheck.enter())
        try VoiceCheck.expect(session.phase == .closed && rig.pasteboard.pasteboardItems?.map(\.types) == [[.png]],
                              "Copy must proceed at once with voice turned off")
    }

    private static func checkDiscard() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)])
        defer { rig.finish() }
        let app = rig.app(voice: true)
        let session = try rig.session()
        _ = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("recording holds the microphone") { rig.microphone.isOpen }
        let voice = app.voice
        app.handle(.cancel)
        await voice?.closing?.value
        try VoiceCheck.expect(!rig.microphone.isOpen && voice?.takes.isEmpty == true && rig.transcribers == 0,
                              "Discard must cancel the take, drop its audio and send nothing")
    }
}
