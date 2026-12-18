@testable import AgentAnnotateKit
import AppKit
import Synchronization
import VikyEngineCore

extension AnnotateApp {
    static func checkActionCutoff() async throws {
        let first = speech(0.5, frequency: 0.1)
        let loud = [Float](repeating: 0.9, count: 16_000)
        let copying = try VoiceRig(takes: [(first, 1_000)], replies: [.text("Before Copy.")])
        defer { copying.finish() }
        let app = copying.app(voice: true)
        let session = try copying.session()
        _ = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("the microphone opens") { copying.microphone.isOpen }
        try await drawHeld(session, rig: copying)
        _ = app.key(try VoiceCheck.enter())
        copying.microphone.speak(loud)
        copying.releaseShots()
        try await VoiceCheck.waitUntil("the copy finishes") { app.session == nil && app.pendingCopy == nil }
        let copied = copying.script.received
        try VoiceCheck.expect(copied.count == 1 && Array(copied[0].prefix(first.count)) == first
                              && copied.joined().allSatisfy { abs($0) < 0.6 },
                              "Audio spoken after Return reached the take while the screenshot was pending")
        try VoiceCheck.expect(VoiceCheck.copiedText(copying) == "Spoken notes:\nBefore Copy.",
                              "Copy after the held screenshot produced \(VoiceCheck.copiedText(copying) ?? "nil")")

        let reviewing = try VoiceRig(takes: [(first, 1_000)], replies: [.text("Before Review.")])
        defer { reviewing.finish() }
        let reviewer = reviewing.app(voice: true)
        let reviewed = try reviewing.session()
        _ = reviewer.attachVoiceFixture(reviewed)
        try await VoiceCheck.waitUntil("the microphone opens") { reviewing.microphone.isOpen }
        try await drawHeld(reviewed, rig: reviewing)
        _ = reviewer.key(try VoiceCheck.escape())
        reviewing.microphone.speak(loud)
        reviewing.releaseShots()
        try await VoiceCheck.waitUntil("review opens and the take settles") {
            reviewer.review != nil && reviewer.voice?.isPending == false && !reviewing.script.received.isEmpty
        }
        try VoiceCheck.expect(reviewing.script.received.joined().allSatisfy { abs($0) < 0.6 },
                              "Audio spoken after Review reached the take while the screenshot was pending")
        reviewer.teardown()

        let later = speech(0.5, frequency: 0.2)
        let abandoning = try VoiceRig(takes: [(first, 1_000)], replies: [.text("Kept going.")])
        defer { abandoning.finish() }
        let abandoned = abandoning.app(voice: true)
        let interrupted = try abandoning.session()
        _ = abandoned.attachVoiceFixture(interrupted)
        try await VoiceCheck.waitUntil("the microphone opens") { abandoning.microphone.isOpen }
        try await drawHeld(interrupted, rig: abandoning)
        _ = abandoned.key(try VoiceCheck.enter())
        abandoning.microphone.speak(loud)
        interrupted.releasePointer()
        abandoning.releaseShots()
        try VoiceCheck.expect(interrupted.phase == .recording && abandoned.pendingCopy == nil,
                              "An interrupted gesture must abandon the copy")
        abandoning.microphone.speak(later)
        abandoned.showReview()
        try await VoiceCheck.waitUntil("review sends the take") {
            abandoned.voice?.isPending == false && !abandoning.script.received.isEmpty
        }
        let kept = abandoning.script.received[0]
        try VoiceCheck.expect(kept.allSatisfy { abs($0) < 0.6 } && Array(kept.suffix(later.count)) == later,
                              "An abandoned copy must reopen the take for speech that follows it")
        abandoned.teardown()
    }

    private static func drawHeld(_ session: CaptureSession, rig: VoiceRig) async throws {
        rig.holdingShots = true
        session.arm(.pen, at: session.frame)
        session.begin(at: CGPoint(x: 10, y: 10))
        session.end(at: CGPoint(x: 15, y: 15))
        try VoiceCheck.expect(session.savingMark, "The screenshot must still be pending")
    }

