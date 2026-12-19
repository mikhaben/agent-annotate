@testable import AgentAnnotateKit
import AppKit
import VikyEngineCore

extension AnnotateApp {
    static func checkItemRemoval() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        let keeper = try JourneyCheck.unwrap(app.history)
        defer { keeper.stop() }
        let store = keeper.store
        let second = HistoryCheck.second
        let clip = root.appendingPathComponent("clip.mov")
        try await HistoryCheck.movie(at: clip)
        try await store.save(try HistoryCheck.session(
            started: .now, shots: 3, voice: [HistoryCheck.take(seconds: 4, transcript: "one two three", screenshot: 2, first: second / 2)],
            video: clip, instructions: "Fix these.", notes: VoiceCheck.notes("[1] one\n[2] two\n[3] three"),
            notesShots: [NotesShot(captured: second, kept: true), NotesShot(captured: 2 * second, kept: false),
                         NotesShot(captured: 3 * second, kept: true), NotesShot(captured: 4 * second, kept: true)]))
        try await store.save(try HistoryCheck.session(started: Date(timeIntervalSinceNow: -3600), target: "Other", shots: 1))
        let page = try HistoryUI.page(app)
        let id = page.sessions[0].id
        page.open(id)
        func press(_ label: String) throws { try SettingsCheck.press(label, in: try HistoryUI.view(app)) }
        func pressShot(_ number: Int) throws {
            try SettingsCheck.control("screenshot \(number)", in: try HistoryUI.view(app), as: ShotTile.self).showActions(true)
            try press("Delete image \(number)")
        }
        func manifest() throws -> SessionManifest { try JourneyCheck.unwrap(store.session(id)?.manifest) }
        func exists(_ name: String) throws -> Bool { FileManager.default.fileExists(atPath: try JourneyCheck.unwrap(store.session(id)).file(name).path) }
        let third = store.image(try JourneyCheck.unwrap(store.session(id)), 2)

        try pressShot(2)
        try await VoiceCheck.waitUntil("the second screenshot goes") { (try? manifest().screenshots) == ["1.png", "3.png"] }
        var now = try manifest()
        try HistoryCheck.expect(now.spokenNotes == VoiceCheck.notes("[1] one two\n[2] three")
                                && now.copiedText == "Fix these.\n\n" + VoiceCheck.notes("[1] one two\n[2] three"),
                                "Words must follow the screenshots that stay, got \(now.copiedText)")
        try HistoryCheck.expect(now.notesShots.map(\.kept) == [true, false, false, true] && now.voice.first?.screenshot == 1,
                                "Transcribing again must number the screenshots that stay")
        try await VoiceCheck.waitUntil("its file goes to the Trash") { (try? exists("2.png")) == false }
        let stored = try JourneyCheck.unwrap(store.session(id))
        try HistoryCheck.expect(store.image(stored, 1) == third && app.settings?.toast.visibleText == nil,
                                "The next screenshot must take its place, with no notice")
        let tiles = VoiceCheck.subviews(of: try HistoryUI.view(app)).compactMap { $0 as? ShotTile }
        try HistoryCheck.expect(tiles.map(\.number) == [1, 2], "The page must show the two that stay, got \(tiles.map(\.number))")

        try press("Delete video")
        try await VoiceCheck.waitUntil("the video goes") { (try? exists("video.mov")) == false && (try? manifest().video) == .some(nil) }
        try pressShot(1)
        try await VoiceCheck.waitUntil("the first screenshot goes") { (try? exists("1.png")) == false }
        now = try manifest()
        try HistoryCheck.expect(now.screenshots == ["3.png"] && now.spokenNotes == VoiceCheck.notes("one two three"),
                                "One screenshot left needs no numbers, got \(now.spokenNotes)")
        try press("Delete voice and text")
        try await VoiceCheck.waitUntil("the words go") { (try? exists("voice-1.m4a")) == false }
        now = try manifest()
        try HistoryCheck.expect(!now.hasVoice && now.copiedText.isEmpty && now.instructions.isEmpty && now.contents == "1 screenshot",
                                "Deleting the words must leave the screenshot, got \(now.contents)")

