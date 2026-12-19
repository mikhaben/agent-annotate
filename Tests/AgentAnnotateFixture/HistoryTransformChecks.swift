@testable import AgentAnnotateKit
import AppKit
import Carbon
import VikyEngineCore

@MainActor
enum HistoryTransform {
    static let raw = VoiceCheck.notes("[1] um the row jumps\n[2] make it uh red")
    static let cleaned = VoiceCheck.notes("[1] The row jumps.\n[2] Make it red.")
    static let heard = VoiceCheck.notes("[1] first look.\n[2] second")
    static let typed = "Fix both in the Today view."

    static let reply = TranscriptScript.Reply.words([
        WordTiming(word: "first", start: 0.8, end: 1), WordTiming(word: "look.", start: 1.1, end: 1.3),
        WordTiming(word: "second", start: 2.6, end: 2.9),
    ])

    static func session(started: Date = Date(timeIntervalSinceNow: -300)) throws -> FinishedSession {
        var session = try HistoryCheck.session(
            started: started, voice: [HistoryCheck.take(seconds: 4, transcript: "um the row jumps make it uh red", screenshot: 0,
                                                        first: HistoryCheck.second / 2)],
            instructions: typed, notes: cleaned,
            notesShots: [NotesShot(captured: HistoryCheck.second, kept: true), NotesShot(captured: 3 * HistoryCheck.second, kept: true)])
        session.originalNotes = raw
        return session
    }

    static func tagged(_ rig: VoiceRig, _ tag: String) {
        rig.textReply = { request in (200, VoiceRig.chat("\(tag)(\(VoiceRig.userText(request)))")) }
    }

    static func refused(_ rig: VoiceRig) {
        rig.textReply = { _ in (500, VoiceRig.error("The model is overloaded")) }
    }

    static func openMenu(_ app: AnnotateApp) throws -> TranscribeButton {
        let button = try SettingsCheck.control("Transcribe again", in: try HistoryUI.view(app), as: TranscribeButton.self)
        button.press()
        return button
    }

    static func labels(_ button: TranscribeButton) -> [String] { button.options.map(\.label) }

    static func renderMenu(_ button: TranscribeButton, over view: NSView, to path: String) throws {
        guard let window = view.window, let panel = button.panel, let menu = panel.contentView,
              let base = view.bitmapImageRepForCachingDisplay(in: view.bounds),
              let top = menu.bitmapImageRepForCachingDisplay(in: menu.bounds) else {
            throw VoiceFailure(message: "The open menu could not be rendered")
        }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: base)
        menu.cacheDisplay(in: menu.bounds, to: top)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: base)
        top.draw(in: panel.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY), from: .zero, operation: .sourceOver,
                 fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = base.representation(using: .png, properties: [:]) else { throw VoiceFailure(message: "No PNG of the menu") }
        try png.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

extension AnnotateApp {
    static func checkHistoryTransformations() async throws {
        try await checkBothNotesKept()
        try await checkNotesSwitch()
        try await checkTranscribeMenu()
        try await checkTranscribeAndTransform()
        try await checkTransformFailsAfterTranscribing()
        try await checkTransformRetryAfterChange()
        try await checkBrokenTransformationsInHistory()
    }