    static func checkEndedBeforeClick() async throws {
        let spoken = speech(0.5, frequency: 0.1)
        let rig = try VoiceRig(takes: [(spoken, 1_000_000_000)], replies: [.text("Said before the click.")])
        defer { rig.finish() }
        rig.microphone.holdOpen()
        rig.microphone.failAfterOpen()
        rig.microphone.holdStop()
        let app = rig.app(voice: true)
        let dock = app.attachVoiceFixture(try rig.session())
        try await VoiceCheck.waitUntil("the start is opening the microphone") { rig.microphone.attempts == 1 }
        rig.microphone.releaseOpen()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while rig.microphone.stopRequests == 0 {
            guard ContinuousClock.now < deadline else { throw VoiceFailure(message: "The microphone never failed") }
            usleep(200)
        }
        app.handle(.pause)
        try await VoiceCheck.quiet()
        rig.microphone.releaseStop()
        try await VoiceCheck.waitUntil("the failure and the audio arrive") {
            dock.noticeText?.hasPrefix("Voice recording failed:") == true && !rig.script.received.isEmpty
        }
        try VoiceCheck.expect(dock.noticeText == "Voice recording failed: the scripted microphone disconnected"
                              && dock.noticeKind == .alert,
                              "An input that ended before Pause must keep its failure, got \(dock.noticeText ?? "nil")")
        try VoiceCheck.expect(Array(rig.script.received[0].prefix(spoken.count)) == spoken,
                              "Audio captured before Pause by an input that already ended must be sent")
        app.teardown()
    }

    static func checkKeyChangeStopsSends() async throws {
        let removed = try keyChangeRig()
        defer { removed.rig.finish() }
        try await VoiceCheck.waitUntil("the microphone opens") { removed.rig.microphone.isOpen }
        removed.app.showReview()
        try await VoiceCheck.waitUntil("the first send is refused") { removed.sends.count == 1 }
        removed.rig.keys.stored[.groq] = "gsk_other-key"
        let removedPage = try SettingsCheck.providers(removed.app)
        try SettingsCheck.press("Remove OpenAI", in: removedPage.view)
        try await Task.sleep(for: .seconds(7))
        try VoiceCheck.expect(removed.sends.count == 1 && !removed.sends.headers.contains { $0.contains("gsk_other-key") }
                              && !removed.rig.choices.contains { $0.provider != .openai },
                              "Audio must never go to another provider after the chosen one's key was removed")
        try VoiceCheck.expect(removed.app.review?.voiceStatusText == "Transcription failed: no OpenAI key is saved."
                              && (try VoiceCheck.button("Retry", in: removed.app.review?.view ?? NSView())).isHidden == false,
                              "A removed key must keep the audio for Retry, got \(removed.app.review?.voiceStatusText ?? "nil")")
        try await SettingsCheck.saveKey("sk-added-key", for: .openai, in: removed.app)
        try VoiceCheck.expect(removed.sends.count == 1, "Adding a key must not send a failed take before Retry")
        try VoiceCheck.button("Retry", in: removed.app.review?.view ?? NSView()).performClick(nil)
        try await VoiceCheck.waitUntil("the retried take sends", seconds: 3) { removed.sends.count == 2 }
        try await VoiceCheck.waitUntil("the retried result arrives") { removed.app.voice?.isPending == false }
        try VoiceCheck.expect(removed.sends.headers[1].contains("sk-added-key")
                              && removed.app.review?.spokenText == "Spoken notes:\nSent with the new key.",
                              "Retry after adding the key must send with it and produce the notes")
        removed.app.settings?.window.close()
        removed.app.teardown()

        let replaced = try keyChangeRig()
        defer { replaced.rig.finish() }
        try await VoiceCheck.waitUntil("the microphone opens") { replaced.rig.microphone.isOpen }
        replaced.app.showReview()
        try await VoiceCheck.waitUntil("the first send is refused") { replaced.sends.count == 1 }
        replaced.rig.keys.stored[.openai] = "sk-replaced-key"
        replaced.app.providerKeyChanged(.openai)
        try await VoiceCheck.waitUntil("the restarted attempt sends", seconds: 3) { replaced.sends.count == 2 }
        let sent = replaced.sends.headers
        try VoiceCheck.expect(sent[0].contains(fixtureKey) && sent[1].contains("sk-replaced-key") && !sent[1].contains(fixtureKey),
                              "The send after a key change must carry the new key, sent \(sent.count) requests")
        try await VoiceCheck.waitUntil("the new key's result arrives") { replaced.app.voice?.isPending == false }
        try VoiceCheck.expect(replaced.app.review?.spokenText == "Spoken notes:\nSent with the new key.",
                              "The restarted attempt must produce the notes")
        replaced.app.teardown()
    }

