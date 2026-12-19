@testable import AgentAnnotateKit
import AppKit
import Carbon

@MainActor
enum HistoryUI {
    static func viewerFrame(_ shots: [CGSize], live: Bool) -> CGRect {
        let area = CGRect(x: 0, y: 0, width: 1440, height: 860)
        let home = live ? CGRect(x: 400, y: 26, width: 640, height: 49) : CGRect(x: 320, y: 120, width: 800, height: 620)
        return SessionViewer.frame(for: shots, live: live,
                                   reading: live ? 0 : SessionViewer.wordsHeight + SessionViewer.barHeight, in: area, home: home)
    }

    static func page(_ app: AnnotateApp) throws -> HistoryPage {
        _ = try SettingsCheck.open(app, .history)
        guard let page = app.settings?.page as? HistoryPage else { throw VoiceFailure(message: "History did not open") }
        return page
    }

    static func view(_ app: AnnotateApp) throws -> NSView {
        guard let view = app.settings?.window.contentView else { throw VoiceFailure(message: "Settings has no content") }
        view.layoutSubtreeIfNeeded()
        return view
    }

    static func thumbnailsLoaded(_ app: AnnotateApp) async throws {
        let view = try view(app)
        try await VoiceCheck.waitUntil("the thumbnails load") {
            VoiceCheck.subviews(of: view).allSatisfy { ($0 as? ThumbView)?.isLoading != true }
        }
    }

    static func render(_ app: AnnotateApp, to directory: String, name: String) async throws {
        _ = try page(app)
        try await thumbnailsLoaded(app)
        try SettingsCheck.render(app, .history, to: directory, name: name)
    }

    static func key(_ page: HistoryPage, _ code: Int, _ characters: String) throws {
        page.content.keyDown(with: try VoiceCheck.key(UInt16(code), characters))
    }

    static func copied(_ rig: VoiceRig) -> (text: String?, images: [Data]) {
        let items = rig.pasteboard.pasteboardItems ?? []
        return (items.first?.string(forType: VoiceCheck.textType), items.compactMap { $0.data(forType: .png) })
    }

    static let longTranscript = (1...14).map {
        "Step \($0): the row jumps when I tick it, so keep its height fixed and move the label to the left edge."
    }.joined(separator: " ")

    static func unplaced(started: Date) throws -> FinishedSession {
        try HistoryCheck.session(started: started, target: "Unplaced",
                                 voice: [HistoryCheck.take(seconds: 4, transcript: longTranscript, screenshot: 0, first: nil)],
                                 notes: VoiceCheck.notes(longTranscript))
    }

    static func seed(_ store: SessionStore) async throws {
        let day: TimeInterval = 24 * 60 * 60
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let morning = min(today.addingTimeInterval(9 * 3600), Date(timeIntervalSinceNow: -7200))
        try await store.save(try HistoryCheck.voiced(started: max(morning, today.addingTimeInterval(60)).addingTimeInterval(3600),
                                               target: "Today"))
        try await store.save(try HistoryCheck.session(started: max(morning.addingTimeInterval(-3600), today.addingTimeInterval(30)), minutes: 1,
                                                target: "Region of Terminal", shots: 1,
                                                instructions: "The prompt wraps too early here. Keep it on one line."))
        let clip = store.root.deletingLastPathComponent().appendingPathComponent("clip-\(UUID().uuidString).mov")
        try await HistoryCheck.movie(at: clip)
        try await store.save(try HistoryCheck.session(started: today.addingTimeInterval(-day + 17 * 3600), target: "Built-in Display",
                                                voice: [HistoryCheck.take(seconds: 3, transcript: "Watch the header", screenshot: 0, first: nil)],
                                                video: clip, notes: VoiceCheck.notes("Watch the header while I scroll.")))
        try await store.save(try HistoryCheck.session(started: today.addingTimeInterval(-4 * day + 16 * 3600), target: "Today", shots: 3,
                                                voice: [HistoryCheck.take(seconds: 5, transcript: "Three steps", screenshot: 0, first: nil)],
                                                notes: VoiceCheck.notes("Three steps in the list.\n[1] Tick this one.\n[2] See how the next row jumps up.")))
        try await VoiceCheck.waitUntil("the seeded video is measured") {
            store.sessions().contains { $0.manifest?.videoSeconds != nil }
        }
    }
}

