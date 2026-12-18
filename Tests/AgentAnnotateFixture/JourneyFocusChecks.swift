@testable import AgentAnnotateKit
import AppKit

@MainActor
extension JourneyCheck {
    static let focusChecks: [(String, @MainActor () async throws -> Void)] = [
        ("result focus", resultFocus), ("settings pause", settingsPause), ("double failure", doubleFailure),
        ("return while windows load", returnWhileWindowsLoad), ("screen permission", screenPermission),
        ("display change dim", displayChangeDim), ("menu bar", menuBar), ("mock details", mockDetails),
    ]

    static func resultFocus() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        rig.defaults.set(FinishDestination.paste.rawValue, forKey: FinishDestination.defaultsKey)
        rig.archive.holding = true
        var focused: [Bool] = []
        func land() async throws -> AnnotateApp {
            let app = rig.app(voice: false) { _, key in focused.append(key) }
            let session = try rig.session()
            _ = app.attachVoiceFixture(session)
            try await VoiceCheck.mark(session)
            app.pasteTarget = rig.frontmost
            focused = []
            _ = app.key(try VoiceCheck.enter())
            try await VoiceCheck.waitUntil("the result shows") { app.landing?.saving == true }
            return app
        }
        let pasted = try await land()
        try VoiceCheck.expect(focused == [false], "The notice after paste back must not take the keyboard, got \(focused)")
        try await Task.sleep(for: AnnotateApp.slowSaveNotice + .milliseconds(200))
        rig.archive.release()
        try await VoiceCheck.waitUntil("the save ends") { pasted.landingJob == nil }
        try VoiceCheck.expect(focused == [false], "A refreshed notice must not take the keyboard, got \(focused)")
        try VoiceCheck.expect(pasted.key(try VoiceCheck.escape()) && pasted.session == nil, "Escape must still close the notice")