    private static func keyChangeRig() throws -> (rig: VoiceRig, app: AnnotateApp, sends: SentRequests) {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)])
        let sends = SentRequests()
        rig.transcriber = { key in
            Provider.openai.transcriber(model: "gpt-transcribe", apiKey: key) { request, _ in
                let count = sends.record(request.value(forHTTPHeaderField: "Authorization") ?? "")
                if count == 1 {
                    throw EngineFailure(module: .stt, kind: .recoverable, code: "http-429",
                                        message: "rate limited — try again shortly", retryable: true)
                }
                return Data(#"{"text":"Sent with the new key."}"#.utf8)
            }
        }
        let app = rig.app(voice: true)
        let session = try rig.session()
        _ = app.attachVoiceFixture(session)
        return (rig, app, sends)
    }

    static func checkShortAndQuietTakes() async throws {
        let short = speech(0.2, frequency: 0.1)
        let quiet = speech(0.5, frequency: 0.1).map { $0 * 0.002 }
        let tiny = speech(0.05, frequency: 0.1)
        let rig = try VoiceRig(takes: [(short, 1_000), (quiet, 2_000_000_000), ([], 3_000_000_000),
                                       (tiny, 4_000_000_000), (quiet, 5_000_000_000)],
                               replies: [.text("Yes."), .text("Quiet."), .text("Rollover.")])
        defer { rig.finish() }
        rig.maxTakeSeconds = 1
        let app = rig.app(voice: true)
        let session = try rig.session()
        let dock = app.attachVoiceFixture(session)
        let cases = [(1, "A 0.2 s take under the engine's 0.3 s minimum must be sent"),
                     (2, "A take under the engine's -45 dBFS floor must be sent"),
                     (2, "An empty take must send nothing"),
                     (2, "A take under 0.1 s must send nothing: OpenAI refuses it with \"Minimum audio length is 0.1 seconds\"")]
        for (index, (sent, message)) in cases.enumerated() {
            try await VoiceCheck.waitUntil("take \(index + 1) opens") { rig.microphone.opened == index + 1 }
            app.showReview()
            try await VoiceCheck.waitUntil("take \(index + 1) settles") { app.voice?.isPending == false }
            try await VoiceCheck.quiet()
            try VoiceCheck.expect(rig.script.received.count == sent, message)
            app.resume()
        }
        try await VoiceCheck.waitUntil("a quiet take ends at the limit and is sent") {
            rig.microphone.opened == 6 && rig.script.received.count == 3
        }
        try VoiceCheck.expect(dock.noticeText == "Voice take reached the 1-second limit. Recording continues in a new take."
                              && dock.noticeKind == .info,
                              "A quiet take at the limit must name the limit, got \(dock.noticeText ?? "nil")")
        let received = rig.script.received
        try VoiceCheck.expect(Array(received[0].prefix(short.count)) == short && Array(received[1].prefix(quiet.count)) == quiet
                              && Array(received[2].prefix(quiet.count)) == quiet, "Short and quiet takes must send their own audio")
        app.showReview()
        try await VoiceCheck.waitUntil("review settles") { app.voice?.isPending == false }
        try VoiceCheck.expect(app.review?.spokenText == "Spoken notes:\nYes. Quiet. Rollover.",
                              "Short and quiet takes must reach the notes, got \(app.review?.spokenText ?? "nil")")
        app.teardown()
    }
}

final class SentRequests: Sendable {
    private let state = Mutex<[String]>([])

    var headers: [String] { state.withLock { $0 } }
    var count: Int { state.withLock { $0.count } }

    func record(_ header: String) -> Int {
        state.withLock { sent in
            sent.append(header)
            return sent.count
        }
    }
}