    private static func checkBothNotesKept() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryCheck.store(root)
        try await store.save(try HistoryTransform.session())
        let saved = try JourneyCheck.unwrap(store.sessions().first)
        var manifest = try JourneyCheck.unwrap(saved.manifest)
        try HistoryCheck.expect(manifest.originalNotes == HistoryTransform.raw && manifest.spokenNotes == HistoryTransform.cleaned,
                                "A transformed session must keep its original notes, got \(manifest.originalNotes ?? "nil")")
        _ = try await store.remove(.screenshot("1.png"), from: saved.id)
        manifest = try JourneyCheck.unwrap(store.session(saved.id)?.manifest)
        try HistoryCheck.expect(manifest.originalNotes == VoiceCheck.notes("um the row jumps make it uh red")
                                && manifest.spokenNotes == VoiceCheck.notes("The row jumps. Make it red."),
                                "Deleting a screenshot must renumber both versions, got \(manifest.originalNotes ?? "nil")")
        _ = try await store.remove(.words, from: saved.id)
        manifest = try JourneyCheck.unwrap(store.session(saved.id)?.manifest)
        try HistoryCheck.expect(manifest.originalNotes == nil && manifest.spokenNotes.isEmpty,
                                "Deleting the words must delete both versions")
    }

    private static func checkNotesSwitch() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        let keeper = try JourneyCheck.unwrap(app.history)
        defer { keeper.stop() }
        try await keeper.store.save(try HistoryTransform.session())
        let page = try HistoryUI.page(app)
        let session = page.sessions[0]
        let original = HistoryTransform.typed + "\n\n" + HistoryTransform.raw
        let transformed = HistoryTransform.typed + "\n\n" + HistoryTransform.cleaned
        page.open(session.id)
        let view = try HistoryUI.view(app)
        func copied(_ label: String) throws -> String? {
            try SettingsCheck.press(label, in: view)
            return HistoryUI.copied(rig).text
        }
        try HistoryCheck.expect(SettingsCheck.shows("The row jumps.", in: view) && !SettingsCheck.shows("um the row jumps", in: view)
                                && (try copied("Copy text")) == transformed, "The page must start on the transformed notes")
        try SettingsCheck.press("Original", in: view)
        try HistoryCheck.expect(SettingsCheck.shows("um the row jumps", in: view) && !SettingsCheck.shows("The row jumps.", in: view),
                                "Original must show the words as they were heard")
        try HistoryCheck.expect(try copied("Copy text") == original, "Copy text must copy the version on screen")
        try HistoryCheck.expect(try copied("Copy session") == transformed, "Copy session must keep giving what was copied")
        page.refresh()
        try HistoryCheck.expect(SettingsCheck.shows("um the row jumps", in: view), "A refresh must keep the chosen version")
        try SettingsCheck.press("Show image 2", in: view)
        try HistoryCheck.expect(app.viewer?.isOpen == true && app.viewer?.index == 1, "The numbers must still open their screenshot")
        app.viewer?.close()
        try SettingsCheck.press("Transformed", in: view)
        try HistoryCheck.expect(try copied("Copy text") == transformed, "Transformed must bring the transformed notes back")
        page.backToList()
        try HistoryCheck.expect(try copied("Copy session from \(HistoryPage.time(session.date))") == transformed,
                                "A row's Copy must keep giving what was copied")

        let file = session.file(SessionManifest.fileName)
        var stored = try JourneyCheck.unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        try HistoryCheck.expect(stored.removeValue(forKey: "originalNotes") != nil, "session.json must hold the original notes")
        try JSONSerialization.data(withJSONObject: stored).write(to: file)
        page.refresh()
        page.open(session.id)
        try HistoryCheck.expect(page.detail != nil && SettingsCheck.shows("The row jumps.", in: view)
                                && (try? SettingsCheck.control("Original", in: view, as: Segment.self)) == nil,
                                "A session saved before both versions were kept must open and show its one version")
        app.settings?.window.close()
    }

    private static func checkTranscribeMenu() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig(replies: [HistoryTransform.reply, HistoryTransform.reply])
        defer { rig.finish() }
        HistoryTransform.tagged(rig, "new")
        let app = HistoryCheck.app(rig, root: root)
        let keeper = try JourneyCheck.unwrap(app.history)
        defer { keeper.stop() }
        try await keeper.store.save(try HistoryTransform.session())
        let page = try HistoryUI.page(app)
        let id = page.sessions[0].id
        page.open(id)
        var button = try HistoryTransform.openMenu(app)
        try HistoryCheck.expect(!button.isOpen && keeper.transcribing[id] != nil,
                                "Without transformations Transcribe again must act at once")
        try await HistoryCheck.waitIdle(keeper)
        try HistoryCheck.expect(keeper.store.session(id)?.manifest?.originalNotes == nil && rig.textRequests.isEmpty,
                                "A plain transcript must leave one version and send no text")
        app.settings?.toast.runUndo()
        try await VoiceCheck.waitUntil("Undo is written") { keeper.store.session(id)?.manifest?.originalNotes == HistoryTransform.raw }

        try TransformCheck.store([TransformCheck.spelling], in: rig)
        page.refresh()
        button = try HistoryTransform.openMenu(app)
        try HistoryCheck.expect(button.isOpen && keeper.transcribing.isEmpty
                                && HistoryTransform.labels(button) == ["Transcribe", "Transcribe and transform"],
                                "With transformations Transcribe again must offer both, got \(HistoryTransform.labels(button))")
        button.keyDown(with: try VoiceCheck.escape())
        try HistoryCheck.expect(!button.isOpen && page.detail != nil && keeper.transcribing.isEmpty, "Esc must close only the menu")
        button.press()
        button.keyDown(with: try VoiceCheck.enter())
        try await HistoryCheck.waitIdle(keeper)
        let plain = try JourneyCheck.unwrap(keeper.store.session(id)?.manifest)
        try HistoryCheck.expect(plain.spokenNotes == HistoryTransform.heard && plain.originalNotes == nil && rig.textRequests.isEmpty,
                                "Transcribe must replace both versions with the new words and send no text")

        app.openStoredViewer(page.sessions[0], at: 0)
        let viewer = try JourneyCheck.unwrap(app.viewer)
        viewer.transcribe.press()
        let menu = try JourneyCheck.unwrap(viewer.transcribe.panel)
        try HistoryCheck.expect(HistoryTransform.labels(viewer.transcribe) == ["Transcribe", "Transcribe and transform"],
                                "The viewer must offer the same two choices")
        try HistoryCheck.expect(!viewer.clicked(in: menu, at: .zero) && viewer.isOpen, "A click in the menu must not close the viewer")
        let escape = try VoiceCheck.escape()
        try HistoryCheck.expect(!viewer.key(escape) && viewer.isOpen, "Esc must reach the open menu first")
        viewer.transcribe.keyDown(with: escape)
        try HistoryCheck.expect(!viewer.transcribe.isOpen && viewer.key(escape) && !viewer.isOpen, "The next Esc must close the viewer")
        app.openStoredViewer(page.sessions[0], at: 0)
        viewer.transcribe.press()
        viewer.close()
        try HistoryCheck.expect(!viewer.transcribe.isOpen, "Closing the viewer must close its menu")
        app.settings?.window.close()
    }

    private static func checkTranscribeAndTransform() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig(replies: [HistoryTransform.reply])
        defer { rig.finish() }
        HistoryTransform.tagged(rig, "new")
        try TransformCheck.store([TransformCheck.spelling], in: rig)
        let app = HistoryCheck.app(rig, root: root)
        let keeper = try JourneyCheck.unwrap(app.history)
        defer { keeper.stop() }
        try await keeper.store.save(try HistoryTransform.session())
        let page = try HistoryUI.page(app)
        let id = page.sessions[0].id
        let before = try JourneyCheck.unwrap(page.sessions[0].manifest)
        page.open(id)
        rig.script.hold()
        rig.holdingText = true
        try HistoryTransform.openMenu(app).choose(TranscribeButton.transforming)
        let view = try HistoryUI.view(app)
        try HistoryCheck.expect(SettingsCheck.shows("Transcribing again with OpenAI · GPT Transcribe…", in: view),
                                "The page must say it is transcribing first")
        rig.keys.key = "sk-changed-later"
        try TransformCheck.store([TransformCheck.bullets], in: rig)
        rig.script.release()
        try await VoiceCheck.waitUntil("the transformation is sent") { rig.textRequests.count == 1 }
        try HistoryCheck.expect(SettingsCheck.shows("Transforming…", in: view)
                                && keeper.store.session(id)?.manifest?.spokenNotes == HistoryTransform.heard,
                                "The new transcript must be saved before its transformation runs")
        rig.releaseText()
        try await HistoryCheck.waitIdle(keeper)
        let after = try JourneyCheck.unwrap(keeper.store.session(id)?.manifest)
        let notes = VoiceCheck.notes("[1] new(first look.)\n[2] new(second)")
        try HistoryCheck.expect(after.originalNotes == HistoryTransform.heard && after.spokenNotes == notes
                                && after.copiedText == HistoryTransform.typed + "\n\n" + notes,
                                "Both versions of the new transcript must be kept, got \(after.spokenNotes)")
        try HistoryCheck.expect(rig.textRequests.allSatisfy { VoiceRig.bearer($0) == fixtureKey
                                    && VoiceRig.systemText($0).contains("Correct spelling") },
                                "The run must use the key and the list from the moment it was started")
        try HistoryCheck.expect(SettingsCheck.shows("new(first look.)", in: view) && app.settings?.toast.actionTitle == "Undo",
                                "The page must show the transformed words and offer Undo")
        app.settings?.toast.runUndo()
        try await VoiceCheck.waitUntil("Undo is written") { keeper.store.session(id)?.manifest?.spokenNotes != notes }
        try HistoryCheck.expect(keeper.store.session(id)?.manifest == before, "Undo must restore the whole earlier session")
        app.settings?.window.close()
    }

    private static func checkTransformFailsAfterTranscribing() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig(replies: [HistoryTransform.reply, HistoryTransform.reply])
        defer { rig.finish() }
        HistoryTransform.refused(rig)
        try TransformCheck.store([TransformCheck.spelling], in: rig)
        let app = HistoryCheck.app(rig, root: root)
        let keeper = try JourneyCheck.unwrap(app.history)
        defer { keeper.stop() }
        try await keeper.store.save(try HistoryTransform.session())
        let page = try HistoryUI.page(app)
        let id = page.sessions[0].id
        let before = try JourneyCheck.unwrap(page.sessions[0].manifest)
        page.open(id)
        try HistoryTransform.openMenu(app).choose(TranscribeButton.transforming)
        try await HistoryCheck.waitIdle(keeper)
        let toast = try JourneyCheck.unwrap(app.settings?.toast)
        let failed = try JourneyCheck.unwrap(keeper.store.session(id)?.manifest)
        try HistoryCheck.expect(failed.spokenNotes == HistoryTransform.heard && failed.originalNotes == nil
                                && failed.copiedText == HistoryTransform.typed + "\n\n" + HistoryTransform.heard,
                                "A failed transformation must keep the new transcript, got \(failed.spokenNotes)")
        try HistoryCheck.expect(toast.visibleText == "Transformation 1 failed: OpenAI returned HTTP 500: The model is overloaded. "
                                + "The transcript is saved untransformed." && toast.actionTitle == "Retry",
                                "The failure must give the reason and offer Retry, got \(toast.visibleText ?? "nothing")")
        toast.runUndo()
        try await HistoryCheck.waitIdle(keeper)
        try HistoryCheck.expect(toast.actionTitle == "Retry" && keeper.store.session(id)?.manifest == failed,
                                "A second failure must change nothing and offer Retry again")
        HistoryTransform.tagged(rig, "late")
        toast.runUndo()
        try await HistoryCheck.waitIdle(keeper)
        let retried = try JourneyCheck.unwrap(keeper.store.session(id)?.manifest)
        try HistoryCheck.expect(rig.script.received.count == 1 && retried.originalNotes == HistoryTransform.heard
                                && retried.spokenNotes == VoiceCheck.notes("[1] late(first look.)\n[2] late(second)"),
                                "Retry must run only the transformation, \(rig.script.received.count) transcriptions were sent")
        toast.runUndo()
        try await VoiceCheck.waitUntil("Undo is written") { keeper.store.session(id)?.manifest != retried }
        try HistoryCheck.expect(keeper.store.session(id)?.manifest == before, "Undo after Retry must restore the whole earlier session")
        try HistoryCheck.expect(toast.undo.isHidden, "One Undo is enough after a run that worked")
        HistoryTransform.refused(rig)
        try HistoryTransform.openMenu(app).choose(TranscribeButton.transforming)
        try await HistoryCheck.waitIdle(keeper)
        try HistoryCheck.expect(!toast.undo.isHidden && keeper.store.session(id)?.manifest != before,
                                "A failed transformation must offer Undo beside Retry")
        toast.undo.onPress?()
        try await VoiceCheck.waitUntil("Undo is written") { keeper.store.session(id)?.manifest == before }
        app.settings?.window.close()
    }

    private static func checkTransformRetryAfterChange() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig(replies: [HistoryTransform.reply])
        defer { rig.finish() }
        HistoryTransform.tagged(rig, "new")
        try TransformCheck.store([TransformCheck.spelling], in: rig)
        let app = HistoryCheck.app(rig, root: root)
        let keeper = try JourneyCheck.unwrap(app.history)
        defer { keeper.stop() }
        try await keeper.store.save(try HistoryTransform.session())
        let page = try HistoryUI.page(app)
        let id = page.sessions[0].id
        page.open(id)
        rig.holdingText = true
        try HistoryTransform.openMenu(app).choose(TranscribeButton.transforming)
        try await VoiceCheck.waitUntil("the transformation is sent") { rig.textRequests.count == 1 }
        await page.remove(.screenshot("1.png"), from: id).value
        let shortened = try JourneyCheck.unwrap(keeper.store.session(id)?.manifest)
        rig.releaseText()
        try await HistoryCheck.waitIdle(keeper)
        let toast = try JourneyCheck.unwrap(app.settings?.toast)
        try HistoryCheck.expect(keeper.store.session(id)?.manifest == shortened && toast.actionTitle == "Retry",
                                "A session that changed while transforming must stay as it is and offer Retry")
        toast.runUndo()
        try await HistoryCheck.waitIdle(keeper)
        let retried = try JourneyCheck.unwrap(keeper.store.session(id)?.manifest)
        try HistoryCheck.expect(retried.originalNotes == VoiceCheck.notes("first look. second")
                                && retried.spokenNotes == VoiceCheck.notes("new(first look. second)"),
                                "Retry must transform the session as it is now, got \(retried.spokenNotes)")
        toast.runUndo()
        try await VoiceCheck.waitUntil("Undo is written") { keeper.store.session(id)?.manifest != retried }
        try HistoryCheck.expect(keeper.store.session(id)?.manifest == shortened,
                                "Undo must not bring back a session that names a deleted screenshot")

        rig.script.hold()
        rig.holdingText = true
        keeper.transcribeAgain(id, transforming: true)
        await page.remove(.words, from: id).value
        rig.script.release()
        rig.releaseText()
        try await VoiceCheck.quiet()
        try HistoryCheck.expect(keeper.transcribing.isEmpty && keeper.store.session(id)?.manifest?.spokenNotes.isEmpty == true,
                                "Deleted words must stay deleted")
        app.settings?.window.close()
    }

    private static func checkBrokenTransformationsInHistory() async throws {
        let mistral = Transformation(instruction: "Shorten", provider: .mistral, model: "mistral-small-latest")
        let unknown = #"[{"instruction":"Shorten","provider":"futurelab","model":"future-1"}]"#
        for (list, reason) in [
            (try JSONEncoder().encode([mistral]), "Transformation 1 failed: no Mistral key is saved."),
            (Data(unknown.utf8), "Transformation 1 failed: “futurelab” is not a provider this version knows."),
            (Data("[{\"instruction\": 7}]".utf8), "The saved transformations could not be read. Delete them in Settings → Transformations."),
        ] {
            let root = try HistoryCheck.root()
            defer { try? FileManager.default.removeItem(at: root) }
            let rig = try VoiceRig(replies: [HistoryTransform.reply])
            defer { rig.finish() }
            rig.defaults.set(list, forKey: AnnotateApp.transformationsDefaultsKey)
            let app = HistoryCheck.app(rig, root: root)
            let keeper = try JourneyCheck.unwrap(app.history)
            defer { keeper.stop() }
            try await keeper.store.save(try HistoryTransform.session())
            let page = try HistoryUI.page(app)
            page.open(page.sessions[0].id)
            try HistoryTransform.openMenu(app).choose(TranscribeButton.transforming)
            try await HistoryCheck.waitIdle(keeper)
            try HistoryCheck.expect(app.settings?.toast.visibleText == reason + " The transcript is saved untransformed."
                                    && rig.textRequests.isEmpty
                                    && keeper.store.session(page.sessions[0].id)?.manifest?.spokenNotes == HistoryTransform.heard,
                                    "A list that cannot run must fail with its reason, got \(app.settings?.toast.visibleText ?? "nothing")")
            app.settings?.window.close()
        }
    }

    static func exportHistoryTransformations(_ directory: String) async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig(replies: [HistoryTransform.reply])
        defer { rig.finish() }
        HistoryTransform.refused(rig)
        try TransformCheck.store([TransformCheck.spelling], in: rig)
        let app = HistoryCheck.app(rig, root: root)
        let keeper = try JourneyCheck.unwrap(app.history)
        defer { keeper.stop() }
        try await keeper.store.save(try HistoryTransform.session())
        let page = try HistoryUI.page(app)
        let session = page.sessions[0]
        page.open(session.id)
        try await HistoryUI.render(app, to: directory, name: "history-transformed")
        try SettingsCheck.press("Original", in: try HistoryUI.view(app))
        try await HistoryUI.render(app, to: directory, name: "history-original")
        let button = try HistoryTransform.openMenu(app)
        let frame = try JourneyCheck.unwrap(app.settings?.window.contentView?.superview)
        try HistoryTransform.renderMenu(button, over: frame, to: directory + "/settings-history-transcribe-menu.png")
        rig.holdingText = true
        button.choose(TranscribeButton.transforming)
        try await VoiceCheck.waitUntil("the transformation is sent") { rig.textRequests.count == 1 }
        try await HistoryUI.render(app, to: directory, name: "history-transforming")
        rig.releaseText()
        try await HistoryCheck.waitIdle(keeper)
        try await HistoryUI.render(app, to: directory, name: "history-transform-failed")
        app.openStoredViewer(session, at: 0)
        let viewer = try JourneyCheck.unwrap(app.viewer)
        let content = try JourneyCheck.unwrap(viewer.panel.contentView)
        viewer.panel.setFrame(HistoryUI.viewerFrame([CGSize(width: 900, height: 560)], live: false), display: false)
        content.layoutSubtreeIfNeeded()
        await viewer.loading?.value
        viewer.transcribe.press()
        try HistoryTransform.renderMenu(viewer.transcribe, over: content, to: directory + "/viewer-transcribe-menu.png")
        viewer.close()
        app.settings?.window.close()
    }
}
