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
        held.showReview()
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
        fast.showReview()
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
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("Copy opens review") { app.review != nil }
        guard let review = app.review else { throw VoiceFailure(message: "Review must open") }
        try VoiceCheck.expect(review.voiceStatusText == "Voice recording failed: the scripted microphone disconnected"
                              && (try VoiceCheck.button("Retry", in: review.view)).isHidden,
                              "Review must keep the capture failure without a Retry that resends nothing, got \(review.voiceStatusText ?? "nil")")
        try VoiceCheck.expect(review.spokenText == "Spoken notes:\nKept note.", "Review must show the kept words")
        app.teardown()

        let stopping = try VoiceRig(takes: [(spoken, 1_000)], replies: [.text("Kept at stop.")])
        defer { stopping.finish() }
        stopping.microphone.failOnStop()
        let stopped = stopping.app(voice: true)
        _ = stopped.attachVoiceFixture(try stopping.session())
        try await VoiceCheck.waitUntil("the microphone opens") { stopping.microphone.isOpen }
        stopped.showReview()
        try await VoiceCheck.waitUntil("the take settles") { stopped.voice?.isPending == false && !stopping.script.received.isEmpty }
        try VoiceCheck.expect(stopped.review?.spokenText == "Spoken notes:\nKept at stop.",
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
        guard let emptyReview = empty.review else { throw VoiceFailure(message: "Copy with a refused input must open review") }
        try VoiceCheck.expect(emptyReview.voiceStatusText == "Voice recording failed: the scripted microphone refused to open"
                              && (try VoiceCheck.button("Retry", in: emptyReview.view)).isHidden,
                              "A capture failure without audio must show its message without Retry")
        empty.teardown()
    }

    static func checkTakeLimit() async throws {
        let first = speech(0.5, frequency: 0.1)
        let second = speech(0.5, frequency: 0.2)
        let rig = try VoiceRig(takes: [(first, 1_000), (second, 9_000_000_000)],
                               replies: [.text("Before the limit."), .text("After the limit.")])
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
        try await VoiceCheck.waitUntil("the limit opens a new take") { rig.microphone.opened == 2 }
        try VoiceCheck.expect(dock.noticeText == "Voice take reached the 1-second limit. Recording continues in a new take.",
                              "The dock must name the take limit, got \(dock.noticeText ?? "nil")")
        app.showReview()
        try await VoiceCheck.waitUntil("both takes settle") { app.voice?.isPending == false && rig.script.received.count == 2 }
        let received = rig.script.received
        try VoiceCheck.expect(Array(received[0].prefix(first.count)) == first && Array(received[1].prefix(second.count)) == second,
                              "Each take must be collected in full before the next one starts")
        try VoiceCheck.expect(app.review?.spokenText == "Spoken notes:\nBefore the limit. After the limit.",
                              "Both takes must reach the notes, got \(app.review?.spokenText ?? "nil")")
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
        try await VoiceCheck.waitUntil("a blank copy returns to recording") { app.pendingCopy == nil && rig.microphone.opened == 2 }
        try VoiceCheck.expect(session.phase == .recording && app.review == nil && dock.noticeText == "No speech heard"
                              && rig.microphone.isOpen,
                              "A blank copy must return to recording and say so, got notice \(dock.noticeText ?? "nil")")
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == "earlier clipboard" && !VoiceCheck.shows("Copied", in: app.dock.contentView),
                              "A blank copy must leave the clipboard alone and not say Copied")
        app.handle(.pause)
        rig.microphone.disconnect()
        try await VoiceCheck.waitUntil("a failure settles while paused") { app.voice?.isPending == false && app.voice?.failure != nil }
        try VoiceCheck.expect(try VoiceCheck.button("Copy capture", in: dock.view).isEnabled,
                              "Copy must stay available for a failure settled while paused")
        _ = app.key(try VoiceCheck.enter())
        guard let failed = app.review, session.phase == .review else {
            throw VoiceFailure(message: "Copy with a settled failure must open review")
        }
        try VoiceCheck.expect(failed.voiceStatusText == "Voice recording failed: the scripted microphone disconnected"
                              && VoiceCheck.copiedText(rig) == "earlier clipboard" && !VoiceCheck.shows("Copied", in: failed.view),
                              "Review must show the capture failure without copying, got \(failed.voiceStatusText ?? "nil")")
        app.resume()
        try await VoiceCheck.waitUntil("resuming opens a new take") { rig.microphone.opened == 3 }
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("a failed voice-only copy opens review") { app.review != nil && session.phase == .review }
        guard let review = app.review else { throw VoiceFailure(message: "Review must open") }
        try VoiceCheck.expect(review.voiceStatusText == "Transcription failed: Server unavailable."
                              && (try VoiceCheck.button("Retry", in: review.view)).isHidden == false,
                              "Review must show the failure with Retry, got \(review.voiceStatusText ?? "nil")")
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == "earlier clipboard" && !VoiceCheck.shows("Copied", in: review.view),
                              "A failed voice-only copy must leave the clipboard alone and not say Copied")
        try VoiceCheck.button("Retry", in: review.view).performClick(nil)
        try await VoiceCheck.waitUntil("Retry finishes") { app.voice?.isPending == false }
        try VoiceCheck.expect(review.spokenText == "Spoken notes:\nRetried.", "Retry must show the notes")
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
        guard let review = app.review, app.session === session, session.phase == .review else {
            throw VoiceFailure(message: "Cancel with a failed take closed the capture instead of opening review")
        }
        try VoiceCheck.expect(review.voiceStatusText == "Voice recording failed: the scripted microphone disconnected",
                              "Review after Cancel must name the failure, got \(review.voiceStatusText ?? "nil")")
        app.teardown()

        let waiting = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000), (speech(0.5, frequency: 0.2), 2_000)],
                                   replies: [.failure("Server unavailable."), .text("Held note.")])
        defer { waiting.finish() }
        let copying = waiting.app(voice: true)
        let held = try waiting.session()
        let heldDock = copying.attachVoiceFixture(held)
        try await VoiceCheck.mark(held)
        try await VoiceCheck.waitUntil("the microphone opens") { waiting.microphone.isOpen }
        copying.showReview()
        try await VoiceCheck.waitUntil("the first take fails") { copying.voice?.isPending == false && copying.voice?.failure != nil }
        copying.resume()
        try await VoiceCheck.waitUntil("resuming opens a new take") { waiting.microphone.opened == 2 }
        waiting.script.hold()
        _ = copying.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("copy sends the second take") { waiting.script.received.count == 2 }
        try VoiceCheck.expect(copying.pendingCopy != nil && heldDock.noticeText == "Transcribing…",
                              "Copy must wait for the second take")
        try VoiceCheck.button("Cancel", in: heldDock.view).performClick(nil)
        try VoiceCheck.expect(copying.pendingCopy == nil && copying.review != nil && held.phase == .review,
                              "Cancel while a copy waits with a failed take must stop the copy and open review")
        waiting.script.release()
        try await VoiceCheck.waitUntil("the held take settles") { copying.voice?.isPending == false }
        try VoiceCheck.expect(waiting.pasteboard.pasteboardItems?.isEmpty != false && held.phase == .review,
                              "A copy cancelled while waiting must never reach the pasteboard")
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
        try await VoiceCheck.waitUntil("the rejected take opens review") { app.review != nil && app.voice?.isPending == false }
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
                              && review.spokenText == "Spoken notes:\nThird time.", "Retry after saving a key must succeed")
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
                let compress = Mirror(reflecting: live).children.first { $0.label == "compress" }?.value as? Bool
                try VoiceCheck.expect(compress == false, "The \(provider.name) transcriber must not compress uploads")
            }
        }
    }

    static func checkLineBreaks() async throws {
        guard let take = SpokenTake(text: "first\nsecond\r\nthird \n", words: nil, timing: TakeTiming()) else {
            throw VoiceFailure(message: "A spoken take with words must be kept")
        }
        let copied = SpokenNotes.compose(instructions: "Typed one\nTyped two", takes: [take], shots: [])
        try VoiceCheck.expect(copied == "Typed one\nTyped two\n\nSpoken notes:\nfirst second third",
                              "Line breaks inside a spoken take must become spaces, got \(copied)")
    }

    static func checkReviewHeight() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let session = try rig.session()
        try await VoiceCheck.mark(session)
        try session.review()
        let review = ReviewDock(session: session, video: false, resume: {}, discard: {}, captureClean: {},
                                saveVideo: {}, copyCapture: {}, retryVoice: {})
        review.setVoice(notes: "Spoken notes:\nShort.", transcribing: false, failure: nil, retry: false)
        let short = review.view.fittingSize.height
        let long = "Spoken notes:\n" + (1...200).map { "Line \($0) of a long spoken note that keeps going" }.joined(separator: "\n")
        review.setVoice(notes: long, transcribing: false, failure: nil, retry: false)
        let tall = review.view.fittingSize.height
        try VoiceCheck.expect(tall == short, "Long spoken notes must scroll inside review, height \(short) became \(tall)")
        try VoiceCheck.expect(review.spokenText == long, "Review must hold every spoken line")
        for reason in ["Transcription failed: the network connection was lost.",
                       "Transformation 1 failed: OpenAI returned HTTP 401: Incorrect API key provided for this request."] {
            let fresh = ReviewDock(session: session, video: false, resume: {}, discard: {}, captureClean: {},
                                   saveVideo: {}, copyCapture: {}, retryVoice: {})
            fresh.setVoice(notes: "Spoken notes:\nShort.", transcribing: false, failure: reason, retry: true)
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
            let needed = reason.size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
            try VoiceCheck.expect((status?.frame.width ?? 0) >= min(needed, 340) - 1
                                  && (status?.frame.height ?? 0) >= (needed > 340 ? 32 : 15),
                                  "Review must show the whole failure reason, got \(status.map { "\($0.frame)" } ?? "no label")")
        }
    }
}
