@testable import AgentAnnotateKit
import AppKit
import Carbon.HIToolbox
import VikyEngineCore

extension AnnotateApp {
    static func checkJourney() async throws {
        var failures: [String] = []
        let checks: [(String, @MainActor () async throws -> Void)] = [
            ("paste back", JourneyCheck.pasteBack), ("clipboard failure", JourneyCheck.clipboardFailure),
            ("slow save", JourneyCheck.slowSave), ("quit", JourneyCheck.quit),
            ("window closed", JourneyCheck.windowClosed), ("display unplugged", JourneyCheck.displayUnplugged),
            ("provider errors", JourneyCheck.providerErrors), ("finish errors", JourneyCheck.finishErrors),
            ("refused key", JourneyCheck.refusedKey), ("toolbar", JourneyCheck.toolbar),
            ("level meter", JourneyCheck.levelMeter), ("picker keys", JourneyCheck.pickerKeys),
        ] + JourneyCheck.quitChecks + JourneyCheck.focusChecks + JourneyCheck.videoChecks
        for (name, check) in checks {
            do { try await check() } catch { failures.append("\(name): \(error.localizedDescription)") }
        }
        if !failures.isEmpty { throw VoiceFailure(message: failures.joined(separator: "\n")) }
        print("Paste back, clipboard failure, slow History save, quit, window closed, display unplugged, provider errors, refused key, toolbar, level meter, picker keys, quitting, focus, permission and video timeline passed")
    }
}

@MainActor
enum JourneyCheck {
    static func recording(_ rig: VoiceRig, voice: Bool = false) async throws -> (AnnotateApp, CaptureSession, RecordingDock) {
        let app = rig.app(voice: voice)
        let session = try rig.session()
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.mark(session)
        return (app, session, dock)
    }

    static func finish(_ app: AnnotateApp) async throws {
        try VoiceCheck.expect(app.key(try VoiceCheck.enter()), "Return must finish")
        try await VoiceCheck.waitUntil("the result lands") { app.landing != nil && app.landingJob == nil }
    }

    static func notice(_ app: AnnotateApp) -> String { app.resultNotice?.text ?? "nil" }

    static func pasteBack() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        rig.defaults.set(FinishDestination.paste.rawValue, forKey: FinishDestination.defaultsKey)
        let (app, _, _) = try await recording(rig)
        app.pasteTarget = rig.frontmost
        try await finish(app)
        try VoiceCheck.expect(rig.pastes == [PasteTarget(pid: 4242, name: "Notes")] && notice(app) == "Pasted 1 screenshot into Notes"
                              && rig.pasteboard.pasteboardItems?.count == 1,
                              "Paste back must copy, then paste into the app you were in, got \(notice(app))")
        app.teardown()

        rig.pasteOutcome = .notAllowed
        let (denied, _, _) = try await recording(rig)
        denied.pasteTarget = rig.frontmost
        try await finish(denied)
        try VoiceCheck.expect(notice(denied) == "Copied 1 screenshot Paste back needs Accessibility."
                              && denied.resultNotice?.actionTitles.first == "Allow paste back"
                              && rig.pasteboard.pasteboardItems?.count == 1,
                              "Without Accessibility the result must be copied and the notice must say why, got \(notice(denied))")
        try VoiceCheck.button("Allow paste back", in: try unwrap(denied.resultNotice)).performClick(nil)
        try VoiceCheck.expect(rig.opened.last == SystemSettings.accessibility, "Allow paste back must open Accessibility settings")
        denied.teardown()

        rig.pasteOutcome = .gone
        let (gone, _, _) = try await recording(rig)
        gone.pasteTarget = rig.frontmost
        try await finish(gone)
        try VoiceCheck.expect(notice(gone) == "Copied 1 screenshot Notes quit before the paste. The result is on the clipboard.",
                              "A paste target that quit must leave the result on the clipboard, got \(notice(gone))")
        gone.teardown()

