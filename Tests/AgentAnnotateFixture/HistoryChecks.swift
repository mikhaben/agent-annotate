@testable import AgentAnnotateKit
import AppKit
import AVFoundation
import VikyEngineCore

struct FailingTranscriber: STTEngine {
    let failure: EngineFailure
    let id = ModuleID(rawValue: "failing")
    let capabilities = STTCapabilities(streaming: false, wantsSampleRate: 16_000)

    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) {}

    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        AsyncThrowingStream { $0.finish(throwing: failure) }
    }
}

@MainActor
enum HistoryCheck {
    static let expect = VoiceCheck.expect
    static let second: UInt64 = 1_000_000_000

    static func root() throws -> URL {
        let root = URL(fileURLWithPath: "build/history-fixture-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func store(_ root: URL) -> SessionStore {
        let store = SessionStore(root: root.appendingPathComponent("Sessions", isDirectory: true)) {
            try FileManager.default.removeItem(at: $0)
        }
        store.measureVideo = { _ in 72 }
        return store
    }

    static func png(_ shade: CGFloat, width: Int = 320, height: Int = 200) throws -> Data {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw VoiceFailure(message: "Could not allocate a synthetic screenshot")
        }
        context.setFillColor(CGColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: shade, green: 0.3, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: width / 8, y: height / 3, width: width / 2, height: height / 6))
        context.setStrokeColor(CGColor(red: 1, green: 0.42, blue: 0.29, alpha: 1))
        context.setLineWidth(4)
        context.stroke(CGRect(x: width / 10, y: height / 4, width: width * 6 / 10, height: height / 3))
        guard let image = context.makeImage() else { throw VoiceFailure(message: "Could not render a synthetic screenshot") }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw VoiceFailure(message: "Could not encode a synthetic screenshot")
        }
        return data
    }

    static func session(started: Date, minutes: Double = 2, target: String = "Today", shots: Int = 2,
                        voice: [FinishedSession.VoiceTake] = [], video: URL? = nil, instructions: String = "",
                        notes: String = "", copied: String? = nil, notesShots: [NotesShot] = []) throws -> FinishedSession {
        let images = try (0..<shots).map { try png(CGFloat($0 + 1) / CGFloat(shots + 1)) }
        var session = FinishedSession(startedAt: started, finishedAt: started.addingTimeInterval(minutes * 60), target: target,
                                      copiedText: copied ?? SpokenNotes.join(instructions: instructions, notes: notes.isEmpty ? nil : notes),
                                      instructions: instructions, spokenNotes: notes, screenshots: images, video: video,
                                      voice: voice, voiceProvider: voice.isEmpty ? nil : "openai",
                                      voiceModel: voice.isEmpty ? nil : "gpt-transcribe")
        session.notesShots = notesShots
        return session
    }

    static func take(seconds: Double, transcript: String?, screenshot: Int?, first: UInt64?) -> FinishedSession.VoiceTake {
        var take = FinishedSession.VoiceTake(samples: speech(seconds, frequency: 0.07), sampleRate: 16_000,
                                             transcript: transcript, screenshot: screenshot)
        take.timing = TakeTiming(firstSample: first, observedOffset: first == nil ? nil : 0)
        return take
    }

    static func voiced(started: Date, target: String = "Today") throws -> FinishedSession {
        try session(started: started, target: target, voice: [take(seconds: 4, transcript: "old words here", screenshot: 0, first: second / 2)],
                    instructions: "Fix both in the Today view.", notes: VoiceCheck.notes("[1] old words\n[2] here"),
                    notesShots: [NotesShot(captured: second, kept: true), NotesShot(captured: 3 * second, kept: true)])
    }

    static func movie(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 32, AVVideoHeightKey: 32,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 32, 32, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess, let buffer,
              writer.canAdd(input) else { throw VoiceFailure(message: "Could not allocate a synthetic movie frame") }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let pixels = CVPixelBufferGetBaseAddress(buffer) { memset(pixels, 90, CVPixelBufferGetDataSize(buffer)) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? VoiceFailure(message: "Could not start a synthetic movie") }
        writer.startSession(atSourceTime: .zero)
        guard adaptor.append(buffer, withPresentationTime: .zero) else {
            writer.cancelWriting()
            throw writer.error ?? VoiceFailure(message: "Could not write a synthetic movie frame")
        }
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 30))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? VoiceFailure(message: "Could not finish a synthetic movie") }
    }

    static func app(_ rig: VoiceRig, root: URL) -> AnnotateApp {
        rig.store = store(root)
        let app = rig.app(voice: false)
        app.installHistory()
        return app
    }

    static func waitIdle(_ keeper: HistoryKeeper) async throws {
        try await VoiceCheck.waitUntil("Transcribe again settles") { keeper.transcribing.isEmpty }
    }
}

