@testable import AgentAnnotateKit
import AppKit
import Synchronization
import VikyEngineCore

extension AnnotateApp {
    static func checkPauseBeforeOpen() async throws {
        let granted = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)])
        defer { granted.finish() }
        granted.holdingAccess = true
        let app = granted.app(voice: true)
        _ = app.attachVoiceFixture(try granted.session())
        try await VoiceCheck.waitUntil("the recorder asks for the microphone") { granted.accessRequests == 1 }
        app.handle(.pause)
        granted.grantAccess()
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(granted.inputs == 0 && granted.microphone.attempts == 0,
                              "A microphone permission granted after Pause must not open input")
        app.handle(.pause)
        try await VoiceCheck.waitUntil("resuming opens the microphone") { granted.microphone.opened == 1 }
        app.teardown()

        let opening = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("Paused audio.")])
        defer { opening.finish() }
        opening.microphone.holdOpen()
        let held = opening.app(voice: true)
        _ = held.attachVoiceFixture(try opening.session())
        try await VoiceCheck.waitUntil("the microphone starts opening") { opening.microphone.attempts == 1 }
        held.handle(.pause)
        opening.microphone.releaseOpen()
        try await VoiceCheck.waitUntil("the microphone opens") { opening.microphone.opened == 1 }
        await held.openReview()
        try await VoiceCheck.waitUntil("review ends the take") { held.voice?.isPending == false }
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(opening.script.received.isEmpty,
                              "Audio that arrived as the microphone opened after Pause was sent")
        held.teardown()

        let first = speech(0.5, frequency: 0.1)
        let second = speech(0.5, frequency: 0.2)
        let racing = try VoiceRig(takes: [(first, 1_000), (second, 2_000_000_000)], replies: [.text("After resume.")])
        defer { racing.finish() }
        let fast = racing.app(voice: true)
        _ = fast.attachVoiceFixture(try racing.session())
        guard let voice = fast.voice else { throw VoiceFailure(message: "Voice must start") }
        let update = voice.changed
        var toggled = false
        voice.changed = { [weak fast] in
            update?()
            guard !toggled, let fast else { return }
            toggled = true
            fast.handle(.pause)
            fast.handle(.pause)
        }
        try await VoiceCheck.waitUntil("a fresh take opens after the stale start") { racing.microphone.opened == 2 }
        await fast.openReview()
        try await VoiceCheck.waitUntil("review sends the take") { !racing.script.received.isEmpty && voice.isPending == false }
        let received = racing.script.received
        try VoiceCheck.expect(received.count == 1 && Array(received[0].prefix(second.count)) == second,
                              "A start that raced Pause and Resume must not keep audio from before the resume")
        fast.teardown()
    }

    static func checkCaptureFailure() async throws {
        let spoken = speech(0.5, frequency: 0.1)
        let rig = try VoiceRig(takes: [(spoken, 1_000)], replies: [.text("Kept note.")])
        defer { rig.finish() }
        let app = rig.app(voice: true)
        let session = try rig.session()
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.mark(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        rig.microphone.disconnect()
        try await VoiceCheck.waitUntil("the dock names the failure") { dock.noticeText?.hasPrefix("Voice recording failed:") == true }
        try await VoiceCheck.waitUntil("the retained audio is sent") { rig.script.received.count == 1 }
        try VoiceCheck.expect(Array(rig.script.received[0].prefix(spoken.count)) == spoken,
                              "A failed input must send the audio recorded before it failed")
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(rig.microphone.attempts == 1, "A failed input must not reopen on its own")
        await app.openReview()
        guard let review = app.review else { throw VoiceFailure(message: "Review must open") }
        try VoiceCheck.expect(review.voiceStatusText == "Voice recording failed: the scripted microphone disconnected"
                              && (try VoiceCheck.button("Retry", in: review.view)).isHidden,
                              "Review must keep the capture failure without a Retry that resends nothing, got \(review.voiceStatusText ?? "nil")")
        try VoiceCheck.expect(review.spokenText == VoiceCheck.notes("Kept note."), "Review must show the kept words")
        app.resume()
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the kept words land") { app.landing != nil && app.landingJob == nil }
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == VoiceCheck.notes("Kept note."),
                              "A microphone that failed after speech must still land the kept words")
        app.teardown()

        let stopping = try VoiceRig(takes: [(spoken, 1_000)], replies: [.text("Kept at stop.")])
        defer { stopping.finish() }
        stopping.microphone.failOnStop()
        let stopped = stopping.app(voice: true)
        _ = stopped.attachVoiceFixture(try stopping.session())
        try await VoiceCheck.waitUntil("the microphone opens") { stopping.microphone.isOpen }
        await stopped.openReview()
        try await VoiceCheck.waitUntil("the take settles") { stopped.voice?.isPending == false && !stopping.script.received.isEmpty }
        try VoiceCheck.expect(stopped.review?.spokenText == VoiceCheck.notes("Kept at stop."),
                              "A failure while stopping must keep the take, got \(stopped.review?.spokenText ?? "nil")")
        stopped.teardown()

        let refused = try VoiceRig(takes: [(spoken, 1_000)])
        defer { refused.finish() }
        refused.microphone.refuseOpens()
        let empty = refused.app(voice: true)
        let emptyDock = empty.attachVoiceFixture(try refused.session())
        try await VoiceCheck.waitUntil("the dock names the refusal") { emptyDock.noticeText?.hasPrefix("Voice recording failed:") == true }
        try VoiceCheck.expect(emptyDock.noticeText == "Voice recording failed: the scripted microphone refused to open",
                              "A refused input must say so, got \(emptyDock.noticeText ?? "nil")")
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(empty.voice?.isPending == false, "A refusal before the start returned left the take pending")
        try VoiceCheck.expect(refused.microphone.attempts == 1, "A refused input must not reopen on its own")
        empty.handle(.pause)
        empty.handle(.pause)
        try await VoiceCheck.waitUntil("resuming tries the input again") { refused.microphone.attempts == 2 }
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(refused.microphone.attempts == 2 && empty.voice?.isPending == false,
                              "Resuming must try a refused input once")
        _ = empty.key(try VoiceCheck.enter())
        try VoiceCheck.expect(empty.landing == nil && empty.landingJob == nil && emptyDock.noticeText == "No speech heard"
                              && refused.pasteboard.pasteboardItems?.isEmpty != false,
                              "Finishing with nothing heard must say so and copy nothing, got \(emptyDock.noticeText ?? "nil")")
        empty.teardown()
    }

    static func checkTakeLimit() async throws {
        let spoken = speech(1.5, frequency: 0.1)
        let rig = try VoiceRig(takes: [(spoken, 1_000)], replies: [.text("Before the limit."), .text("After the limit.")])
        defer { rig.finish() }
        rig.maxTakeSeconds = 1
        let app = rig.app(voice: true)
        let session = try rig.session()
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        for _ in 0..<30 {
            app.handle(.pause)
            app.handle(.pause)
            try await Task.sleep(for: .milliseconds(50))
        }
        try VoiceCheck.expect(dock.noticeText == nil && rig.microphone.opened == 1,
                              "A long take must go on without a notice or a closed microphone, got \(dock.noticeText ?? "nil"), opened \(rig.microphone.opened)")
        await app.openReview()
        try await VoiceCheck.waitUntil("both parts settle") { app.voice?.isPending == false && rig.script.received.count == 2 }
        try VoiceCheck.expect(app.voice?.takes.flatMap(\.samples) == spoken, "The parts must hold the whole take")
        try VoiceCheck.expect(app.review?.spokenText == VoiceCheck.notes("Before the limit. After the limit."),
                              "Both parts must reach the notes, got \(app.review?.spokenText ?? "nil")")
        app.teardown()
    }

    static func checkVoiceOnlyCopy() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000), (speech(0.5, frequency: 0.2), 2_000),
                                       (speech(0.5, frequency: 0.3), 3_000)],
                               replies: [.text(""), .text(""), .failure("Server unavailable."), .text("Retried.")])
        defer { rig.finish() }
        rig.pasteboard.clearContents()
        rig.pasteboard.setString("earlier clipboard", forType: .string)
        let app = rig.app(voice: true)
        let session = try rig.session()
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("a blank copy says so in the pill") { app.pendingCopy == nil && app.resultNotice?.text == "No speech heard" }
        try VoiceCheck.expect(rig.microphone.opened == 1 && app.resultNotice?.actionTitles == ["Back to capture"],
                              "Voice must stay off while the capture is off the screen, got \(rig.microphone.opened) takes")
        try VoiceCheck.button("Back to capture", in: try JourneyCheck.unwrap(app.resultNotice)).performClick(nil)
        try await VoiceCheck.waitUntil("a blank copy returns to recording") { rig.microphone.opened == 2 }
        try VoiceCheck.expect(session.phase == .recording && app.review == nil && dock.noticeText == "No speech heard"
                              && rig.microphone.isOpen,
                              "A blank copy must return to recording and say so, got notice \(dock.noticeText ?? "nil")")
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == "earlier clipboard" && !VoiceCheck.shows("Copied", in: app.dock.contentView),
                              "A blank copy must leave the clipboard alone and not say Copied")
        app.handle(.pause)
        rig.microphone.disconnect()
        try await VoiceCheck.waitUntil("a failure settles while paused") { app.voice?.isPending == false && app.voice?.failure != nil }
        try VoiceCheck.expect(try VoiceCheck.button("Finish", in: dock.view).isEnabled,
                              "Finish must stay available for a failure settled while paused")
        _ = app.key(try VoiceCheck.enter())
        try VoiceCheck.expect(app.landing == nil && app.landingJob == nil && dock.noticeText == "No speech heard"
                              && VoiceCheck.copiedText(rig) == "earlier clipboard",
                              "A finish with nothing heard must keep the clipboard, got \(dock.noticeText ?? "nil")")
        app.handle(.pause)
        try await VoiceCheck.waitUntil("resuming opens a new take") { rig.microphone.opened == 3 }
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the failure shows above the toolbar") { app.finishFailed && app.pendingCopy == nil }
        try VoiceCheck.expect(dock.noticeText == "Transcription failed. Server unavailable. The audio is kept."
                              && dock.noticeActions == ["Transcribe again", "Copy without voice"],
                              "A failed voice-only finish must name the reason, got \(dock.noticeText ?? "nil")")
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == "earlier clipboard" && app.landing == nil,
                              "A failed voice-only finish must leave the clipboard alone")
        try VoiceCheck.button("Transcribe again", in: dock.view).performClick(nil)
        try await VoiceCheck.waitUntil("Transcribe again lands") { app.landing != nil && app.landingJob == nil }
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == VoiceCheck.notes("Retried."), "Transcribe again must copy the notes")
        app.teardown()
    }

    static func checkCancelWithFailure() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("")])
        defer { rig.finish() }
        let app = rig.app(voice: true)
        let session = try rig.session()
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        app.handle(.pause)
        rig.microphone.disconnect()
        try await VoiceCheck.waitUntil("a failure settles while paused") { app.voice?.isPending == false && app.voice?.failure != nil }
        try VoiceCheck.button("Cancel", in: dock.view).performClick(nil)
        try VoiceCheck.expect(app.session === session && dock.noticeText == "Discard the voice take?"
                              && dock.noticeActions == ["Keep", "Discard"],
                              "Cancel with a kept take must ask first, got \(dock.noticeText ?? "nil")")
        app.teardown()

        let waiting = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000), (speech(0.5, frequency: 0.2), 2_000)],
                                   replies: [.failure("Server unavailable."), .text("Held note.")])
        defer { waiting.finish() }
        let copying = waiting.app(voice: true)
        let held = try waiting.session()
        let heldDock = copying.attachVoiceFixture(held)
        try await VoiceCheck.mark(held)
        try await VoiceCheck.waitUntil("the microphone opens") { waiting.microphone.isOpen }
        await copying.openReview()
        try await VoiceCheck.waitUntil("the first take fails") { copying.voice?.isPending == false && copying.voice?.failure != nil }
        copying.resume()
        try await VoiceCheck.waitUntil("resuming opens a new take") { waiting.microphone.opened == 2 }
        waiting.script.hold()
        _ = copying.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("copy sends the second take") { waiting.script.received.count == 2 }
        try VoiceCheck.expect(copying.pendingCopy != nil && heldDock.waiting == "Transcribing…",
                              "Copy must wait for the second take")
        try VoiceCheck.button("Cancel", in: heldDock.view).performClick(nil)
        try VoiceCheck.expect(copying.pendingCopy != nil && !copying.askingDiscard, "Cancel must not interrupt a finish in progress")
        waiting.script.release()
        try await VoiceCheck.waitUntil("the held take settles") { copying.voice?.isPending == false && copying.pendingCopy == nil }
        try VoiceCheck.expect(waiting.pasteboard.pasteboardItems?.isEmpty != false && copying.finishFailed && copying.landing == nil,
                              "A finish with a failed take must stop at the failure and never reach the pasteboard")
        copying.teardown()
    }

    static func checkKeyChanges() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)],
                               replies: [.failure("Incorrect API key provided: \(fixtureKey)."),
                                         .failure("Incorrect API key provided: sk-second-key."), .text("Third time.")])
        defer { rig.finish() }
        let app = rig.app(voice: true)
        let session = try rig.session()
        try await VoiceCheck.mark(session)
        _ = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the rejected take stops the finish") { app.finishFailed && app.voice?.isPending == false }
        await app.openReview()
        guard let review = app.review else { throw VoiceFailure(message: "Review must open") }
        rig.keys.key = "sk-second-key"
        try VoiceCheck.button("Retry", in: review.view).performClick(nil)
        try await VoiceCheck.waitUntil("Retry with the replaced key finishes") { app.voice?.isPending == false && rig.script.received.count == 2 }
        try VoiceCheck.expect(rig.usedKeys == [fixtureKey, "sk-second-key"], "Retry must use the key saved now, used \(rig.usedKeys)")
        try VoiceCheck.expect(rig.script.received[1] == rig.script.received[0], "Retry must resend the same audio")
        try VoiceCheck.expect(review.voiceStatusText == "Transcription failed: Incorrect API key provided: [key].",
                              "A failure must hide the key that attempt used, got \(review.voiceStatusText ?? "nil")")
        rig.keys.key = nil
        try VoiceCheck.button("Retry", in: review.view).performClick(nil)
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(rig.transcribers == 2 && rig.script.received.count == 2, "Nothing may be sent after the key was removed")
        try VoiceCheck.expect(review.voiceStatusText == "Transcription failed: no OpenAI key is saved."
                              && (try VoiceCheck.button("Retry", in: review.view)).isHidden == false,
                              "A removed key must keep the audio for Retry, got \(review.voiceStatusText ?? "nil")")
        rig.keys.key = "sk-third-key"
        try VoiceCheck.button("Retry", in: review.view).performClick(nil)
        try await VoiceCheck.waitUntil("Retry with a new key finishes") { app.voice?.isPending == false && rig.script.received.count == 3 }
        try VoiceCheck.expect(rig.usedKeys.last == "sk-third-key" && rig.script.received[2] == rig.script.received[0]
                              && review.spokenText == VoiceCheck.notes("Third time."), "Retry after saving a key must succeed")
        app.teardown()
    }

    static func checkRemoveWins() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        rig.holdingVerification = true
        try await SettingsCheck.typeKey("sk-new-key", for: .openai, in: app)
        let pending = app.keys.verifications[.openai]
        try VoiceCheck.expect(pending != nil && app.keys.state(.openai) == .verifying, "Save must start verifying the key")
        app.keys.remove(.openai)
        rig.releaseVerification()
        await pending?.value
        try VoiceCheck.expect(rig.keys.key == nil && !app.wantsVoice,
                              "A verification that finished after Remove wrote the key back")
        rig.holdingVerification = true
        try await SettingsCheck.typeKey("sk-new-key", for: .openai, in: app)
        let abandoned = app.keys.verifications[.openai]
        app.settings?.window.close()
        rig.releaseVerification()
        await abandoned?.value
        try VoiceCheck.expect(rig.keys.key == nil, "A verification that finished after Settings closed wrote the key")
    }

    static func checkUploadEncoding() async throws {
        let bodies = Mutex<[Data]>([])
        let engine = Provider.openai.transcriber(model: "gpt-transcribe", apiKey: fixtureKey) { request, _ in
            bodies.withLock { $0.append(request.httpBody ?? Data()) }
            return Data(#"{"text":"Ten seconds."}"#.utf8)
        }
        var text = ""
        for try await result in engine.transcribe(.samples(speech(10, frequency: 0.1), sampleRate: VoiceAudio.sampleRate))
        where result.state == .final {
            text = result.text
        }
        let sent = bodies.withLock { $0 }
        try VoiceCheck.expect(text == "Ten seconds." && sent.count == 1, "The upload must return the scripted text")
        let body = sent[0]
        try VoiceCheck.expect(body.range(of: Data("RIFF".utf8)) != nil && body.range(of: Data("WAVE".utf8)) != nil
                              && body.range(of: Data("ftyp".utf8)) == nil,
                              "A ten-second upload must be in-memory WAV, not a compressed file")
        for provider in Provider.allCases {
            for model in provider.voiceModels {
                let live = VoiceServices.live.makeTranscriber(VoiceChoice(provider: provider, model: model.id), fixtureKey)
                let engine = (live as? TimedTranscriber)?.engine
                let compress = engine.flatMap { Mirror(reflecting: $0).children.first { $0.label == "compress" }?.value as? Bool }
                try VoiceCheck.expect(compress == false, "The \(provider.name) transcriber must not compress uploads")
            }
        }
    }

    static func checkLineBreaks() async throws {
        guard let take = SpokenTake(text: "first\nsecond\r\nthird \n", words: nil, timing: TakeTiming()) else {
            throw VoiceFailure(message: "A spoken take with words must be kept")
        }
        let copied = SpokenNotes.compose(instructions: "Typed one\nTyped two", takes: [take], shots: [])
        try VoiceCheck.expect(copied == "Typed one\nTyped two\n\n" + VoiceCheck.notes("first second third"),
                              "Line breaks inside a spoken take must become spaces, got \(copied)")
    }

    static func checkReviewHeight() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let session = try rig.session()
        try await VoiceCheck.mark(session)
        try session.review()
        let review = ReviewDock(session: session, resume: {}, discard: {}, captureClean: {}, copyCapture: {}, retryVoice: {})
        review.setVoice(notes: VoiceCheck.notes("Short."), transcribing: false, failure: nil, retry: false)
        let short = review.view.fittingSize.height
        let long = VoiceCheck.notes((1...200).map { "Line \($0) of a long spoken note that keeps going" }.joined(separator: "\n"))
        review.setVoice(notes: long, transcribing: false, failure: nil, retry: false)
        let tall = review.view.fittingSize.height
        try VoiceCheck.expect(tall == short, "Long spoken notes must scroll inside review, height \(short) became \(tall)")
        try VoiceCheck.expect(review.spokenText == long, "Review must hold every spoken line")
        for reason in ["Transcription failed: the network connection was lost.",
                       "Transformation 1 failed: OpenAI returned HTTP 401: Incorrect API key provided for this request."] {
            let fresh = ReviewDock(session: session, resume: {}, discard: {}, captureClean: {}, copyCapture: {}, retryVoice: {})
            fresh.setVoice(notes: VoiceCheck.notes("Short."), transcribing: false, failure: reason, retry: true)
            let host = DockFixtureBackdrop(frame: CGRect(x: 0, y: 0, width: 1120, height: 650))
            let fit = fresh.view.fittingSize
            fresh.view.frame = CGRect(x: round(560 - fit.width / 2), y: 26, width: fit.width, height: fit.height)
            host.addSubview(fresh.view)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw VoiceFailure(message: "Offscreen AppKit rendering could not create a bitmap")
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let status = VoiceCheck.subviews(of: fresh.view).compactMap { $0 as? NSTextField }.first { $0.stringValue == reason }
            let width = status?.frame.width ?? 0
            let needed = NSAttributedString(string: reason, attributes: [.font: NSFont.systemFont(ofSize: 13)])
                .boundingRect(with: NSSize(width: max(width - 4, 1), height: .greatestFiniteMagnitude),
                              options: .usesLineFragmentOrigin).height
            try VoiceCheck.expect(width >= 180 && (status?.frame.height ?? 0) >= needed - 1,
                                  "Review must show the whole failure reason, got \(status.map { "\($0.frame)" } ?? "no label")")
        }
    }
}