        try pressShot(1)
        try await VoiceCheck.waitUntil("the emptied session goes") { !page.sessions.contains { $0.id == id } }
        try HistoryCheck.expect(app.settings?.toast.visibleText == "Session deleted" && page.detail?.session.title == "Other",
                                "Deleting the last item must delete the session and open the next one")
        app.settings?.toast.runUndo()
        try HistoryCheck.expect(page.detail?.session.id == id && (try manifest()).screenshots == ["3.png"] && (try exists("3.png")),
                                "Undo must bring the session back with its last item")
        page.delete(id, reopen: false)
        keeper.commitDeletions()
        try HistoryCheck.expect(store.session(id) == nil, "The emptied session must leave the disk")

        let missing = try await store.remove(.screenshot("9.png"), from: page.sessions[0].id)
        guard case .missing = missing else { throw VoiceFailure(message: "An item that is already gone must change nothing") }
        app.settings?.window.close()
    }

    static func checkItemRemovalWhileTranscribing() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let reply = TranscriptScript.Reply.words([WordTiming(word: "late", start: 0.8, end: 1)])
        let rig = try VoiceRig(replies: [reply, reply])
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        let keeper = try JourneyCheck.unwrap(app.history)
        defer { keeper.stop() }
        let store = keeper.store
        try await store.save(try HistoryCheck.voiced(started: .now))
        let page = try HistoryUI.page(app)
        let id = page.sessions[0].id
        page.open(id)
        func manifest() throws -> SessionManifest { try JourneyCheck.unwrap(store.session(id)?.manifest) }

        rig.script.hold()
        keeper.transcribeAgain(id)
        let first = try JourneyCheck.unwrap(try manifest().screenshots.first)
        await page.remove(.screenshot(first), from: id).value
        let shortened = try manifest()
        rig.script.release()
        try await HistoryCheck.waitIdle(keeper)
        try HistoryCheck.expect(!shortened.screenshots.contains(first) && (try manifest()) == shortened,
                                "A transcription that was running must not bring a deleted screenshot back")
        try HistoryCheck.expect(app.settings?.toast.actionTitle == "Retry", "The unused transcript must offer Retry")
        app.settings?.toast.dismiss()

        rig.script.hold()
        keeper.transcribeAgain(id)
        await page.remove(.words, from: id).value
        try HistoryCheck.expect(keeper.transcribing.isEmpty, "Deleting the words must stop their transcription")
        rig.script.release()
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(10)) }
        try HistoryCheck.expect(!(try manifest().hasVoice) && (try manifest().spokenNotes.isEmpty) && app.settings?.toast.visibleText == nil,
                                "Deleted words must stay deleted, with no notice")
        app.settings?.window.close()
    }

    private static func holdMainThread() { Thread.sleep(forTimeInterval: 1) }

    static func checkItemRemovalDuringSave() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root) { try FileManager.default.removeItem(at: $0) }
        let started = Date.now
        try await store.save(try HistoryCheck.session(started: started, shots: 3))
        let id = try JourneyCheck.unwrap(store.sessions().first?.id)
        let removing = Task { try await store.remove(.screenshot("2.png"), from: id) }
        let saving = Task { try await store.save(try HistoryCheck.session(started: started, target: "Again", shots: 3)) }
        await Task.yield()
        holdMainThread()
        _ = try await removing.value
        try await saving.value
        let saved = try JourneyCheck.unwrap(store.session(id))
        let names = try JourneyCheck.unwrap(saved.manifest).screenshots
        try HistoryCheck.expect(saved.title == "Again" && names.count == 3
                                && names.allSatisfy { FileManager.default.fileExists(atPath: saved.file($0).path) },
                                "Deleting an item must not take a file of the save that follows it")

        var refuses = true
        let stubborn = SessionStore(root: root) { url in
            if refuses { throw VoiceFailure(message: "The Trash is full") }
            try FileManager.default.removeItem(at: url)
        }
        func left() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(SessionStore.deletedPrefix) }
        }
        do {
            _ = try await stubborn.remove(.screenshot("1.png"), from: id)
            throw VoiceFailure(message: "A file that can't reach the Trash must be reported")
        } catch let failure as HistorySaveFailure {
            try HistoryCheck.expect(failure.reason.hasPrefix("1.png could not go to the Trash"), "The alert must name the file, got \(failure.reason)")
        }
        try HistoryCheck.expect(stubborn.session(id)?.manifest?.screenshots == ["2.png", "3.png"] && (try left()).count == 1,
                                "A refused file must leave the session and wait for the next launch")
        refuses = false
        try HistoryCheck.expect(stubborn.recover() == nil && (try left()).isEmpty, "The next launch must finish the deletion")
    }
}