extension AnnotateApp {
    static func checkHistory() async throws {
        try checkManifestParsing()
        try await checkStoreSave()
        try await checkSaveOffMain()
        try await checkCrashRecovery()
        try await checkSavedAgain()
        try await checkStoreFailures()
        try await checkUnreadable()
        try await checkRetention()
        try await checkTranscribeAgain()
        try await checkHistoryPage()
        try await checkHistoryList()
        try await checkSessionDetail()
        try await checkItemRemoval()
        try await checkItemRemovalWhileTranscribing()
        try await checkItemRemovalDuringSave()
        try await checkViewer()
        try await checkHistoryTransformations()
        print("History store, replace, off-main save, crash recovery, saved again, failure, unreadable, retention, page, long list, detail, deleting items one by one, viewer, Transcribe again and both versions of transformed notes checks passed")
    }

    private static func checkManifestParsing() throws {
        let lines = SpokenLine.subtitles(VoiceCheck.notes("Lead in\n[1] first shot\n[2] second\n[1] back again"), shots: 2)
        try HistoryCheck.expect(lines == ["Lead in first shot back again", "second"],
                                "Subtitles must tie each [n] line to screenshot n and the lead-in to the first screenshot: \(lines)")
        let unplaced = SpokenLine.subtitles(VoiceCheck.notes("The whole take\nand a second one"), shots: 3)
        try HistoryCheck.expect(unplaced == [String](repeating: "The whole take\nand a second one", count: 3),
                                "Words without a screenshot label must show whole on every screenshot: \(unplaced)")
        let mixed = SpokenLine.subtitles(VoiceCheck.notes("[1] first shot\nSomewhere"), shots: 2)
        try HistoryCheck.expect(mixed.last == "[1] first shot\nSomewhere",
                                "A screenshot without words of its own must show the whole transcript while some words are unplaced: \(mixed)")
        try HistoryCheck.expect(SpokenLine.subtitles(VoiceCheck.notes("[1] only"), shots: 2) == ["only", ""],
                                "When every word is placed, a screenshot without words must stay empty")
        try HistoryCheck.expect(SessionManifest.clock(72.9) == "1:12", "Durations must read m:ss")
        var manifest = SessionManifest(startedAt: .now, finishedAt: .now, target: "T", copiedText: "", instructions: "Hi",
                                       spokenNotes: "", screenshots: ["1.png"], video: "video.mov", videoSeconds: 72, voice: [],
                                       voiceProvider: nil, voiceModel: nil, notesShots: [])
        try HistoryCheck.expect(manifest.contents == "1 screenshot · Video 1:12 · Text", "Row contents must list what the session holds: \(manifest.contents)")
        manifest.voice = [SessionManifest.Take(file: "voice-1.m4a", seconds: 38, transcript: "x", screenshot: 0)]
        manifest.video = nil
        try HistoryCheck.expect(manifest.contents == "1 screenshot · Voice 0:38", "Voice sessions must show the voice length: \(manifest.contents)")
        manifest.voice[0].transcript = nil
        try HistoryCheck.expect(manifest.contents == "1 screenshot · Voice not transcribed", "An untranscribed take must say so in its row")
        let second = HistoryCheck.second
        manifest.voice = [SessionManifest.Take(file: "voice-1.m4a", seconds: 10, transcript: "a", screenshot: 0,
                                               firstSample: second, observedOffset: 0),
                          SessionManifest.Take(file: "voice-2.m4a", seconds: 10, transcript: "b", screenshot: 1,
                                               firstSample: 30 * second, observedOffset: 0)]
        manifest.notesShots = [.init(captured: 2 * second, kept: true), .init(captured: 5 * second, kept: false),
                               .init(captured: 8 * second, kept: true), .init(captured: 32 * second, kept: true)]
        let timeline = AudioTimeline(manifest)
        try HistoryCheck.expect(timeline.shot(at: 0.5) == 0 && timeline.shot(at: 4) == 0 && timeline.shot(at: 7.5) == 1
                                && timeline.shot(at: 13) == 2, "Playback must show the screenshot on screen at that moment")
        try HistoryCheck.expect(timeline.start(of: 1) == 7 && timeline.start(of: 2) == 12 && timeline.start(of: 0) == 1,
                                "Opening a screenshot must seek to the audio said over it")
    }