extension AnnotateApp {
    static func checkHistoryPage() async throws {
        try HistoryCheck.expect(SettingsSection.allCases.first == .history, "History must be the first Settings section")
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        guard let keeper = app.history else { throw VoiceFailure(message: "History is missing") }
        defer { keeper.stop() }
        var page = try HistoryUI.page(app)
        var view = try HistoryUI.view(app)
        try HistoryCheck.expect(SettingsCheck.shows("No sessions yet", in: view)
                                && SettingsCheck.shows("Finished sessions stay here for 30 days.", in: view),
                                "An empty History must say how long sessions stay")
        rig.defaults.set(7, forKey: HistoryKeeper.retentionDefaultsKey)
        page.refresh()
        view = try HistoryUI.view(app)
        try HistoryCheck.expect(SettingsCheck.shows("Finished sessions stay here for 7 days.", in: view)
                                && (try? SettingsCheck.control("Kept 7 days", in: view, as: TileButton.self)) != nil,
                                "History must follow the Keep sessions setting")
        rig.defaults.set(30, forKey: HistoryKeeper.retentionDefaultsKey)
        try await HistoryUI.seed(keeper.store)
        page.refresh()
        view = try HistoryUI.view(app)
        try HistoryCheck.expect(page.rows.count == 4, "Every stored session must have a row: \(page.rows.count)")
        try HistoryCheck.expect(SettingsCheck.shows("Today", in: view) && SettingsCheck.shows("Yesterday", in: view),
                                "Rows must be grouped by day")
        try HistoryCheck.expect(SettingsCheck.shows("2 screenshots · Voice 0:04", in: view)
                                && SettingsCheck.shows("1 screenshot · Text", in: view)
                                && SettingsCheck.shows("2 screenshots · Video 1:12 · voice", in: view),
                                "Rows must say what each session holds")
        try HistoryCheck.expect(page.rows.first?.selected == true, "The newest session must start selected")
        let first = page.sessions[0]
        let time = HistoryPage.time(first.date)
        try SettingsCheck.press("Copy session from \(time)", in: view)
        let copied = HistoryUI.copied(rig)
        try HistoryCheck.expect(copied.text == first.manifest?.copiedText
                                && copied.images == first.manifest?.screenshots.indices.compactMap { keeper.store.image(first, $0) },
                                "Copy on a row must copy the stored result exactly, text then PNGs")
        try SettingsCheck.press("Delete session from \(time)", in: view)
        try HistoryCheck.expect(page.rows.count == 3 && page.detail == nil && !page.sessions.contains { $0.id == first.id }
                                && app.settings?.toast.actionTitle == "Undo",
                                "Delete on a row must remove that session, stay on the list and offer Undo")
        app.settings?.toast.runUndo()
        try HistoryUI.key(page, kVK_UpArrow, "")
        view = try HistoryUI.view(app)
        try HistoryCheck.expect(page.sessions.first?.id == first.id && page.rows.count == 4, "Undo must bring the row back")
        try HistoryUI.key(page, kVK_DownArrow, "")
        try HistoryCheck.expect(page.selected == page.sessions[1].id && page.rows[1].selected, "↓ must select the older session")
        try HistoryUI.key(page, kVK_Return, "\r")
        try HistoryCheck.expect(page.detail?.session.id == page.sessions[1].id, "Return must open the selected session")
        try HistoryUI.key(page, kVK_DownArrow, "")
        try HistoryCheck.expect(page.detail?.session.id == page.sessions[2].id, "↓ in a session must step to the older one")
        try HistoryUI.key(page, kVK_UpArrow, "")
        try HistoryCheck.expect(page.detail?.session.id == page.sessions[1].id, "↑ in a session must step to the newer one")
        try HistoryCheck.expect(keeper.pinned == [page.sessions[1].id], "Only the open session must be kept from retention")
        app.settings?.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        app.settings?.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        try HistoryCheck.expect(page.detail?.session.id == page.sessions[1].id, "Coming back from another app must keep the open session")
        _ = page.key(try ShortcutCheck.event(kVK_Escape, "\u{1b}"))
        try HistoryCheck.expect(app.settings != nil && page.detail != nil, "Esc must not close Settings or the open session")
        try SettingsCheck.press("History", in: try HistoryUI.view(app))
        try HistoryCheck.expect(page.detail == nil && keeper.pinned.isEmpty, "Back must return to the list and release the session")
        try SettingsCheck.press("Kept 30 days", in: try HistoryUI.view(app))
        try HistoryCheck.expect(app.settings?.section == .general, "Kept 30 days must lead to General")
        try await keeper.store.save(try HistoryCheck.session(started: Date(timeIntervalSinceNow: -40 * 24 * 3600), target: "Expired"))
        keeper.purge()
        page = try HistoryUI.page(app)
        try HistoryCheck.expect(SettingsCheck.shows("Deleted 1 session older than 30 days.", in: try HistoryUI.view(app)),
                                "History must say how many old sessions went")
        app.settings?.show(.general)
        page = try HistoryUI.page(app)
        try HistoryCheck.expect(SettingsCheck.shows("Deleted 1 session older than 30 days.", in: try HistoryUI.view(app)) == false,
                                "The purge note must show only once")
        app.settings?.window.close()
    }