        let pastes = rig.pastes.count
        let (linked, _, _) = try await recording(rig)
        linked.pasteTarget = rig.frontmost
        linked.openedByLink = true
        try await finish(linked)
        try VoiceCheck.expect(rig.pastes.count == pastes && notice(linked) == "Copied 1 screenshot",
                              "A capture opened by link must only copy, got \(notice(linked))")
        linked.teardown()
    }

    static func clipboardFailure() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        rig.refusesClipboard = true
        let (app, _, _) = try await recording(rig)
        try await finish(app)
        try VoiceCheck.expect(notice(app) == "Couldn’t write to the clipboard. The session is saved in History."
                              && app.resultNotice?.actionTitles == ["Retry copy", "Review", "History"]
                              && rig.archive.saved.count == 1 && app.landing?.warns == true,
                              "A failed clipboard write must say so with Retry copy, got \(notice(app)) \(app.resultNotice?.actionTitles ?? [])")
        rig.refusesClipboard = false
        try VoiceCheck.button("Retry copy", in: try unwrap(app.resultNotice)).performClick(nil)
        try VoiceCheck.expect(notice(app) == "Copied 1 screenshot" && rig.pasteboard.pasteboardItems?.count == 1,
                              "Retry copy must copy again, got \(notice(app))")
        app.teardown()
    }

    static func slowSave() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        rig.archive.holding = true
        let (app, _, _) = try await recording(rig)
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the result shows while History saves") { app.landing?.saving == true }
        try VoiceCheck.expect(notice(app) == "Copied 1 screenshot" && rig.pasteboard.pasteboardItems?.count == 1
                              && app.resultNotice?.actionTitles == ["Review"],
                              "The clipboard result must land before History saves, got \(notice(app))")
        _ = app.key(try VoiceCheck.escape())
        try VoiceCheck.expect(app.landing != nil && !app.landingIsSafe, "A session must not close while History is saving it")
        try await Task.sleep(for: AnnotateApp.slowSaveNotice + .milliseconds(300))
        try VoiceCheck.expect(notice(app) == "Copied 1 screenshot Saving to History…",
                              "A save over the limit must say Saving to History…, got \(notice(app))")
        rig.archive.release()
        try await VoiceCheck.waitUntil("History saves") { app.landingJob == nil }
        try VoiceCheck.expect(notice(app) == "Copied 1 screenshot" && app.resultNotice?.actionTitles == ["Review", "History"]
                              && rig.archive.saved.count == 1,
                              "A finished save must offer History, got \(notice(app))")
        app.teardown()
    }

    static func quit() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, _) = try await recording(rig)
        var replies: [Bool] = []
        try VoiceCheck.expect(app.decideQuit { replies.append($0) } == .terminateCancel && app.session === session
                              && rig.quitQuestions == ["Annotate is recording. Quitting now keeps 1 screenshot in History without copying them."],
                              "Cancel must keep recording, asked \(rig.quitQuestions)")
        rig.quitChoice = .keep
        try VoiceCheck.expect(app.decideQuit { replies.append($0) } == .terminateLater, "Quit and keep must wait for History")
        try await VoiceCheck.waitUntil("History keeps the session") { !replies.isEmpty }
        try VoiceCheck.expect(replies == [true] && rig.archive.saved.count == 1 && rig.archive.saved[0].screenshots.count == 1
                              && rig.pasteboard.pasteboardItems?.isEmpty != false,
                              "Quit and keep must save the session to History without copying")
        app.teardown()

        rig.archive.refusal = "the disk is full"
        replies = []
        let (refused, _, _) = try await recording(rig)
        _ = refused.decideQuit { replies.append($0) }
        try await VoiceCheck.waitUntil("the refused save answers") { !replies.isEmpty }
        try VoiceCheck.expect(replies == [false] && refused.session != nil
                              && refused.recording?.noticeText == "Couldn’t keep the session in History. the disk is full",
                              "Quit must be cancelled and say why when History cannot keep the session, got \(refused.recording?.noticeText ?? "nil")")
        refused.teardown()
        rig.archive.refusal = nil

        rig.quitChoice = .finish
        replies = []
        let (finishing, _, _) = try await recording(rig)
        try VoiceCheck.expect(finishing.decideQuit { replies.append($0) } == .terminateLater, "Finish and quit must wait")
        try await VoiceCheck.waitUntil("the finish lands") { !replies.isEmpty }
        try VoiceCheck.expect(replies == [true] && rig.pasteboard.pasteboardItems?.count == 1 && rig.archive.saved.count == 2,
                              "Finish and quit must copy and save before quitting")
        finishing.teardown()

        rig.archive.holding = true
        replies = []
        let (saving, _, _) = try await recording(rig)
        _ = saving.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the save starts") { saving.landing?.saving == true }
        try VoiceCheck.expect(saving.decideQuit { replies.append($0) } == .terminateLater, "Quit must wait for a save in flight")
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(replies.isEmpty, "Quit must not answer before the save finishes")
        rig.archive.release()
        try await VoiceCheck.waitUntil("the save finishes") { !replies.isEmpty }
        try VoiceCheck.expect(replies == [true] && rig.archive.saved.count == 3, "Quit must go ahead once History has the session")
        saving.teardown()
    }

    static func windowClosed() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, dock) = try await recording(rig)
        session.retarget(.window(77, owner: 4242), frame: session.frame)
        app.targetLost()
        try VoiceCheck.expect(dock.noticeText == "The window closed. The screenshot so far is kept."
                              && dock.noticeActions == ["Capture the screen", "Finish"] && session.phase == .paused,
                              "A closed window must pause and offer Capture the screen, got \(dock.noticeText ?? "nil")")
        try VoiceCheck.button("Capture the screen", in: dock.view).performClick(nil)
        guard case .display(_, nil) = session.target else {
            throw VoiceFailure(message: "Capture the screen must move the session to a display, got \(session.target)")
        }
        try VoiceCheck.expect(session.phase == .recording && session.screenshotCount == 1 && dock.noticeText == nil,
                              "Capture the screen must keep the session and its screenshots going")
        session.retarget(.window(77, owner: 4242), frame: session.frame)
        app.targetLost()
        try VoiceCheck.button("Finish", in: dock.view).performClick(nil)
        try await VoiceCheck.waitUntil("Finish lands") { app.landing != nil && app.landingJob == nil }
        try VoiceCheck.expect(notice(app) == "Copied 1 screenshot", "Finish must land what there is, got \(notice(app))")
        app.teardown()
    }

    static func displayUnplugged() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, dock) = try await recording(rig)
        guard let fallback = DisplayArea.fallback else { throw VoiceFailure(message: "This Mac reports no display") }
        session.retarget(.display(0xDEAD, region: nil), frame: session.frame)
        app.screensChanged()
        try VoiceCheck.expect(session.target == .display(fallback.id, region: nil) && session.screenshotCount == 1
                              && dock.noticeText == "The display was disconnected. Capture moved to \(fallback.name).",
                              "An unplugged display must move the capture and say so, got \(dock.noticeText ?? "nil")")
        try VoiceCheck.button("OK", in: dock.view).performClick(nil)
        try VoiceCheck.expect(dock.noticeText == "Paused", "OK must clear the notice and leave the session paused")
        app.teardown()
    }

    static func providerErrors() throws {
        func problem(_ code: String, retry: Double? = nil, retryable: Bool? = nil) -> VoiceProblem {
            VoiceProblem.classify(EngineFailure(module: .stt, kind: .recoverable, code: code, message: "no answer within 10 seconds",
                                                retryAfterSeconds: retry, retryable: retryable), provider: "OpenAI")
        }
        let refused = problem("http-401")
        try VoiceCheck.expect(refused.message == "OpenAI refused the key: 401." && refused.opensProviders && refused.refusedStatus == 401,
                              "401 must name the refused key and open Providers")
        try VoiceCheck.expect(problem("http-402").message == "OpenAI says the account is out of credit: 402."
                              && problem("http-402").opensProviders && problem("http-402").refusedStatus == nil,
                              "402 must say out of credit and open Providers")
        try VoiceCheck.expect(problem("http-429", retryable: false).message == "OpenAI says the account is out of credit: 429.",
                              "A 429 that will not clear must say out of credit")
        let limited = problem("http-429", retry: 11.2, retryable: true)
        try VoiceCheck.expect(limited.message == "OpenAI is limiting requests: 429, try again in 12 seconds." && !limited.opensProviders,
                              "A 429 with a hint must show the wait, got \(limited.message)")
        try VoiceCheck.expect(problem("stt-timeout").message == "OpenAI didn’t answer in time: no answer within 10 seconds",
                              "A timeout must name the limit")
        try VoiceCheck.expect(VoiceProblem.classify(URLError(.notConnectedToInternet), provider: "OpenAI").message
                              == "The network connection was lost.", "A dropped network must say so")
    }

    static func finishErrors() async throws {
        let credit = EngineFailure(module: .stt, kind: .recoverable, code: "http-402", message: "Payment required")
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.engine(credit)])
        defer { rig.finish() }
        let (app, _, dock) = try await recording(rig, voice: true)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the failure shows") { app.finishFailed && app.pendingCopy == nil }
        try VoiceCheck.expect(dock.noticeText == "Transcription failed. OpenAI says the account is out of credit: 402. The audio is kept."
                              && dock.noticeActions == ["Open Providers", "Copy without voice"],
                              "Out of credit must open Providers and keep the take, got \(dock.noticeText ?? "nil") \(dock.noticeActions)")
        try VoiceCheck.expect(!rig.microphone.isOpen || app.voiceMode == .paused, "The failure must hold the microphone")
        try VoiceCheck.button("Copy without voice", in: dock.view).performClick(nil)
        try await VoiceCheck.waitUntil("Copy without voice lands") { app.landing != nil && app.landingJob == nil }
        try VoiceCheck.expect(rig.pasteboard.pasteboardItems?.count == 1 && rig.archive.saved.first?.voice.first?.transcript == nil
                              && rig.archive.saved.first?.voice.first?.samples.isEmpty == false,
                              "Copy without voice must land the screenshot and keep the take in History")
        app.teardown()

        let limited = EngineFailure(module: .stt, kind: .recoverable, code: "http-429", message: "Too many requests",
                                    retryAfterSeconds: 12, retryable: true)
        let busy = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.engine(limited)])
        defer { busy.finish() }
        let (waiting, _, waitingDock) = try await recording(busy, voice: true)
        try await VoiceCheck.waitUntil("the microphone opens") { busy.microphone.isOpen }
        _ = waiting.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the failure shows") { waiting.finishFailed && waiting.pendingCopy == nil }
        try VoiceCheck.expect(waitingDock.noticeText == "Transcription failed. OpenAI is limiting requests: 429, try again in 12 seconds. The audio is kept."
                              && waitingDock.noticeActions == ["Transcribe again", "Copy without voice"],
                              "A rate limit must show the wait with Transcribe again, got \(waitingDock.noticeText ?? "nil")")
        waiting.teardown()
    }

    static func refusedKey() async throws {
        let refusal = EngineFailure(module: .stt, kind: .recoverable, code: "http-401", message: "Incorrect API key")
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.engine(refusal)])
        defer { rig.finish() }
        let (app, _, dock) = try await recording(rig, voice: true)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the failure shows") { app.finishFailed && app.pendingCopy == nil }
        try VoiceCheck.expect(dock.noticeText == "Transcription failed. OpenAI refused the key: 401. The audio is kept."
                              && dock.noticeActions == ["Open Providers", "Copy without voice"],
                              "A refused key must name it and open Providers, got \(dock.noticeText ?? "nil")")
        try VoiceCheck.expect(app.keys.rejection(.openai) == "OpenAI refused the key: 401."
                              && app.voiceRefusalNotice?.text == "OpenAI refused the key: 401."
                              && app.voiceRefusalNotice?.actions.map(\.title) == ["Open Providers"],
                              "The picker must name the refused key next time Voice is on")
        app.teardown()
        let page = try SettingsCheck.providers(app)
        try VoiceCheck.expect(SettingsCheck.shows("Refused · 401", in: page.view)
                              && !SettingsCheck.hidden(try SettingsCheck.control("Replace", in: page.view)),
                              "Providers must mark the key Refused · 401 with Replace")
        try SettingsCheck.press("Replace", in: page.view)
        try await SettingsCheck.typeKey("sk-replaced-key", for: .openai, in: app)
        try await VoiceCheck.waitUntil("the new key verifies") { app.keys.verifications[.openai] == nil }
        try VoiceCheck.expect(app.keys.rejection(.openai) == nil && app.voiceRefusalNotice == nil
                              && !SettingsCheck.shows("Refused · 401", in: try SettingsCheck.providers(app).view),
                              "A replaced key must clear the refusal")
    }

    static func toolbar() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, dock) = try await recording(rig)
        try VoiceCheck.expect((try? VoiceCheck.button("Laser", in: dock.view)) == nil, "Laser must only show while recording video")
        app.handle(.tool(.laser))
        try VoiceCheck.expect(session.tool == .pen, "Laser must not arm without video")
        let video = RecordingDock(video: true) { _ in }
        try VoiceCheck.expect((try? VoiceCheck.button("Laser", in: video.view)) != nil, "Video recording must offer Laser")
        try VoiceCheck.expect(app.statusLabel == nil, "Screenshots mode must keep the plain menu bar icon")
        guard let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                           context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                           isARepeat: false, keyCode: UInt16(kVK_Space)),
              let release = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                             context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                             isARepeat: false, keyCode: UInt16(kVK_Space))
        else { throw VoiceFailure(message: "Could not make Space events") }
        rig.spaceIsDown = true
        try VoiceCheck.expect(app.key(space) && session.borrowing && session.tool == .pen,
                              "Holding Space must pass clicks through and keep the pen armed")
        try VoiceCheck.expect(app.keyUp(release) && !session.borrowing && session.tool == .pen,
                              "Releasing Space must return to the pen")
        _ = app.key(space)
        try await Task.sleep(for: .milliseconds(150))
        try VoiceCheck.expect(session.borrowing, "A held Space must keep passing clicks through")
        rig.spaceIsDown = false
        try await VoiceCheck.waitUntil("Space released over another app returns to the pen", seconds: 1) { !session.borrowing }
        app.handle(.pause)
        try VoiceCheck.expect(app.statusLabel == "Paused", "The menu bar must say Paused while paused")
        app.handle(.pause)
        app.video = try SilentVideo(temporaryRoot: FileManager.default.temporaryDirectory)
        try VoiceCheck.expect(app.statusLabel == "0:00", "Video recording must show its time in the menu bar, got \(app.statusLabel ?? "nil")")
        app.video?.discard()
        app.video = nil
        app.teardown()
    }

    static func levelMeter() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("Level.")])
        defer { rig.finish() }
        let (app, _, dock) = try await recording(rig, voice: true)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        try VoiceCheck.expect(!dock.voice.isHidden && dock.voice.selected, "Voice must show the microphone level")
        rig.microphone.speak([Float](repeating: 0.5, count: 16_000))
        try await VoiceCheck.waitUntil("the level reaches the toolbar") { dock.voice.level > 0.1 }
        app.teardown()
    }

    static func pickerKeys() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        app.anchor = DisplayArea(id: 1, frame: bounds)
        let picker = PickerDock(select: { _ in }, setVideo: { _ in }, toggleVoice: {}, begin: {}, cancel: {})
        app.picker = picker
        app.opening = true
        app.updatePicker()
        app.openPicker()
        try VoiceCheck.expect(app.picker === picker, "A second shortcut while the picker is open must be ignored")
        try VoiceCheck.expect(app.key(try VoiceCheck.enter()) && app.picker === picker && app.session == nil,
                              "Return without a target must not start")
        try VoiceCheck.expect(app.key(try VoiceCheck.escape()) && app.picker == nil && !app.opening,
                              "Escape must close the picker")
        app.remember(.display(fallbackID(), region: nil), mode: .screen)
        app.restoreLastTarget()
        try VoiceCheck.expect(app.chosen == .display(fallbackID(), region: nil) && app.lastUsedShown,
                              "The picker must preselect the last used target")
        app.teardown()
    }

    static func fallbackID() -> UInt32 { DisplayArea.fallback?.id ?? 0 }

    static func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw VoiceFailure(message: "Missing \(T.self)") }
        return value
    }
}