        rig.defaults.set(FinishDestination.copy.rawValue, forKey: FinishDestination.defaultsKey)
        rig.archive.holding = true
        let copied = try await land()
        rig.archive.release()
        try await VoiceCheck.waitUntil("the save ends") { copied.landingJob == nil }
        try VoiceCheck.expect(focused == [true], "A copied result takes the keyboard once, got \(focused)")
        copied.teardown()
    }

    static func settingsPause() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, _) = try await recording(rig)
        app.showSettings(.general)
        try VoiceCheck.expect(session.phase == .paused, "Opening Settings must pause the recording")
        app.showSettings(.providers)
        try VoiceCheck.expect(session.phase == .paused, "Opening Settings again must leave the session paused")
        app.settings?.window.close()
        app.teardown()
    }

    static func doubleFailure() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        rig.refusesClipboard = true
        rig.archive.refusal = "the disk is full"
        let (app, session, _) = try await recording(rig)
        try await finish(app)
        _ = app.key(try VoiceCheck.escape())
        app.openPicker()
        try VoiceCheck.expect(app.session === session && !app.landingIsSafe
                              && app.resultNotice?.actionTitles == ["Retry copy", "Retry save", "Discard", "Review"],
                              "A result that reached neither the clipboard nor History must stay, got \(app.resultNotice?.actionTitles ?? [])")
        try VoiceCheck.button("Discard", in: try unwrap(app.resultNotice)).performClick(nil)
        try VoiceCheck.expect(app.session == nil, "Discard must close it")
    }

    static func pickerApp(_ rig: VoiceRig) -> AnnotateApp {
        let app = rig.app(voice: false)
        app.anchor = DisplayArea(id: 1, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        app.picker = PickerDock(select: { _ in }, setVideo: { _ in }, toggleVoice: {}, begin: {}, cancel: {})
        app.opening = true
        return app
    }

    static func returnWhileWindowsLoad() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        rig.screenAccess = false
        let window = WindowChoice(id: 77, owner: 4242, frame: CGRect(x: 0, y: 0, width: 100, height: 100), app: "Notes")
        let app = pickerApp(rig)
        app.remember(.window(77, owner: 4242), mode: .window)
        app.restoreLastTarget()
        app.listingWindows = true
        _ = app.key(try VoiceCheck.enter())
        try VoiceCheck.expect(rig.screenRequests == 0, "Return must wait for the window list")
        app.received([window])
        try VoiceCheck.expect(rig.screenRequests == 1, "Return pressed while the window list loads must start once it arrives")
        app.teardown()

        let gone = pickerApp(rig)
        gone.remember(.window(78, owner: 4242), mode: .window)
        gone.restoreLastTarget()
        gone.listingWindows = true
        _ = gone.key(try VoiceCheck.enter())
        gone.received([])
        try VoiceCheck.expect(gone.picker != nil && gone.pickMode == .screen && gone.session == nil,
                              "A remembered window that is gone must not start a screen capture instead")
        gone.teardown()
    }

    static func screenPermission() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        rig.screenAccess = false
        let app = pickerApp(rig)
        let id = fallbackID()
        app.choose(.display(id, region: nil), rect: CGRect(x: 0, y: 0, width: 100, height: 100), mode: .screen, label: "Screen",
                   lastUsed: false)
        _ = app.key(try VoiceCheck.enter())
        try VoiceCheck.expect(rig.screenRequests == 1 && app.picker == nil && !app.dock.isVisible && app.dock.attachedSheet == nil
                              && app.session == nil,
                              "The first permission request must leave only the macOS prompt")
        app.restoreLastTarget()
        try VoiceCheck.expect(app.chosen == .display(id, region: nil), "The picker must come back where it was left")
        app.teardown()
    }

    static func displayChangeDim() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, _, _) = try await recording(rig)
        await app.openReview()
        let stale = DimPanel()
        stale.panel.setFrame(CGRect(x: 0, y: 0, width: 10, height: 10), display: false)
        stale.view.origin = CGPoint(x: -50, y: -50)
        app.dim = stale
        app.screensChanged()
        let union = DisplayArea.available.reduce(CGRect.null) { $0.union($1.frame) }
        try VoiceCheck.expect(app.dim?.panel.frame == union && app.dim?.view.origin == union.origin,
                              "The dimming must follow the display layout, got \(String(describing: app.dim?.panel.frame))")
        app.teardown()
    }

    static func menuBar() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, _, _) = try await recording(rig)
        let menu = app.makeStatusMenu()
        try VoiceCheck.expect(menu.items.map(\.title) == ["Annotate…", "History…", "Settings…", "", "Quit Annotate"],
                              "The menu must hold Annotate, History and Settings, got \(menu.items.map(\.title))")
        var shown = 0
        app.showHistory = { shown += 1 }
        menu.performActionForItem(at: 1)
        try VoiceCheck.expect(shown == 1, "History… must open History")
        try VoiceCheck.expect(app.statusTitle == nil, "Screenshots mode must show no running time")
        app.video = try SilentVideo(temporaryRoot: FileManager.default.temporaryDirectory)
        let title = try unwrap(app.statusTitle)
        try VoiceCheck.expect(title.string == " ● 0:00"
                              && title.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor == Theme.recording,
                              "Video recording must show a red dot beside its time, got \(title.string)")
        app.teardown()
    }

    static func mockDetails() async throws {
        let picker = PickerDock(select: { _ in }, setVideo: { _ in }, toggleVoice: {}, begin: {}, cancel: {})
        try VoiceCheck.expect(picker.start.heading == "Start" && picker.start.glyph == nil, "The picker's primary button must read Start")
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, _) = try await recording(rig)
        try await VoiceCheck.mark(session)
        await app.openReview()
        let review = try unwrap(app.review)
        review.setVoice(notes: "Spoken notes:\nLead in.\n[2] The footer.", transcribing: false, failure: nil, retry: false)
        let views = VoiceCheck.subviews(of: review.view)
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        try VoiceCheck.expect(labels.contains("Lead in.") && labels.contains("The footer.")
                              && labels.filter { $0.hasPrefix("Spoken notes") } == ["Spoken notes"],
                              "Review must list the spoken lines under one heading, got \(labels)")
        guard let chip = views.compactMap({ $0 as? TileButton }).first(where: { $0.title == "2" }) else {
            throw VoiceFailure(message: "A placed line must carry its screenshot number")
        }
        review.view.frame = CGRect(origin: .zero, size: review.view.fittingSize)
        review.view.layoutSubtreeIfNeeded()
        let line = views.compactMap { $0 as? NSTextField }.first { $0.stringValue == "The footer." }
        try VoiceCheck.expect((line?.frame.width ?? 0) > 200 && (line?.frame.height ?? 0) > 14,
                              "A spoken line must have room to show, got \(String(describing: line?.frame))")
        chip.press()
        try VoiceCheck.expect(review.imageIndex == 1, "A line's number must show its screenshot")
        try VoiceCheck.expect(DockTheme.background.alphaComponent == 1, "The review panel must be opaque")
        app.teardown()
    }
}