    static func checkSessionDetail() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        guard let keeper = app.history else { throw VoiceFailure(message: "History is missing") }
        defer { keeper.stop() }
        try await HistoryUI.seed(keeper.store)
        let page = try HistoryUI.page(app)
        let voiced = page.sessions[0]
        page.open(voiced.id)
        var view = try HistoryUI.view(app)
        try HistoryCheck.expect(SettingsCheck.shows("Voice and text", in: view) && SettingsCheck.shows("Fix both in the Today view.", in: view)
                                && SettingsCheck.shows("old words", in: view),
                                "The detail must show the typed text and the transcript")
        try SettingsCheck.press("Copy session", in: view)
        let all = HistoryUI.copied(rig)
        try HistoryCheck.expect(all.text == voiced.manifest?.copiedText && all.images.count == 2, "Copy session must copy text and screenshots")
        try SettingsCheck.press("Copy text", in: view)
        let textOnly = HistoryUI.copied(rig)
        try HistoryCheck.expect(textOnly.text == voiced.manifest?.copiedText && textOnly.images.isEmpty, "Copy text must copy only the text")
        try SettingsCheck.control("screenshot 2", in: view, as: ShotTile.self).showActions(true)
        try SettingsCheck.press("Copy image 2", in: view)
        try HistoryCheck.expect(HistoryUI.copied(rig).images == [keeper.store.image(voiced, 1)].compactMap { $0 },
                                "Copy image must copy that one screenshot")
        try SettingsCheck.press("Show session folder in Finder", in: view)
        try SettingsCheck.press("Show image 2 in Finder", in: view)
        try HistoryCheck.expect(rig.revealed == [voiced.folder, voiced.file("2.png")], "Show in Finder must reveal the folder and the file")
        guard let bar = page.detail?.bar else { throw VoiceFailure(message: "The voice session has no player") }
        try HistoryCheck.expect(bar.time.stringValue == "0:00 / 0:04", "The player must show elapsed and total time: \(bar.time.stringValue)")
        bar.track.scrub(toFraction: 0.5)
        try HistoryCheck.expect(bar.time.stringValue == "0:02 / 0:04", "Scrubbing must move the position: \(bar.time.stringValue)")
        try SettingsCheck.press("Show image 2", in: view)
        try HistoryCheck.expect(app.viewer?.isOpen == true && app.viewer?.index == 1, "A [n] chip must open the viewer on screenshot n")
        app.viewer?.close()
        try SettingsCheck.press("screenshot 1", in: view)
        try HistoryCheck.expect(app.viewer?.isOpen == true && app.viewer?.index == 0, "A thumbnail must open the viewer on that screenshot")
        app.viewer?.close()
        guard let audio = voiced.manifest?.voice.first?.file else { throw VoiceFailure(message: "No voice file") }
        try FileManager.default.removeItem(at: voiced.file(audio))
        page.refresh()
        page.open(voiced.id)
        view = try HistoryUI.view(app)
        let again = try SettingsCheck.control("Transcribe again", in: view, as: TranscribeButton.self)
        try HistoryCheck.expect(again.isEnabled == false && again.toolTip?.contains(audio) == true,
                                "Missing audio must disable Transcribe again with the reason")
        try HistoryCheck.expect(SettingsCheck.shows("Voice audio unavailable. The voice audio is missing: \(audio) is not in the session folder.",
                                                    in: view), "The player must say the audio is unavailable")
        try SettingsCheck.press("Delete session", in: view)
        view = try HistoryUI.view(app)
        try HistoryCheck.expect(page.detail?.session.id == page.sessions.first?.id && !page.sessions.contains { $0.id == voiced.id },
                                "Deleting the open session must move to the next one")
        try HistoryCheck.expect(app.settings?.toast.visibleText == "Session deleted" && app.settings?.toast.actionTitle == "Undo",
                                "Delete must offer Undo")
        try HistoryCheck.expect(FileManager.default.fileExists(atPath: voiced.folder.path), "The folder must stay until the Undo time passes")
        app.settings?.toast.runUndo()
        try HistoryCheck.expect(page.detail?.session.id == voiced.id, "Undo must bring the session back and reopen it")
        try SettingsCheck.press("Delete session", in: try HistoryUI.view(app))
        keeper.commitDeletion(voiced.id)
        try HistoryCheck.expect(FileManager.default.fileExists(atPath: voiced.folder.path) == false, "After the Undo time the folder must go")
        let video = page.sessions.first { $0.manifest?.video != nil }
        guard let video else { throw VoiceFailure(message: "No video session") }
        page.open(video.id)
        view = try HistoryUI.view(app)
        try HistoryCheck.expect(SettingsCheck.shows("Video · 1:12", in: view) && page.detail?.bar == nil,
                                "A video session must show its video with the voice inside it")
        try SettingsCheck.press("Show video in Finder", in: view)
        try HistoryCheck.expect(rig.revealed.last?.lastPathComponent == "video.mov", "The video must be reachable through Show in Finder")
        let broken = keeper.store.root.appendingPathComponent("broken", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        page.backToList()
        view = try HistoryUI.view(app)
        try HistoryCheck.expect(SettingsCheck.shows("Unreadable session", in: view), "An unreadable session must be listed")
        let brokenTime = HistoryPage.time(page.sessions.first { $0.id == "broken" }?.date ?? .now)
        try SettingsCheck.press("Delete session from \(brokenTime)", in: view)
        keeper.commitDeletion("broken")
        try HistoryCheck.expect(FileManager.default.fileExists(atPath: broken.path) == false, "An unreadable session must be deletable")
        try await checkDeletions(app, keeper: keeper, page: page)
        app.settings?.window.close()
    }