    private static func checkStoreSave() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryCheck.store(root)
        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let video = scratch.appendingPathComponent("capture.mov")
        try await HistoryCheck.movie(at: video)
        let started = Date(timeIntervalSinceNow: -600)
        var session = try HistoryCheck.voiced(started: started)
        session = FinishedSession(startedAt: session.startedAt, finishedAt: session.finishedAt, target: session.target,
                                  copiedText: session.copiedText, instructions: session.instructions, spokenNotes: session.spokenNotes,
                                  screenshots: session.screenshots, video: video, voice: session.voice,
                                  voiceProvider: session.voiceProvider, voiceModel: session.voiceModel, notesShots: session.notesShots)
        try await store.save(session)
        let saved = store.sessions()
        try HistoryCheck.expect(saved.count == 1, "One finished session must make one History entry")
        guard let entry = saved.first, let manifest = entry.manifest else { throw VoiceFailure(message: "The saved session is unreadable") }
        try HistoryCheck.expect(FileManager.default.fileExists(atPath: video.path) == false, "The video must be moved into the session, not copied")
        try HistoryCheck.expect(manifest.video.map { FileManager.default.fileExists(atPath: entry.file($0).path) } == true,
                                "The moved video must be inside the session folder")
        for (index, png) in session.screenshots.enumerated() {
            try HistoryCheck.expect(store.image(entry, index) == png, "Screenshot \(index + 1) must be stored byte for byte in copy order")
        }
        try HistoryCheck.expect(manifest.copiedText == session.copiedText && manifest.spokenNotes == session.spokenNotes
                                && manifest.instructions == session.instructions && manifest.target == "Today"
                                && manifest.voiceProvider == "openai" && manifest.voiceModel == "gpt-transcribe",
                                "The manifest must keep the copied text, notes, instructions, target and voice choice")
        try HistoryCheck.expect(manifest.notesShots.map(\.captured) == [HistoryCheck.second, 3 * HistoryCheck.second]
                                && manifest.voice.first?.firstSample == HistoryCheck.second / 2,
                                "Screenshot times and take timing must survive for Transcribe again")
        guard let file = manifest.voice.first?.file else { throw VoiceFailure(message: "The voice take has no audio file") }
        try HistoryCheck.expect(file.hasSuffix(".m4a"), "Voice must be stored as compressed AAC audio")
        let decoded = try SessionAudio.read(entry.file(file), sampleRate: 16_000)
        let original = session.voice[0].samples
        try HistoryCheck.expect(abs(decoded.count - original.count) < 4_096,
                                "Stored voice must decode to the same length: \(decoded.count) vs \(original.count)")
        let size = (try? FileManager.default.attributesOfItem(atPath: entry.file(file).path)[.size] as? Int) ?? Int.max
        try HistoryCheck.expect(size < original.count * 4 / 8, "AAC voice must be much smaller than raw floats: \(size) bytes")
        let energy = decoded.reduce(0) { $0 + abs($1) } / Float(max(decoded.count, 1))
        try HistoryCheck.expect(energy > 0.15, "Stored voice must keep the signal, mean level \(energy)")
        let permissions = try FileManager.default.attributesOfItem(atPath: store.root.path)[.posixPermissions] as? Int
        try HistoryCheck.expect(permissions == 0o700, "The Sessions folder must be readable by its owner only")
        try await VoiceCheck.waitUntil("the video length is measured") { store.sessions().first?.manifest?.videoSeconds == 72 }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.root.path).filter { $0.hasPrefix(".") }
        try HistoryCheck.expect(leftovers.isEmpty, "A finished save must leave no staging folder: \(leftovers)")
        let resumed = try HistoryCheck.session(started: started, minutes: 5, target: "Today", shots: 3, instructions: "Again")
        try await store.save(resumed)
        let replaced = store.sessions()
        try HistoryCheck.expect(replaced.count == 1 && replaced.first?.id == entry.id,
                                "Finishing the same session again must replace its entry in place")
        try HistoryCheck.expect(replaced.first?.manifest?.screenshots.count == 3 && replaced.first?.manifest?.instructions == "Again",
                                "The replaced entry must hold the latest finish")
        try await store.save(try HistoryCheck.session(started: started.addingTimeInterval(1), target: "Other"))
        try HistoryCheck.expect(store.sessions().count == 2, "A different session must get its own entry")
    }

    @MainActor
    private final class SaveProgress {
        var finished = 0
    }

    private static func checkSaveOffMain() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryCheck.store(root)
        let started = Date(timeIntervalSinceNow: -60)
        let large = try HistoryCheck.session(started: started, target: "First",
                                             voice: [HistoryCheck.take(seconds: 900, transcript: "long", screenshot: nil, first: nil)])
        let latest = try HistoryCheck.session(started: started, target: "Second")
        let progress = SaveProgress()
        let clock = ContinuousClock()
        let begun = clock.now
        let first = Task { @MainActor in
            defer { progress.finished += 1 }
            try await store.save(large)
        }
        let second = Task { @MainActor in
            defer { progress.finished += 1 }
            try await store.save(latest)
        }
        var last = clock.now
        var longest = Duration.zero
        while progress.finished < 2 {
            try await Task.sleep(for: .milliseconds(10))
            longest = max(longest, clock.now - last)
            last = clock.now
        }
        let elapsed = clock.now - begun
        try await first.value
        try await second.value
        try HistoryCheck.expect(elapsed > .milliseconds(300),
                                "A 900-second take must take over 300 ms to save for this check to mean anything; it took \(elapsed)")
        try HistoryCheck.expect(longest < elapsed / 2,
                                "Saving must not block the main actor: it stalled \(longest) during a \(elapsed) save")
        let entries = store.sessions()
        try HistoryCheck.expect(entries.count == 1 && entries.first?.manifest?.target == "Second",
                                "Two saves of the same session must end as one entry holding the later finish: \(entries.map(\.id))")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.root.path).filter { $0.hasPrefix(".") }
        try HistoryCheck.expect(leftovers.isEmpty, "Queued saves must leave no staging folder: \(leftovers)")
    }

    private static func checkCrashRecovery() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let movie = Data("movie".utf8)
        let started = Date(timeIntervalSinceNow: -600)
        let crashed: @Sendable (SaveStep) -> URL = { step in root.appendingPathComponent("\(step)", isDirectory: true) }
        let live = HistoryCheck.store(root)
        try await live.save(try HistoryCheck.session(started: started, target: "First"))
        guard let id = live.sessions().first?.id else { throw VoiceFailure(message: "No first save") }
        let clip = root.appendingPathComponent("clip.mov")
        try movie.write(to: clip)
        let source = live.root
        live.reached = { step in
            try? FileManager.default.createDirectory(at: crashed(step), withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: source, to: crashed(step).appendingPathComponent("Sessions"))
        }
        try await live.save(try HistoryCheck.session(started: started, target: "Second", video: clip))
        let restored = root.appendingPathComponent("restored", isDirectory: true)
        try files.copyItem(at: crashed(.setAside), to: restored)
        for item in try files.contentsOfDirectory(at: restored.appendingPathComponent("Sessions"), includingPropertiesForKeys: nil)
        where item.lastPathComponent.hasPrefix(SessionStore.stagingPrefix) {
            try files.removeItem(at: item)
        }
        func launch(_ folder: URL) throws -> [StoredSession] {
            let rig = try VoiceRig()
            defer { rig.finish() }
            let app = HistoryCheck.app(rig, root: folder)
            guard let keeper = app.history else { throw VoiceFailure(message: "History is missing") }
            defer { keeper.stop() }
            let hidden = try files.contentsOfDirectory(atPath: keeper.store.root.path).filter { $0.hasPrefix(".") }
            try HistoryCheck.expect(hidden.isEmpty, "Launch must leave no half-finished folder in \(folder.lastPathComponent): \(hidden)")
            return keeper.store.sessions()
        }
        for step in SaveStep.allCases {
            let sessions = try launch(crashed(step))
            let finished = ![.movieMoved, .filesWritten].contains(step)
            try HistoryCheck.expect(sessions.first { $0.id == id }?.manifest?.target == (finished ? "Second" : "First"),
                                    "A crash at \(step) must keep the session under its own id: \(sessions.map(\.title))")
            try HistoryCheck.expect(sessions.count == (finished ? 1 : 2), "A crash at \(step) left \(sessions.map(\.title))")
            let video = sessions.first { $0.manifest?.video != nil }
            try HistoryCheck.expect(try video.map { try Data(contentsOf: $0.file("video.mov")) } == movie,
                                    "A crash at \(step) must keep the video in History")
            try HistoryCheck.expect(video?.title == (finished ? "Second" : "Recovered video"), "A crash at \(step) must name the video's session")
            if step == .filesWritten {
                try HistoryCheck.expect(video?.manifest?.screenshots == ["1.png", "2.png"], "A recovered video must bring its screenshots along")
            }
        }
        let back = try launch(restored)
        try HistoryCheck.expect(back.map(\.id) == [id] && back.first?.title == "First",
                                "A set-aside session whose replacement is gone must come back: \(back.map(\.title))")
        try await checkStrandedVideo(root, movie: movie)
    }

    private static func checkStrandedVideo(_ root: URL, movie: Data) async throws {
        let store = HistoryCheck.store(root.appendingPathComponent("stranded", isDirectory: true))
        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let clip = scratch.appendingPathComponent("clip.mov")
        try movie.write(to: clip)
        store.reached = { step in
            if step == .movieMoved { try? FileManager.default.removeItem(at: scratch) }
        }
        let unencodable = FinishedSession.VoiceTake(samples: [0.1, 0.2], sampleRate: 0, transcript: nil, screenshot: nil)
        do {
            try await store.save(try HistoryCheck.session(started: .now, voice: [unencodable], video: clip))
            throw VoiceFailure(message: "A save whose voice can't be encoded must fail")
        } catch let failure as HistorySaveFailure {
            try HistoryCheck.expect(failure.reason.hasSuffix("The video returns to History the next time Annotate opens."),
                                    "A video that can't go back must say where it went: \(failure.reason)")
        }
        try HistoryCheck.expect(store.recover() == nil && store.sessions().first?.title == "Recovered video",
                                "A video that couldn't go back must not be deleted with the failed save")
    }

    private static func checkSavedAgain() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let reply = TranscriptScript.Reply.words([WordTiming(word: "new", start: 0.8, end: 1)])
        let rig = try VoiceRig(replies: [reply, reply])
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        guard let keeper = app.history else { throw VoiceFailure(message: "History is missing") }
        defer { keeper.stop() }
        let store = keeper.store
        let page = try HistoryUI.page(app)
        let started = Date(timeIntervalSinceNow: -300)
        try await store.save(try HistoryCheck.voiced(started: started))
        guard let id = store.sessions().first?.id else { throw VoiceFailure(message: "No session") }
        rig.script.hold()
        keeper.transcribeAgain(id)
        try await store.save(try HistoryCheck.voiced(started: started, target: "Refinished"))
        let refinished = store.session(id)?.manifest
        rig.script.release()
        try await HistoryCheck.waitIdle(keeper)
        try HistoryCheck.expect(refinished?.target == "Refinished" && store.session(id)?.manifest == refinished,
                                "Transcribe again must not write an old manifest over a newer save")
        try HistoryCheck.expect(app.settings?.toast.visibleText?.hasPrefix("This session changed while it was transcribing") == true
                                && app.settings?.toast.actionTitle == "Retry", "An unused transcript must say why and offer Retry")
        app.settings?.toast.runUndo()
        try await HistoryCheck.waitIdle(keeper)
        try HistoryCheck.expect(store.session(id)?.manifest?.spokenNotes.contains("new") == true, "Retry must transcribe the newer save")
        try await store.save(try HistoryCheck.voiced(started: started, target: "Third"))
        let third = store.session(id)?.manifest
        app.settings?.toast.runUndo()
        try await VoiceCheck.waitUntil("Undo reports the newer save") { app.settings?.toast.visibleText?.contains("not brought back") == true }
        try HistoryCheck.expect(store.session(id)?.manifest == third, "Undo must not write an old manifest over a newer save")

        page.delete(id, reopen: false)
        try HistoryCheck.expect(store.sessions().isEmpty, "Delete must hide the session at once")
        try await store.save(try HistoryCheck.voiced(started: started, target: "Fourth"))
        keeper.commitDeletions()
        try HistoryCheck.expect(store.sessions().map(\.title) == ["Fourth"], "A session saved again inside its Undo window must be kept")
        try HistoryCheck.expect(app.settings?.toast.visibleText == nil, "A kept session must not still read as deleted")

        keeper.undoWindow = .milliseconds(20)
        store.reached = { step in if step == .replaced { Thread.sleep(forTimeInterval: 0.3) } }
        let save = Task { @MainActor in try await store.save(try HistoryCheck.voiced(started: started, target: "Fifth")) }
        await Task.yield()
        page.delete(id, reopen: false)
        try await save.value
        try HistoryCheck.expect(store.sessions().map(\.title) == ["Fifth"],
                                "An Undo window that ends during a save of the same session must not delete it")
        app.settings?.window.close()
    }

    private static func checkStoreFailures() async throws {
        let root = try HistoryCheck.root()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("Sessions").path)
            try? FileManager.default.removeItem(at: root)
        }
        let store = HistoryCheck.store(root)
        let missing = root.appendingPathComponent("gone.mov")
        var session = try HistoryCheck.session(started: .now)
        session = FinishedSession(startedAt: session.startedAt, finishedAt: session.finishedAt, target: session.target,
                                  copiedText: "x", instructions: "x", spokenNotes: "", screenshots: session.screenshots, video: missing,
                                  voice: [], voiceProvider: nil, voiceModel: nil)
        do {
            try await store.save(session)
            throw VoiceFailure(message: "A save whose video is gone must fail")
        } catch let failure as HistorySaveFailure {
            try HistoryCheck.expect(failure.localizedDescription.hasPrefix("Not saved to History:"), "Save failures must say History failed")
        }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: store.root.path)) ?? []
        try HistoryCheck.expect(entries.isEmpty, "A failed save must leave no half session: \(entries)")
        let video = root.appendingPathComponent("kept.mov")
        try Data("movie".utf8).write(to: video)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store.root.path)
        session = FinishedSession(startedAt: session.startedAt, finishedAt: session.finishedAt, target: session.target,
                                  copiedText: "x", instructions: "x", spokenNotes: "", screenshots: session.screenshots, video: video,
                                  voice: [], voiceProvider: nil, voiceModel: nil)
        do {
            try await store.save(session)
            throw VoiceFailure(message: "A save into a read-only folder must fail")
        } catch let failure as HistorySaveFailure {
            try HistoryCheck.expect(failure.localizedDescription == "Not saved to History: Annotate can’t write to \(store.root.path).",
                                    "A permission failure must name the folder: \(failure.localizedDescription)")
        }
        try HistoryCheck.expect(FileManager.default.fileExists(atPath: video.path), "A failed save must leave the video where it was")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.root.path)
        let unencodable = FinishedSession.VoiceTake(samples: [0.1, 0.2], sampleRate: 0, transcript: nil, screenshot: nil)
        session = FinishedSession(startedAt: session.startedAt, finishedAt: session.finishedAt, target: session.target,
                                  copiedText: "x", instructions: "x", spokenNotes: "", screenshots: session.screenshots, video: video,
                                  voice: [unencodable], voiceProvider: nil, voiceModel: nil)
        do {
            try await store.save(session)
            throw VoiceFailure(message: "A save whose voice can't be encoded must fail")
        } catch is HistorySaveFailure {}
        try HistoryCheck.expect(FileManager.default.fileExists(atPath: video.path),
                                "A save that fails after moving the video must move it back")
        try HistoryCheck.expect(((try? FileManager.default.contentsOfDirectory(atPath: store.root.path)) ?? []).isEmpty,
                                "A save that fails after moving the video must leave no half session")
        let full = HistorySaveFailure.describe(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError), root: root,
                                               free: 180_000_000)
        try HistoryCheck.expect(full.localizedDescription == "Not saved to History: the disk is full, 180 MB free.",
                                "A full disk must say so with the free space: \(full.localizedDescription)")
        let posix = HistorySaveFailure.describe(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)), root: root, free: nil)
        try HistoryCheck.expect(posix.reason == "the disk is full.", "ENOSPC must read as a full disk")
    }

    private static func checkUnreadable() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryCheck.store(root)
        try await store.save(try HistoryCheck.session(started: .now))
        let files = FileManager.default
        for (name, body) in [("damaged", Data("{ nope".utf8)), ("newer", Data(#"{"version": 99}"#.utf8))] {
            let folder = store.root.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try body.write(to: folder.appendingPathComponent(SessionManifest.fileName))
        }
        try files.createDirectory(at: store.root.appendingPathComponent("bare", isDirectory: true), withIntermediateDirectories: true)
        let listed = store.sessions()
        try HistoryCheck.expect(listed.count == 4, "Unreadable sessions must stay listed, not vanish: \(listed.map(\.id))")
        let reasons = Dictionary(uniqueKeysWithValues: listed.compactMap { session -> (String, String)? in
            if case let .unreadable(reason) = session.content { return (session.id, reason) }
            return nil
        })
        try HistoryCheck.expect(reasons["damaged"] == "Its session.json is damaged."
                                && reasons["newer"] == "A newer version of Annotate saved it (format 99)."
                                && reasons["bare"] == "Its session.json is missing or can’t be read.",
                                "Each unreadable session must say why: \(reasons)")
        try HistoryCheck.expect(store.sessions().count == 4, "Listing must never delete unreadable sessions")
        try store.remove("newer")
        try HistoryCheck.expect(store.session("newer") == nil, "Delete must remove an unreadable session")
    }

    private static func checkRetention() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        let store = HistoryCheck.store(root)
        rig.store = store
        let app = rig.app(voice: false)
        guard let keeper = app.history else { throw VoiceFailure(message: "History did not start with a session store") }
        defer { keeper.stop() }
        let day: TimeInterval = 24 * 60 * 60
        try await store.save(try HistoryCheck.session(started: Date(timeIntervalSinceNow: -40 * day), target: "Forty"))
        try await store.save(try HistoryCheck.session(started: Date(timeIntervalSinceNow: -10 * day), target: "Ten"))
        try await store.save(try HistoryCheck.session(started: Date(timeIntervalSinceNow: -35 * day), target: "Open"))
        try await store.save(try HistoryCheck.session(started: Date(timeIntervalSinceNow: -60), target: "Fresh"))
        let old = store.root.appendingPathComponent("old unreadable", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -50 * day)], ofItemAtPath: old.path)
        guard let open = store.sessions().first(where: { $0.manifest?.target == "Open" }) else { throw VoiceFailure(message: "No open session") }
        keeper.pin(open.id)
        keeper.start()
        let titles = { Set(store.sessions().map(\.title)) }
        try HistoryCheck.expect(titles() == ["Ten", "Open", "Fresh"],
                                "Launch must delete sessions older than 30 days except the open one: \(titles())")
        try HistoryCheck.expect(keeper.takePurgeNote() == "Deleted 2 sessions older than 30 days.", "The purge must be reported once")
        try HistoryCheck.expect(keeper.takePurgeNote() == nil, "The purge note must show only once")
        keeper.unpin(open.id)
        try HistoryCheck.expect(titles() == ["Ten", "Fresh"], "A deferred session must go once it is no longer open")
        rig.defaults.set(7, forKey: HistoryKeeper.retentionDefaultsKey)
        try HistoryCheck.expect(titles() == ["Fresh"], "Changing Keep sessions to 7 days must purge right away: \(titles())")
        try HistoryCheck.expect(keeper.takePurgeNote() == "Deleted 2 sessions older than 7 days.",
                                "Each purge must add to the count shown once")
        rig.defaults.set(99, forKey: HistoryKeeper.retentionDefaultsKey)
        try HistoryCheck.expect(keeper.retentionDays == 30, "An unknown retention value must fall back to 30 days")
    }

    private static func checkTranscribeAgain() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig(replies: [.words([WordTiming(word: "first", start: 0.8, end: 1), WordTiming(word: "look.", start: 1.1, end: 1.3),
                                                 WordTiming(word: "second", start: 2.6, end: 2.9)])])
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        guard let keeper = app.history else { throw VoiceFailure(message: "History is missing") }
        defer { keeper.stop() }
        try await keeper.store.save(try HistoryCheck.voiced(started: Date(timeIntervalSinceNow: -300)))
        guard let session = keeper.store.sessions().first, let before = session.manifest else { throw VoiceFailure(message: "No session") }
        rig.keys.key = "sk-rotated-at-request"
        rig.script.hold()
        _ = try SettingsCheck.open(app, .history)
        guard let page = app.settings?.page as? HistoryPage else { throw VoiceFailure(message: "History did not open") }
        page.open(session.id)
        guard let view = app.settings?.window.contentView else { throw VoiceFailure(message: "No settings content") }
        try SettingsCheck.press("Transcribe again", in: view)
        try HistoryCheck.expect(keeper.transcribing[session.id] != nil, "Transcribe again must start")
        try HistoryCheck.expect(SettingsCheck.shows("Transcribing again with OpenAI · GPT Transcribe…", in: view),
                                "The detail must say which provider is transcribing again")
        try HistoryCheck.expect(SettingsCheck.shows("old words", in: view), "The old transcript must stay visible while the new one runs")
        rig.script.release()
        try await HistoryCheck.waitIdle(keeper)
        try HistoryCheck.expect(rig.usedKeys.last == "sk-rotated-at-request", "The key must be read when Transcribe again starts")
        guard let after = keeper.store.session(session.id)?.manifest else { throw VoiceFailure(message: "Session vanished") }
        try HistoryCheck.expect(after.spokenNotes == VoiceCheck.notes("[1] first look.\n[2] second"),
                                "New words must be placed under the screenshots they were said over: \(after.spokenNotes)")
        try HistoryCheck.expect(after.copiedText == "Fix both in the Today view.\n\n" + VoiceCheck.notes("[1] first look.\n[2] second"),
                                "Copy must use the new transcript")
        try HistoryCheck.expect(after.voice.first?.transcript == "first look. second", "The take transcript must be replaced")
        try HistoryCheck.expect(app.settings?.toast.visibleText == "Transcript replaced" && app.settings?.toast.actionTitle == "Undo",
                                "Replacing must offer Undo")
        try HistoryCheck.expect(SettingsCheck.shows("first look.", in: view), "The detail must show the new words")
        app.settings?.toast.runUndo()
        try await VoiceCheck.waitUntil("Undo is written") { keeper.store.session(session.id)?.manifest?.spokenNotes != after.spokenNotes }
        try HistoryCheck.expect(keeper.store.session(session.id)?.manifest == before, "Undo must restore the old transcript exactly")
        rig.transcriber = { _ in FailingTranscriber(failure: EngineFailure(module: .stt, kind: .recoverable, code: "http-401",
                                                                           message: "Incorrect API key"))
        }
        keeper.transcribeAgain(session.id)
        try await HistoryCheck.waitIdle(keeper)
        try HistoryCheck.expect(app.settings?.toast.visibleText == "Transcribe again failed with OpenAI: Incorrect API key"
                                && app.settings?.toast.actionTitle == "Open Providers",
                                "A refused key must name the provider and lead to Providers: \(app.settings?.toast.visibleText ?? "none")")
        app.settings?.toast.runUndo()
        try HistoryCheck.expect(app.settings?.section == .providers, "Open Providers must open the Providers page")
        rig.transcriber = { _ in FailingTranscriber(failure: EngineFailure(module: .stt, kind: .recoverable, code: "network",
                                                                           message: "The network connection was lost."))
        }
        keeper.transcribeAgain(session.id)
        try await HistoryCheck.waitIdle(keeper)
        try HistoryCheck.expect(app.settings?.toast.actionTitle == "Retry", "A network failure must offer Retry")
        try HistoryCheck.expect(keeper.store.session(session.id)?.manifest == before, "A failure must leave the transcript unchanged")
        rig.transcriber = nil
        app.settings?.toast.runUndo()
        try await HistoryCheck.waitIdle(keeper)
        try HistoryCheck.expect(app.settings?.toast.visibleText == SilentRetry.text, "An empty result must not replace the transcript")
        try HistoryCheck.expect(keeper.store.session(session.id)?.manifest == before, "Silence must leave the transcript unchanged")
        rig.keys.key = nil
        keeper.transcribeAgain(session.id)
        try HistoryCheck.expect(app.settings?.toast.visibleText == "Transcribe again needs your OpenAI key."
                                && app.settings?.toast.actionTitle == "Open Providers",
                                "Without a key Transcribe again must say so")
        app.settings?.window.close()
    }
}

enum SilentRetry {
    static let text = "No speech was heard in the kept audio. The transcript is unchanged."
}
