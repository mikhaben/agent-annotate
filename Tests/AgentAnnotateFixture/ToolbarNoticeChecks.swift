@testable import AgentAnnotateKit
import AppKit
import Carbon.HIToolbox

@MainActor
extension ToolbarCheck {
    static let noticeChecks: [(String, @MainActor () async throws -> Void)] = [
        ("Clear marks", clearMarks), ("two bars", twoBars), ("quiet states", quietStates), ("countdowns", countdowns), ("removed screenshot", removedScreenshot),
        ("preview size", previewSize), ("preview closes", previewCloses),
        ("preview opens from its thumbnail", previewFlies), ("fades", fades), ("nothing typed", nothingTyped),
    ]

    static func clearMarks() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, dock, _) = try recording(rig)
        let clear = try VoiceCheck.button("Clear marks on this screen", in: dock.tools)
        try VoiceCheck.expect(!clear.isEnabled, "Clear must stay off with nothing to clear")
        await line(session, y: 100)
        await line(session, y: 140)
        try VoiceCheck.expect(clear.isEnabled && clear.toolTip == "Clear marks on this screen" && dock.noticeText == nil,
                              "Clear must work with any tool once marks are on screen")
        clear.performClick(nil)
        let undo = try VoiceCheck.button("Undo", in: dock.tools)
        try VoiceCheck.expect(session.marks.count == 0 && !dock.offersClear && dock.noticeText == nil && undo.isEnabled,
                              "Clearing must leave only Undo to bring the marks back, got \(dock.noticeText ?? "nil")")
        let fresh = RecordingDock(video: false) { _ in }
        fresh.update(session, state: DockState(notice: Notice(text: "Discard 1 screenshot?", actions: [NoticeAction(title: "Keep") {}])))
        fresh.view.frame = CGRect(origin: .zero, size: fresh.view.fittingSize)
        fresh.view.layoutSubtreeIfNeeded()
        let width = try JourneyCheck.unwrap(VoiceCheck.subviews(of: fresh.view).compactMap { $0 as? NoticePill }.first).bounds.width
        try VoiceCheck.expect(width + 20 < fresh.view.bounds.width, "The notice must hug its words, got \(width) wide in \(fresh.view.bounds.width)")
        undo.performClick(nil)
        try VoiceCheck.expect(session.marks.count == 2 && session.visibleMarks.count == 2, "Undo must bring both marks back")
        app.teardown()
    }

    static func quietStates() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let (app, session, dock, _) = try recording(rig)
        await line(session, y: 100)
        let pause = try VoiceCheck.button("Pause", in: dock.view) as? ToolbarButton
        app.handle(.pause)
        try VoiceCheck.expect(session.phase == .paused && pause?.stopped == true && pause?.glyph == .play && dock.noticeText == nil,
                              "Pausing must turn the play button red and show no notice, got \(dock.noticeText ?? "nil")")
        app.handle(.pause)
        try VoiceCheck.expect(pause?.stopped == false && pause?.glyph == .pause, "Resuming must take the red away")
        dock.update(session, state: DockState(voiceAvailable: true, voice: false))
        try VoiceCheck.expect(dock.voice.stopped, "Voice turned off must be red")
        dock.update(session, state: DockState(voiceAvailable: true, voice: true))
        try VoiceCheck.expect(!dock.voice.stopped, "Voice that is on must not be red")
        dock.update(session, state: DockState(waiting: "Transcribing…"))
        let finish = try VoiceCheck.button("Finish", in: dock.view)
        try VoiceCheck.expect(dock.waiting == "Transcribing…" && !finish.isEnabled && finish.accessibilityLabel() == "Transcribing…"
                              && dock.noticeText == nil, "Waiting must show on the Finish button, not as a notice")
        dock.update(session, state: DockState())
        try VoiceCheck.expect(dock.waiting == nil && finish.isEnabled && finish.accessibilityLabel() == "Finish", "Finish must come back")
        app.teardown()
    }

    static func twoBars() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let (app, session, dock, _) = try recording(rig)
        func labels(_ view: NSView) -> [String] {
            VoiceCheck.subviews(of: view).compactMap { ($0 as? DockButton)?.label }
        }
        try VoiceCheck.expect(labels(dock.tools) == ["Use the app", "Pen", "Arrow", "Rectangle", "Pin", "Eraser", "Undo", "Redo",
                                                     "Clear marks on this screen"]
                              && labels(dock.view) == ["Captures", "New screenshot", "Voice", "Pause", "Cancel", "Finish"],
                              "Drawing must be on the rail and the recording on the bar, got \(labels(dock.tools)) and \(labels(dock.view))")
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == 1
        }
        let area = try screen?.visibleFrame ?? JourneyCheck.unwrap(app.anchor).frame
        let rail = app.rail.frame
        try VoiceCheck.expect(app.rail.contentView === dock.tools && rail.minX == area.minX + 22 && abs(rail.midY - area.midY) <= 1
                              && rail.height > rail.width * 5 && abs(app.dock.frame.midX - area.midX) <= 1 && app.dock.frame.minY == area.minY + 26,
                              "The rail must stand at the left edge and the bar at the bottom, got \(rail) and \(app.dock.frame) in \(area)")
        await line(session, y: 100)
        await app.openReview()
        try VoiceCheck.expect(app.rail.contentView == nil, "Review must take the rail away")
        app.resume()
        try VoiceCheck.expect(app.rail.contentView === dock.tools, "Resuming must bring the rail back")
        app.teardown()
        try VoiceCheck.expect(app.rail.contentView == nil && !app.rail.isVisible, "Ending the capture must take the rail away")

        let away = CGRect(x: -20_000, y: -20_000, width: 60, height: 60)
        let (main, side) = (OverlayPanel(frame: away), OverlayPanel(frame: away))
        side.contentView = nil
        main.companion = side
        main.orderFrontRegardless()
        try VoiceCheck.expect(main.isVisible && !side.isVisible, "An empty rail must stay hidden")
        side.contentView = NSView()
        main.orderFrontRegardless()
        try VoiceCheck.expect(side.isVisible, "The rail must come up with the bar")
        var pressed = 0
        side.pressed = { pressed += 1 }
        side.sendEvent(try JourneyCheck.unwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                                  windowNumber: side.windowNumber, context: nil, eventNumber: 0,
                                                                  clickCount: 1, pressure: 1)))
        try VoiceCheck.expect(pressed == 1, "A click anywhere on the rail must give the recording its keyboard back")
        main.orderOut(nil)
        try VoiceCheck.expect(!side.isVisible, "The rail must go with the bar")
    }

    static func hover(_ view: NSView, _ on: Bool) throws {
        guard let watch = view.trackingAreas.compactMap({ $0.owner as? HoverWatch }).first,
              let event = NSEvent.enterExitEvent(with: on ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
        else { throw VoiceFailure(message: "The notice does not watch the pointer") }
        if on { watch.mouseEntered(with: event) } else { watch.mouseExited(with: event) }
    }

    static func countdowns() async throws {
        var over = 0
        let pill = Toast()
        let countdown = Countdown(.milliseconds(1500)) { over += 1 }
        var seen: [String] = []
        pill.show("Session deleted", action: "Undo", countdown: countdown) {}
        try VoiceCheck.expect(pill.countdownText == "2", "A 1.5 second window must start at 2")
        try hover(pill, true)
        try await Task.sleep(for: .milliseconds(1700))
        try VoiceCheck.expect(pill.countdownText == "2" && over == 0, "Hovering must hold the countdown")
        try hover(pill, false)
        while over == 0 {
            if let now = pill.countdownText, seen.last != now { seen.append(now) }
            try await Task.sleep(for: .milliseconds(5))
            try VoiceCheck.expect(seen.count < 4, "The countdown ran wrong: \(seen)")
        }
        try VoiceCheck.expect(seen == ["2", "1"] && over == 1, "The countdown must step down once a second part, got \(seen)")

        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        let keeper = try JourneyCheck.unwrap(app.history)
        defer { keeper.stop() }
        try await HistoryUI.seed(keeper.store)
        let page = try HistoryUI.page(app)
        let toast = try JourneyCheck.unwrap(app.settings?.toast)
        page.delete(page.sessions[0].id, reopen: false)
        try VoiceCheck.expect(toast.visibleText == "Session deleted" && toast.countdownText == "6", "A deleted session must count its 6 seconds down")
        toast.runUndo()
        keeper.undoWindow = .milliseconds(300)
        page.delete(page.sessions[0].id, reopen: false)
        try hover(toast, true)
        try await Task.sleep(for: .milliseconds(700))
        try VoiceCheck.expect(keeper.pendingDeletions.count == 1 && toast.visibleText != nil,
                              "Hovering the notice must hold the deletion itself, not only the number")
        try hover(toast, false)
        try await VoiceCheck.waitUntil("the deletion runs", seconds: 3) { keeper.pendingDeletions.isEmpty }
        try VoiceCheck.expect(toast.visibleText == nil, "The notice must leave with its Undo")
        keeper.undoWindow = .milliseconds(300)
        page.delete(page.sessions[0].id, reopen: false)
        try hover(toast, true)
        app.settings?.window.close()
        try await VoiceCheck.waitUntil("closing Settings lets the held deletion go on", seconds: 3) { keeper.pendingDeletions.isEmpty }
    }

    static func removedScreenshot() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, _, _) = try recording(rig)
        await line(session, y: 100)
        await app.openReview()
        let review = try JourneyCheck.unwrap(app.review)
        try VoiceCheck.button("Remove screenshot", in: review.view).performClick(nil)
        try VoiceCheck.expect(review.canUndoRemoval && review.removalCountdown == "5", "A removed screenshot must count its Undo down")
        try await VoiceCheck.waitUntil("the removal notice leaves", seconds: 8) { review.messageText == nil }
        try VoiceCheck.expect(!review.canUndoRemoval, "Undo must leave with its notice")
        app.teardown()
    }

    static func previewSize() throws {
        let shot = try InkDrawing.png(ShotSource.render(0, size: CGSize(width: 321, height: 200), scale: 2))
        try VoiceCheck.expect(SessionViewer.pngSize(shot) == CGSize(width: 642, height: 400) && SessionViewer.pngSize(shot.prefix(20)) == nil
                              && SessionViewer.pngSize(Data(repeating: 7, count: 64)) == nil,
                              "The preview must take a screenshot's size from its file and ignore a damaged one")
        let area = CGRect(x: 0, y: 0, width: 1512, height: 945)
        let dock = CGRect(x: 430, y: 26, width: 652, height: 49)
        for shot in [CGSize(width: 1512, height: 982), CGSize(width: 300, height: 200), CGSize(width: 500, height: 2400)] {
            let frame = SessionViewer.frame(for: [shot], live: true, reading: 0, in: area, home: dock)
            try VoiceCheck.expect(frame.width <= area.width * 0.6 + 1 && frame.height <= area.height * 0.6 + 1
                                  && frame.minY >= dock.maxY && abs(frame.midX - dock.midX) <= 1,
                                  "The preview must float above the toolbar within 60% of the display, got \(frame) for \(shot)")
        }
        let small = SessionViewer.frame(for: [CGSize(width: 500, height: 300)], live: true, reading: 0, in: area, home: dock)
        try VoiceCheck.expect(small.width == 524 && small.height == 362, "A small screenshot must get a panel its own size, got \(small)")
        let settings = CGRect(x: 300, y: 150, width: 860, height: 640)
        let stored = SessionViewer.frame(for: [CGSize(width: 1512, height: 982)], live: false, reading: 152, in: area, home: settings)
        try VoiceCheck.expect(area.contains(stored) && stored.width < area.width * 0.9 && stored.height < area.height * 0.9
                              && abs(stored.midX - settings.midX) <= 1,
                              "The History viewer must sit over Settings and never fill the screen, got \(stored)")
    }

    static func previewCloses() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, dock, _) = try recording(rig)
        app.installHistory()
        await line(session, y: 100)
        await app.openPreview()
        let viewer = try JourneyCheck.unwrap(app.viewer)
        try VoiceCheck.expect(viewer.isOpen && viewer.isLive && session.phase == .recording, "Captures must open the preview while recording goes on")
        app.handle(.viewer)
        try VoiceCheck.expect(!viewer.isOpen, "Captures must close an open preview")
        let ways: [(String, Bool, (SessionViewer) throws -> Void)] = [
            ("Esc", false, { _ = $0.key(try VoiceCheck.escape()) }),
            ("×", false, { $0.closeButton.press() }),
            ("a click outside", false, { viewer in
                try VoiceCheck.expect(viewer.clicked(in: nil, at: .zero), "The click that closes the preview must not also draw")
            }),
            ("a tool key", true, { _ = $0.key(try ShortcutCheck.event(kVK_ANSI_A, "a")) }),
            ("a click on the rail", false, { viewer in
                try VoiceCheck.expect(!viewer.clicked(in: app.rail, at: .zero), "A click on the rail must also press its button")
            }),
            ("a toolbar button", true, { _ in try VoiceCheck.button("Arrow", in: dock.tools).performClick(nil) }),
        ]
        for (name, arms, close) in ways {
            app.handle(.tool(.pen))
            await app.openPreview()
            try VoiceCheck.expect(viewer.isOpen && !viewer.clicked(in: viewer.panel, at: .zero) && viewer.isOpen,
                                  "A click inside must keep the preview open before \(name)")
            try close(viewer)
            try VoiceCheck.expect(!viewer.isOpen && app.session === session && !app.askingDiscard
                                  && session.tool == (arms ? .arrow : .pen),
                                  "\(name) must close only the preview, leaving \(session.tool?.name ?? "nil")")
            await line(session, y: 140)
            try VoiceCheck.expect(session.visibleMarks.last?.points.first?.y == 140, "Drawing must go on once the preview closes")
        }
        await app.openPreview()
        await app.openReview()
        try VoiceCheck.expect(!viewer.isOpen && session.phase == .review, "Review must close the preview")
        app.teardown()
    }

    static func previewFlies() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let away = CGPoint(x: -20_000, y: -20_000)
        let app = rig.app(voice: false) { panel, _ in
            panel.setFrameOrigin(away)
            panel.orderFrontRegardless()
        }
        let reduced = Motion.reduced
        defer { Motion.reduced = reduced }
        Motion.reduced = { false }
        app.openViewer(.live([try HistoryCheck.png(0.4, width: 1280, height: 800)]), at: 0,
                       from: CGRect(origin: away, size: CGSize(width: 40, height: 25)))
        let viewer = try JourneyCheck.unwrap(app.viewer)
        defer { viewer.panel.orderOut(nil) }
        try await VoiceCheck.waitUntil("the preview grows out of its thumbnail", seconds: 2) { viewer.flying != nil }
        let shot = viewer.flying?.contentView?.layer?.sublayers?.first
        try VoiceCheck.expect(shot?.contents != nil && shot?.animation(forKey: "flight") != nil && viewer.picture.image != nil,
                              "The opening animation must carry the loaded picture")
        try VoiceCheck.expect(viewer.flying.map { $0.frame.maxX < -10_000 } == true, "This check must stay off the screen")
        try await VoiceCheck.waitUntil("the flight ends", seconds: 2) { viewer.flying?.isVisible != true }
        viewer.close()
        try await VoiceCheck.waitUntil("the closed preview lets its picture go", seconds: 2) { viewer.picture.image == nil }
    }

    static func fades() async throws {
        let panel = OverlayPanel(frame: CGRect(x: -20_000, y: -20_000, width: 900, height: 200))
        let dock = RecordingDock(video: false) { _ in }
        panel.contentView = dock.view
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let session = try steady(rig)
        var resized = 0
        dock.resized = { resized += 1 }
        dock.update(session, state: DockState(notice: Notice(text: "No speech heard")))
        let pill = try JourneyCheck.unwrap(VoiceCheck.subviews(of: dock.view).compactMap { $0 as? NoticePill }.first)
        try VoiceCheck.expect(!pill.isHidden && pill.layer?.animation(forKey: "fade") != nil, "A notice must fade in")
        dock.update(session, state: DockState())
        try VoiceCheck.expect(dock.noticeText == nil && !pill.isHidden && pill.hitTest(CGPoint(x: pill.frame.midX, y: pill.frame.midY)) == nil,
                              "A notice must fade out, already gone for clicks and VoiceOver")
        dock.update(session, state: DockState(notice: Notice(text: "Back")))
        try await Task.sleep(for: .milliseconds(400))
        try VoiceCheck.expect(!pill.isHidden && pill.alphaValue == 1 && resized == 0, "A notice that returns during its fade must stay")
        dock.update(session, state: DockState())
        try await VoiceCheck.waitUntil("the notice gives its room back", seconds: 2) { pill.isHidden && resized == 1 }

        let still = Motion.reduced
        defer { Motion.reduced = still }
        Motion.reduced = { true }
        dock.update(session, state: DockState(notice: Notice(text: "No speech heard")))
        try VoiceCheck.expect(pill.layer?.animation(forKey: "rise") == nil && pill.layer?.animation(forKey: "fade") != nil,
                              "Reduce Motion must leave a plain fade")

        Motion.dissolve(panel)
        let leaving = try JourneyCheck.unwrap(dock.view.window)
        try VoiceCheck.expect(leaving !== panel && panel.contentView == nil && leaving.isVisible && leaving.ignoresMouseEvents
                              && !leaving.canBecomeKey && leaving.frame == panel.frame,
                              "A toolbar that leaves must fade as itself, out of the way of the pointer and the keyboard")
        try await VoiceCheck.waitUntil("the toolbar that left is gone", seconds: 2) { !leaving.isVisible }
        panel.contentView = dock.view
        panel.alphaValue = 0
        Motion.dissolve(panel)
        try VoiceCheck.expect(panel.contentView == nil && dock.view.window == nil, "A bar a drag has hidden must not flash when the capture starts")
    }

    static func nothingTyped() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        let keeper = try JourneyCheck.unwrap(app.history)
        defer { keeper.stop() }
        try await keeper.store.save(try HistoryCheck.session(started: .now))
        let page = try HistoryUI.page(app)
        page.open(page.sessions[0].id)
        let view = try HistoryUI.view(app)
        try VoiceCheck.expect(!SettingsCheck.shows("Text", in: view) && !SettingsCheck.shows("Nothing was typed or said.", in: view)
                              && (try? SettingsCheck.control("Copy text", in: view, as: TileButton.self)) == nil
                              && SettingsCheck.shows("Screenshots", in: view),
                              "A session with no words must show no Text section and no Copy text")
        app.settings?.window.close()
    }
}