    private static func checkDeletions(_ app: AnnotateApp, keeper: HistoryKeeper, page: HistoryPage) async throws {
        guard let toast = app.settings?.toast else { throw VoiceFailure(message: "Settings has no toast") }
        let before = page.sessions.map(\.id)
        try HistoryCheck.expect(before.count == 3, "The delete check needs three sessions: \(before)")
        page.open(before[2])
        page.delete(before[2], reopen: true)
        try HistoryCheck.expect(page.detail?.session.id == before[1], "Deleting the oldest open session must move to the one before it")
        page.delete(before[1], reopen: true)
        try HistoryCheck.expect(toast.visibleText == "2 sessions deleted" && toast.actionTitle == "Undo", "The toast must count both deletions")
        toast.runUndo()
        try HistoryCheck.expect(page.sessions.map(\.id) == before && page.detail?.session.id == before[1],
                                "Undo after two deletions must bring both back")
        keeper.undoWindow = .seconds(2)
        page.delete(before[2], reopen: false)
        try await Task.sleep(for: .milliseconds(1200))
        page.delete(before[1], reopen: false)
        try await Task.sleep(for: .milliseconds(1200))
        try HistoryCheck.expect(keeper.pendingDeletions.count == 2, "A second deletion must keep the first one's Undo for as long as its own")
        toast.runUndo()
        try HistoryCheck.expect(page.sessions.map(\.id) == before, "Undo must still reach the first deletion")
        page.backToList()
        page.open(before[0])
        for id in before { page.delete(page.detail?.session.id ?? id, reopen: true) }
        try HistoryCheck.expect(page.detail == nil && page.sessions.isEmpty, "Deleting the last open session must return to the list")
        toast.runUndo()
        let view = try HistoryUI.view(app)
        app.showHistoryNotice(HistoryNotice(text: "Couldn’t write to the clipboard.", alert: true))
        try HistoryCheck.expect(toast.visibleText != nil && toast.actionTitle == nil, "The alert must show without an action")
        try SettingsCheck.press("Dismiss", in: view)
        try HistoryCheck.expect(toast.visibleText == nil, "An alert must close with Dismiss")
        app.showHistoryNotice(HistoryNotice(text: "Failed", action: "Retry", alert: true))
        try SettingsCheck.press("Dismiss", in: view)
        try HistoryCheck.expect(toast.visibleText == nil, "An alert with an action must close with Dismiss too")
    }

    static func checkViewer() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        rig.store = HistoryCheck.store(root)
        let app = rig.app(voice: false)
        app.installHistory()
        guard let keeper = app.history else { throw VoiceFailure(message: "History is missing") }
        defer { keeper.stop() }
        let shots = try [HistoryCheck.png(0.2), HistoryCheck.png(0.8)]
        app.showViewer(shots, 1)
        guard let viewer = app.viewer else { throw VoiceFailure(message: "The captures stack did not open the viewer") }
        try HistoryCheck.expect(viewer.isOpen && viewer.counter.stringValue == "Screenshot 2 of 2", "The viewer must open on the clicked capture")
        try HistoryCheck.expect(viewer.words.stringValue.isEmpty && viewer.wordsScroll.bounds.height == 0 && viewer.finder.isHidden && viewer.transcribe.isHidden,
                                "While recording the preview shows images only")
        _ = viewer.key(try VoiceCheck.key(UInt16(kVK_LeftArrow), ""))
        try HistoryCheck.expect(viewer.index == 0 && viewer.back.isEnabled == false, "← must step back and stop at the first image")
        _ = viewer.key(try VoiceCheck.key(UInt16(kVK_Escape), "\u{1b}"))
        try HistoryCheck.expect(viewer.isOpen == false, "Esc must close the viewer")
        try await keeper.store.save(try HistoryCheck.voiced(started: Date(timeIntervalSinceNow: -100)))
        guard let session = keeper.store.sessions().first else { throw VoiceFailure(message: "No stored session") }
        app.openStoredViewer(session, at: 1)
        try HistoryCheck.expect(viewer.words.stringValue == "here" && keeper.pinned == [session.id],
                                "The viewer must show the words said over the shown screenshot and hold the session")
        try HistoryCheck.expect(viewer.player?.position == 2.5, "Opening a screenshot must seek to its words: \(viewer.player?.position ?? -1)")
        viewer.back.press()
        try HistoryCheck.expect(viewer.words.stringValue == "old words" && viewer.player?.position == 0.5, "Back must show the previous words")
        viewer.bar?.track.scrub(toFraction: 0.9)
        try HistoryCheck.expect(viewer.index == 1, "Playing past a capture must show that screenshot")
        viewer.copy.press()
        try HistoryCheck.expect(HistoryUI.copied(rig).images == [keeper.store.image(session, 1)].compactMap { $0 }, "Copy image must copy the shown image")
        viewer.finder.press()
        try HistoryCheck.expect(rig.revealed.last == session.file("2.png"), "Show in Finder must reveal the shown screenshot")
        rig.keys.key = nil
        viewer.transcribe.press()
        try HistoryCheck.expect(viewer.toast.visibleText == "Transcribe again needs your OpenAI key.", "Viewer notices must show in the viewer")
        try SettingsCheck.press("Dismiss", in: viewer.toast)
        try HistoryCheck.expect(viewer.toast.visibleText == nil, "A viewer alert must close with Dismiss")
        viewer.close()
        try HistoryCheck.expect(keeper.pinned.isEmpty, "Closing the viewer must release the session")
        let long = HistoryUI.longTranscript
        try await keeper.store.save(try HistoryUI.unplaced(started: Date(timeIntervalSinceNow: -50)))
        guard let unplaced = keeper.store.sessions().first(where: { $0.title == "Unplaced" }) else { throw VoiceFailure(message: "No session") }
        app.openStoredViewer(unplaced, at: 1)
        try HistoryCheck.expect(viewer.words.stringValue == long, "Unplaced words must show whole, not as silence: \(viewer.words.stringValue)")
        guard let content = viewer.panel.contentView else { throw VoiceFailure(message: "The viewer has no content") }
        viewer.panel.setFrame(HistoryUI.viewerFrame([CGSize(width: 800, height: 500)], live: false), display: false)
        content.layoutSubtreeIfNeeded()
        let needed = viewer.words.sizeThatFits(NSSize(width: viewer.words.bounds.width, height: .greatestFiniteMagnitude)).height
        try HistoryCheck.expect(viewer.words.bounds.height >= needed && viewer.wordsScroll.bounds.height < needed
                                && viewer.picture.bounds.height > 300,
                                "A long transcript must scroll in full below the screenshot: words \(viewer.words.bounds.height) of \(needed), "
                                + "area \(viewer.wordsScroll.bounds.height), picture \(viewer.picture.bounds.height), viewer \(content.bounds.size)")
        viewer.close()
    }

    static func exportHistory(_ directory: String) async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        guard let keeper = app.history else { throw VoiceFailure(message: "History is missing") }
        defer { keeper.stop() }
        try await HistoryUI.render(app, to: directory, name: "history-empty")
        try await HistoryUI.seed(keeper.store)
        app.settings?.show(.general)
        try await HistoryUI.render(app, to: directory, name: "history")
        let page = try HistoryUI.page(app)
        let voiced = page.sessions[0]
        page.open(voiced.id)
        try await HistoryUI.render(app, to: directory, name: "history-session")
        rig.script.hold()
        keeper.transcribeAgain(voiced.id)
        try await HistoryUI.render(app, to: directory, name: "history-transcribing")
        rig.script.release()
        try await HistoryCheck.waitIdle(keeper)
        app.settings?.toast.dismiss()
        app.openStoredViewer(voiced, at: 0)
        if let viewer = app.viewer, let content = viewer.panel.contentView {
            viewer.panel.setFrame(HistoryUI.viewerFrame([CGSize(width: 900, height: 560)], live: false), display: false)
            await viewer.loading?.value
            try SettingsCheck.png(content, to: directory + "/viewer-history.png")
            viewer.close()
            app.showViewer(try [HistoryCheck.png(0.2, width: 1280, height: 800), HistoryCheck.png(0.7, width: 1280, height: 800)], 0)
            viewer.panel.setFrame(HistoryUI.viewerFrame([CGSize(width: 1280, height: 800)], live: true), display: false)
            await viewer.loading?.value
            try SettingsCheck.png(content, to: directory + "/viewer-live.png")
            viewer.close()
            try await keeper.store.save(try HistoryUI.unplaced(started: Date(timeIntervalSinceNow: -3000)))
            if let unplaced = keeper.store.sessions().first(where: { $0.title == "Unplaced" }) {
                app.openStoredViewer(unplaced, at: 1)
                viewer.panel.setFrame(HistoryUI.viewerFrame([CGSize(width: 900, height: 560)], live: false), display: false)
                await viewer.loading?.value
                try SettingsCheck.png(content, to: directory + "/viewer-unplaced.png")
                viewer.close()
                try keeper.store.remove(unplaced.id)
            }
        }
        app.showHistoryNotice(HistoryNotice(text: "Couldn’t copy: a screenshot of this session is missing from its folder.", alert: true))
        try await HistoryUI.render(app, to: directory, name: "history-alert")
        try SettingsCheck.press("Delete session", in: try HistoryUI.view(app))
        try await HistoryUI.render(app, to: directory, name: "history-deleted")
        keeper.commitDeletion(voiced.id)
        try await keeper.store.save(try HistoryCheck.session(started: Date(timeIntervalSinceNow: -40 * 24 * 3600), target: "Expired"))
        try FileManager.default.createDirectory(at: keeper.store.root.appendingPathComponent("broken", isDirectory: true),
                                                withIntermediateDirectories: true)
        app.settings?.show(.general)
        keeper.purge()
        try await HistoryUI.render(app, to: directory, name: "history-purge")
        app.settings?.window.close()
    }
}
