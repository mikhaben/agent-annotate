@testable import AgentAnnotateKit
import AppKit
import AVFoundation


private enum AppRegressionFailure: LocalizedError {
    case check(String)

    var errorDescription: String? {
        switch self { case let .check(message): message }
    }
}

extension AnnotateApp {
    static func checkLastGestureCopy() async throws {
        for displayChange in [false, true] {
            let rig = try VoiceRig(key: nil)
            defer { rig.finish() }
            let pasteboard = rig.pasteboard
            let app = rig.app(voice: false)
            let fixture = try LastGestureFixture()
            let session = fixture.session
            await fixture.captureFirst()
            _ = app.attachFixture(session)
            fixture.beginLast()
            fixture.endLast()
            await fixture.waitForCapture()
            _ = try app.key(enter())
            let mark = session.pendingMark
            if displayChange { app.screensChanged() } else { app.handle(.pause) }
            fixture.releaseCapture()
            await mark?.value
            try expect(pasteboard.pasteboardItems?.isEmpty != false && app.session === session && app.landing == nil,
                       "Interrupting the last gesture must leave the capture open and the pasteboard empty")
            try expect(session.phase == .paused, "A display change or Pause during the last gesture must pause")
            session.togglePause()
            fixture.beginLast()
            fixture.endLast()
            let retry = session.pendingMark
            _ = try app.key(enter())
            await retry?.value
            await app.landingJob?.value
            try expect(app.landing?.copied == true && pasteboard.pasteboardItems?.count == 2,
                       "A fresh Return after pausing must copy both marks")
        }

        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let pasteboard = rig.pasteboard
        let app = rig.app(voice: false)
        let fixture = try LastGestureFixture()
        await fixture.captureFirst()
        _ = app.attachFixture(fixture.session)
        fixture.beginLast()
        await fixture.waitForCapture()
        _ = try app.key(enter())
        let copiedEarly = pasteboard.pasteboardItems?.isEmpty == false || app.landingJob != nil
        fixture.endLast()
        let mark = fixture.session.pendingMark
        fixture.releaseCapture()
        await mark?.value
        await app.landingJob?.value
        try expect(!copiedEarly, "Return during a drag copied the older mark before the gesture ended")
        try expect(app.landing?.copied == true && pasteboard.pasteboardItems?.count == 2,
                   "Return during a drag must copy both committed marks")
        print("Finish waits for the final gesture and can be retried after interruption")
    }

    static func checkPublicInterface() async throws {
        try await checkCopyAndClose()
        try await checkAgentSizedImages()
        try checkPinLabels()
        try checkCaptureURL()
        print("Recording dock Return, Capture v1 pasteboard, agent-sized images, pin labels and capture URL passed")
    }

    private static func checkCopyAndClose() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let pasteboard = rig.pasteboard
        let app = rig.app(voice: false)
        let session = try await sampleSession(twoScenes: true)
        let text = "Keep both captures. Залиш обидва 📌"
        session.text = text
        let pngs = try session.markedExport().images
        try expect(pngs.count == 2 && pngs[0] != pngs[1], "The fixture must supply two different PNGs")
        _ = app.attachFixture(session)

        for flags: NSEvent.ModifierFlags in [.shift, .command] {
            try expect(!(try app.key(enter(flags))) && session.phase == .recording,
                       "Modified Return must leave the capture open")
        }
        try expect(pasteboard.pasteboardItems?.isEmpty != false, "Modified Return must leave the pasteboard empty")
        try expect(app.dock.performKeyEquivalent(with: try enter()), "The recording dock must handle Return")
        await app.landingJob?.value
        try expect(app.landing?.copied == true && app.review == nil, "Return must finish without opening review")
        try expect(app.resultNotice?.text == "Copied 2 screenshots and notes",
                   "Return must show the result notice, got \(app.resultNotice?.text ?? "nil")")
        try expect(app.resultNotice?.actionTitles == ["Review", "History"],
                   "The result notice must offer Review and History, got \(app.resultNotice?.actionTitles ?? [])")

        let textType = NSPasteboard.PasteboardType("public.utf8-plain-text")
        let pngType = NSPasteboard.PasteboardType("public.png")
        let items = pasteboard.pasteboardItems ?? []
        try expect(items.map(\.types) == [[textType], [pngType], [pngType]],
                   "Capture v1 requires one plain-text item followed by one item per PNG")
        try expect(items.first?.string(forType: textType) == text, "Copy must preserve the text")
        try expect(items.dropFirst().compactMap { $0.data(forType: pngType) } == pngs,
                   "Copy must preserve exact PNG bytes in capture order")
        try expect(try pngs.allSatisfy { let image = try InkDrawing.image($0); return image.width == 40 && image.height == 40 },
                   "A frame within the agent limits must keep its native pixels")
        guard rig.archive.saved.count == 1, let saved = rig.archive.saved.first else {
            throw AppRegressionFailure.check("Finish must save the session to History once, saved \(rig.archive.saved.count)")
        }
        try expect(saved.copiedText == text && saved.instructions == text && saved.screenshots == pngs
                   && saved.video == nil && saved.voice.isEmpty && saved.startedAt == session.startedAt
                   && saved.notesShots.count == 2 && saved.notesShots.allSatisfy(\.kept),
                   "The saved session must carry the copied text, the exact PNGs and every screenshot's timing")

        try button("Review", in: app.dock.contentView ?? NSView()).performClick(nil)
        guard let review = app.review, app.dock.contentView === review.view else {
            throw AppRegressionFailure.check("Review on the result notice must open review")
        }
        try expect(review.thumbnailCount == 2, "Review must show both screenshots")
        try expect(app.key(try escape()) && app.review == nil && app.resultNotice != nil,
                   "Escape in review after copying must return to the result notice")
        try expect(app.key(try escape()) && app.session == nil && session.phase == .closed,
                   "Escape on the result notice must close it")

        let imageOnly = try await sampleSession()
        let imageDock = app.attachFixture(imageOnly)
        try button("Finish", in: imageDock.view).performClick(nil)
        await app.landingJob?.value
        try expect(app.landing?.copied == true && pasteboard.pasteboardItems?.map(\.types) == [[pngType]],
                   "The checkmark must replace the clipboard without adding an empty text item")
        try expect(app.resultNotice?.text == "Copied 1 screenshot", "One screenshot must read as one")

        let cleared = try await sampleSession()
        let clearedDock = app.attachFixture(cleared)
        app.handle(.tool(.eraser))
        try button("Clear marks on this screen", in: clearedDock.view).performClick(nil)
        try expect(cleared.marks.count == 0 && clearedDock.noticeText == "Cleared 1 mark"
                   && clearedDock.noticeActions == ["Undo"], "Clear must say what it cleared and offer Undo")
        try button("Undo", in: clearedDock.view).performClick(nil)
        try expect(cleared.marks.count == 1 && cleared.screenshotCount == 1, "Undo must bring the cleared marks back")
        try button("Clear marks on this screen", in: clearedDock.view).performClick(nil)
        let count = pasteboard.changeCount
        try expect(try app.key(enter()) && app.session === cleared && pasteboard.changeCount == count
                   && app.landing == nil && clearedDock.noticeText == "Nothing captured yet",
                   "Return on an empty capture must leave the clipboard and session intact and say why")
        try button("Captures", in: clearedDock.view).performClick(nil)
        try expect(cleared.phase == .review && app.review != nil && cleared.export.isEmpty,
                   "The captures stack must still open review without taking a screenshot")
        app.teardown()
    }

    private static func checkAgentSizedImages() async throws {
        let cases: [(points: CGSize, scale: Int, expected: (Int, Int))] = [
            (CGSize(width: 6000, height: 3000), 1, (2576, 1288)),
            (CGSize(width: 2000, height: 1250), 2, (2420, 1512)),
            (CGSize(width: 1512, height: 982), 2, (2380, 1546)),
            (CGSize(width: 1500, height: 3000), 2, (1288, 2576)),
        ]
        for (points, scale, expected) in cases {
            let rig = try VoiceRig(key: nil)
            defer { rig.finish() }
            let pasteboard = rig.pasteboard
            let app = rig.app(voice: false)
            let session = try await pinnedSession(points: points, scale: scale)
            _ = app.attachFixture(session)
            try expect(app.dock.performKeyEquivalent(with: try enter()), "Return must finish the large capture")
            await app.landingJob?.value
            try expect(app.landing?.copied == true, "Return must copy the large capture")
            guard let data = pasteboard.pasteboardItems?.first?.data(forType: .png) else {
                throw AppRegressionFailure.check("The large capture must reach the pasteboard as a PNG")
            }
            let image = try InkDrawing.image(data)
            let patches = ((image.width + 27) / 28) * ((image.height + 27) / 28)
            let source = Double(points.width) / Double(points.height)
            try expect(image.width <= 2576 && image.height <= 2576 && patches <= 4784,
                       "A \(Int(points.width) * scale)×\(Int(points.height) * scale) px frame was copied at \(image.width)×\(image.height) px, above the 2576 px edge or 4784 visual tokens")
            try expect(abs(Double(image.width) / Double(image.height) - source) < 0.01,
                       "Downscaling must keep the aspect ratio, got \(image.width)×\(image.height) px")
            try expect(image.width == expected.0 && image.height == expected.1,
                       "Expected the largest size within both limits, \(expected.0)×\(expected.1) px, got \(image.width)×\(image.height) px")
            let center = (x: image.width / 2, y: image.height / 2)
            let ring = try rgba(image, x: center.x + 9, y: center.y)
            try expect(ring[0] > 200 && ring[1] < 120,
                       "A pin must stay at least 24 px wide after downscaling, found \(ring) 9 px from its center")
        }
    }

    private static func checkPinLabels() throws {
        let size = CGSize(width: 120, height: 60)
        guard let context = CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw AppRegressionFailure.check("Could not allocate the pin frame") }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        guard let dark = context.makeImage() else { throw AppRegressionFailure.check("Could not draw the pin frame") }
        for number in [9, 99, 100, 1000] {
            let mark = InkMark(scene: 1, tool: .pin, points: [CGPoint(x: 60, y: 30)], pin: number)
            let image = try InkDrawing.composite(dark, size: size, marks: [mark])
            var white: [Int] = []
            for x in 0..<120 {
                let pixel = try rgba(image, x: x, y: 30)
                if pixel[0] > 200 && pixel[1] > 200 && pixel[2] > 200 { white.append(x) }
            }
            guard let left = white.min(), let right = white.max() else {
                throw AppRegressionFailure.check("Pin \(number) drew no label through its center")
            }
            for x in [left - 2, right + 2] {
                let pixel = try rgba(image, x: x, y: 30)
                try expect(pixel[0] > 200 && pixel[1] < 120,
                           "Pin \(number) label touches the badge edge: \(pixel) at x \(x), label \(left)...\(right)")
            }
        }
    }

    private static func pinnedSession(points: CGSize, scale: Int) async throws -> CaptureSession {
        let bounds = CGRect(origin: .zero, size: points)
        let width = Int(points.width) * scale
        let height = Int(points.height) * scale
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw AppRegressionFailure.check("Could not allocate \(width)×\(height) px") }
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw CaptureIssue.noImage }
        let session = CaptureSession(target: .display(1, region: bounds), frame: bounds) { _ in
            CapturedFrame(image: image, frame: bounds, captured: 0)
        }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        session.select(.pin, at: bounds)
        session.begin(at: center)
        session.end(at: center)
        await session.pendingMark?.value
        return session
    }

    private static func rgba(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw AppRegressionFailure.check("Could not read a pixel") }
            context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        }
        return pixel
    }

    private static func checkCaptureURL() throws {
        let rejected = ["agent-annotate://other", "agent-annotate://capture/other",
                        "agent-annotate://capture/", "https://capture"]
        let accepted = ["agent-annotate://capture", "agent-annotate://capture?ignored=%2Fother"]
        try expect(!DisplayArea.available.isEmpty, "A display is required to exercise the offscreen picker")
        for (strings, shouldOpen) in [(rejected, false), (accepted, true)] {
            for string in strings {
                guard let url = URL(string: string) else { throw AppRegressionFailure.check("Invalid test URL: \(string)") }
                var presentedPicker = false
                let rig = try VoiceRig(key: nil)
                defer { rig.finish() }
                let app = rig.app(voice: false) { _, key in presentedPicker = key }
                app.application(NSApplication.shared, open: [url])
                try expect((app.picker != nil && presentedPicker) == shouldOpen,
                           "Unexpected picker behavior for \(string)")
                try expect(app.openedByLink == shouldOpen, "Only the capture link may mark the session as opened by link")
                app.teardown()
            }
        }
    }

    func attachFixture(_ session: CaptureSession) -> RecordingDock {
        if self.session != nil || landing != nil { teardown() }
        anchor = DisplayArea(id: 1, frame: session.frame)
        self.session = session
        let recording = makeRecordingDock()
        self.recording = recording
        place(recording.view)
        session.changed = { [weak self] in self?.updateSession() }
        updateSession()
        return recording
    }

    static func checkReviewRegressions() async throws {
        var failures: [String] = []
        let checks: [(String, @MainActor () async throws -> Void)] = [
            ("scoped picker", checkScopedPicker), ("video landing", checkVideoLanding),
            ("History failure keeps video", checkArchiveFailureKeepsVideo), ("cancel with video", checkCancelWithVideo),
            ("escape", checkEscape), ("earlier scene", checkEarlierScene), ("eraser trail", checkEraserTrail),
        ]
        for (name, check) in checks {
            do {
                try await check()
            } catch {
                failures.append("\(name): \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty { throw AppRegressionFailure.check(failures.joined(separator: "\n")) }
        print("App review regressions passed, including video kept in History and kept on disk when History fails")
    }

    private static func videoRoot() throws -> URL {
        let root = URL(fileURLWithPath: "build/video-fixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private static func checkVideoLanding() async throws {
        let files = FileManager.default
        let root = try videoRoot()
        defer { try? files.removeItem(at: root) }
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let kept = root.appending(path: "kept.mov")
        rig.archive.inspect = { session in
            guard let movie = session.video else { throw AppRegressionFailure.check("The finished session has no video") }
            try FileManager.default.copyItem(at: movie, to: kept)
        }
        let session = try await sampleSession()
        let video = try SilentVideo(temporaryRoot: root)
        let first = try await video.writeFixtureClip("first.mov")
        app.video = video
        _ = app.attachFixture(session)
        try expect(app.dock.performKeyEquivalent(with: try enter()), "The recording dock must handle Return with video")
        await app.landingJob?.value
        try expect(rig.archive.saved.count == 1 && app.landing?.archiveError == nil && app.landingIsSafe,
                   "A video session must be saved to History, got \(app.landing?.archiveError ?? "no landing")")
        let tracks = try await AVURLAsset(url: kept).loadTracks(withMediaType: .video)
        try expect(!tracks.isEmpty, "History must receive a playable movie")
        try expect(pasteboardTypes(rig.pasteboard) == [[.png]], "A recording must leave only its screenshot on the pasteboard")
        try expect(files.fileExists(atPath: first.path)
                   && !files.fileExists(atPath: video.directory.appending(path: "Session.mov").path),
                   "The composed movie must leave scratch once History has it, and the clips stay until close")
        try expect(app.key(try escape()) && app.session == nil && !files.fileExists(atPath: video.directory.path),
                   "Closing the result must remove the video scratch")

        let sound = try SilentVideo(temporaryRoot: root)
        _ = try await sound.writeFixtureClip("voiced.mov")
        let voiced = root.appending(path: "voiced-session.mov")
        try await sound.save(to: voiced, soundtrack: speech(1, frequency: 220), sampleRate: VoiceAudio.sampleRate)
        let audio = try await AVURLAsset(url: voiced).loadTracks(withMediaType: .audio)
        try expect(!audio.isEmpty, "With Voice on, the voice must be the movie's soundtrack")
        sound.discard()
    }

    private static func checkArchiveFailureKeepsVideo() async throws {
        let files = FileManager.default
        let root = try videoRoot()
        defer { try? files.removeItem(at: root) }
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        rig.archive.refusal = "the disk is full"
        let session = try await sampleSession()
        let video = try SilentVideo(temporaryRoot: root)
        _ = try await video.writeFixtureClip("first.mov")
        app.video = video
        _ = app.attachFixture(session)
        _ = app.dock.performKeyEquivalent(with: try enter())
        await app.landingJob?.value
        guard let movie = app.landing?.movie, files.fileExists(atPath: movie.path) else {
            throw AppRegressionFailure.check("A movie History refused must stay on disk")
        }
        try expect(app.landing?.copied == true && rig.pasteboard.pasteboardItems?.count == 1,
                   "The clipboard result must still land when History fails")
        try expect(app.resultNotice?.text == "Copied 1 screenshot Not saved to History: the disk is full",
                   "The notice must say History failed and why, got \(app.resultNotice?.text ?? "nil")")
        try expect(app.resultNotice?.actionTitles == ["Retry save", "Save video…", "Discard", "Review"],
                   "A refused save must offer Retry, Save video and Discard, got \(app.resultNotice?.actionTitles ?? [])")
        try expect(app.key(try escape()) && app.session === session && files.fileExists(atPath: movie.path),
                   "Escape must not close a result whose video is only in scratch")
        app.openPicker()
        try expect(app.picker == nil && app.session === session, "A new capture must not replace unsaved video")
        rig.archive.refusal = nil
        try button("Retry save", in: app.dock.contentView ?? NSView()).performClick(nil)
        await app.landingJob?.value
        try expect(rig.archive.saved.count == 1 && app.landing?.movie == nil && app.landingIsSafe
                   && app.resultNotice?.actionTitles == ["Review", "History"],
                   "Retry must save the session and clear the warning")
        try expect(app.key(try escape()) && app.session == nil, "A saved result closes on Escape")

        rig.archive.refusal = "the disk is full"
        let second = try await sampleSession()
        let secondVideo = try SilentVideo(temporaryRoot: root)
        _ = try await secondVideo.writeFixtureClip("second.mov")
        app.video = secondVideo
        _ = app.attachFixture(second)
        _ = app.dock.performKeyEquivalent(with: try enter())
        await app.landingJob?.value
        guard let unsaved = app.landing?.movie else { throw AppRegressionFailure.check("The second movie must be kept") }
        let exported = root.appending(path: "exported.mov")
        app.exportVideo { try FileManager.default.copyItem(at: unsaved, to: exported) }
        await app.videoExport?.value
        try expect(files.fileExists(atPath: exported.path) && app.landing?.movie == nil && app.landingIsSafe,
                   "Save video must make the result safe to close")
        try expect(app.key(try escape()) && app.session == nil, "A result with its video saved closes on Escape")
    }

    private static func checkCancelWithVideo() async throws {
        let files = FileManager.default
        let root = try videoRoot()
        defer { try? files.removeItem(at: root) }
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let session = try await sampleSession()
        let video = try SilentVideo(temporaryRoot: root)
        let clip = try await video.writeFixtureClip("cancel.mov")
        app.video = video
        let recording = app.attachFixture(session)
        try button("Cancel", in: recording.view).performClick(nil)
        try expect(app.session === session && session.phase == .recording && files.fileExists(atPath: clip.path),
                   "Cancel with captured work must ask before closing")
        try expect(recording.noticeText == "Discard 1 screenshot and the video?" && recording.noticeActions == ["Keep", "Discard"],
                   "Cancel must name what would be lost, got \(recording.noticeText ?? "nil")")
        try button("Keep", in: recording.view).performClick(nil)
        try expect(recording.noticeText == nil && app.session === session, "Keep must return to recording")
        try button("Cancel", in: recording.view).performClick(nil)
        try button("Discard", in: recording.view).performClick(nil)
        try expect(app.session == nil && !files.fileExists(atPath: clip.path), "Discard must close and remove the movie")

        let bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
        let plain = CaptureSession(target: .display(1, region: bounds), frame: bounds) { _ in throw CaptureIssue.noImage }
        let plainDock = app.attachFixture(plain)
        try button("Cancel", in: plainDock.view).performClick(nil)
        try expect(app.session == nil && plain.phase == .closed, "Cancel without work must close at once")
        try expect(rig.pasteboard.pasteboardItems?.isEmpty != false && rig.archive.saved.isEmpty,
                   "Cancel must never copy or save")
    }

    private static func checkScopedPicker() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        app.anchor = DisplayArea(id: 1, frame: bounds)
        app.pickMode = .region
        app.chosen = .display(1, region: bounds.insetBy(dx: 100, dy: 100))
        let picker = PickerDock(select: { _ in }, setVideo: { _ in }, toggleVoice: {}, begin: {}, cancel: {})
        app.picker = picker
        app.updatePicker()
        try expect(try button("Start", in: picker.view).isEnabled, "An explicitly selected region can start")
        app.screensChanged()
        try expect(app.pickMode == .region && app.chosen == nil,
                   "3 · Display reconfiguration broadened an existing Region selection")
        try expect(!(try button("Start", in: picker.view).isEnabled), "3 · A stale selection could still start")
        app.chosen = .display(1, region: bounds.insetBy(dx: 120, dy: 120))
        app.updatePicker()
        try expect(try button("Start", in: picker.view).isEnabled, "A fresh region can start")
        app.teardown()
    }

    private static func checkEscape() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let session = try await sampleSession()
        session.text = "Keep these instructions."
        let recording = app.attachFixture(session)
        let event = try escape()
        session.select(.pen, at: session.frame)
        session.begin(at: CGPoint(x: 20, y: 20))
        try expect(app.key(event) && session.phase == .recording && !session.drawing && recording.noticeText == nil,
                   "5 · Escape during a stroke must only drop the stroke")
        try expect(app.key(event) && app.askingDiscard && session.phase == .recording,
                   "5 · Escape with captured work must ask before discarding")
        try expect(app.key(try enter()) && !app.askingDiscard && app.landing == nil && app.landingJob == nil,
                   "5 · Return while asking must keep the session, not finish it")
        try expect(app.key(event) && app.askingDiscard && app.key(event) && !app.askingDiscard && app.session === session,
                   "5 · A second Escape must keep the session")
        app.installHistory()
        try button("Captures", in: recording.view).performClick(nil)
        try expect(app.viewer?.isOpen == true && app.review == nil && session.phase == .recording,
                   "5 · The captures stack must open the viewer and keep recording")
        try expect(app.viewer?.key(event) == true && app.viewer?.isOpen == false && app.session === session && !app.askingDiscard,
                   "5 · Escape in the viewer must close only the viewer")
        app.showReview()
        guard let review = app.review,
              let editor = allSubviews(of: review.view).compactMap({ $0 as? NSTextView }).first(where: \.isEditable) else {
            throw AppRegressionFailure.check("5 · The review instructions editor is missing")
        }
        try expect(app.dock.makeFirstResponder(editor), "The native instructions editor could receive focus")
        try expect(!app.key(event) && session.phase == .review, "5 · Escape in the editor was intercepted")
        try expect(app.dock.makeFirstResponder(nil), "The test can leave the instructions editor")
        try expect(app.key(try escape(repeating: true)) && session.phase == .review, "5 · Repeated Escape changed review")
        try expect(app.key(event) && session.phase == .recording && session.marks.count == 1
                   && session.text == "Keep these instructions.", "5 · Escape from review did not resume with work intact")
        _ = app.key(event)
        try button("Discard", in: recording.view).performClick(nil)
        try expect(session.phase == .closed && session.export.isEmpty && app.session == nil,
                   "Explicit Discard clears the session")
    }

    private static func checkEarlierScene() async throws {
        let session = try await sampleSession(twoScenes: true)
        session.undo()
        try expect(session.marks.count == 1 && session.visibleMarks.isEmpty, "The earlier scene stays off the live overlay")
        try session.review()
        let review = ReviewDock(session: session, resume: {}, discard: {}, captureClean: {}, copyCapture: {}, retryVoice: {})
        session.changed = { [weak review] in review?.update() }
        try button("Remove screenshot", in: review.view).performClick(nil)
        try expect(session.export.images.isEmpty && session.marks.count == 0 && review.canUndoRemoval
                   && review.messageText == "Removed screenshot 1",
                   "6 · Removing a screenshot must drop it and offer Undo")
        try button("Undo", in: review.view).performClick(nil)
        try expect(session.export.images.count == 1 && session.marks.count == 1 && review.thumbnailCount == 1,
                   "6 · Undo did not restore the removed screenshot")
    }

    private static func checkEraserTrail() async throws {
        let session = try await sampleSession()
        session.select(.pen, at: session.frame)
        session.begin(at: CGPoint(x: 30, y: 5))
        session.end(at: CGPoint(x: 35, y: 5))
        await session.pendingMark?.value
        try expect(session.marks.count == 2 && session.screenshotCount == 1, "Two marks on one screen")
        session.select(.eraser, at: session.frame)
        session.begin(at: CGPoint(x: 5, y: 12))
        session.drag(to: CGPoint(x: 18, y: 12))
        try expect(session.visibleMarks.filter(\.doomed).count == 1, "The eraser must grey only the mark its path touches")
        session.end(at: CGPoint(x: 18, y: 12))
        try expect(session.marks.count == 1 && session.tool == .eraser && session.capturesPointer,
                   "7 · The eraser must remove only the touched mark and stay armed")
        session.undo()
        try expect(session.marks.count == 2, "7 · One undo must bring the erased mark back")
    }

    private static func pasteboardTypes(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType]] {
        pasteboard.pasteboardItems?.map(\.types) ?? []
    }

    private static func sampleSession(twoScenes: Bool = false) async throws -> CaptureSession {
        let bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
        let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let context else { throw AppRegressionFailure.check("Could not allocate generated pixels") }
        var color = CGColor(gray: 0.2, alpha: 1)
        let session = CaptureSession(target: .display(1, region: bounds), frame: bounds) { _ in
            context.setFillColor(color)
            context.fill(bounds)
            guard let image = context.makeImage() else { throw CaptureIssue.noImage }
            return CapturedFrame(image: image, frame: bounds, captured: 0)
        }
        for index in 0..<(twoScenes ? 2 : 1) {
            color = CGColor(gray: index == 0 ? 0.2 : 0.8, alpha: 1)
            session.select(.pen, at: bounds)
            session.begin(at: CGPoint(x: 10, y: 10))
            session.end(at: CGPoint(x: 15, y: 15))
            await session.pendingMark?.value
        }
        return session
    }

    private static func allSubviews(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { allSubviews(of: $0) }
    }

    private static func button(_ identity: String, in view: NSView) throws -> DockButton {
        guard let button = allSubviews(of: view).compactMap({ $0 as? DockButton })
            .first(where: { $0.identifier?.rawValue == identity }) else {
            throw AppRegressionFailure.check("Missing AppKit action: \(identity)")
        }
        return button
    }

    private static func escape(repeating: Bool = false) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: 0, windowNumber: 0, context: nil,
                                           characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                           isARepeat: repeating, keyCode: 53) else {
            throw AppRegressionFailure.check("Could not make a local Escape event")
        }
        return event
    }

    private static func enter(_ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                           timestamp: 0, windowNumber: 0, context: nil,
                                           characters: "\r", charactersIgnoringModifiers: "\r",
                                           isARepeat: false, keyCode: 36) else {
            throw AppRegressionFailure.check("Could not make a local Return event")
        }
        return event
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw AppRegressionFailure.check(message) }
    }
}

extension SilentVideo {
    fileprivate func writeFixtureClip(_ name: String) async throws -> URL {
        let url = directory.appending(path: name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let width = 32
        let height = 32
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
                == kCVReturnSuccess, let buffer, writer.canAdd(input) else {
            throw AppRegressionFailure.check("Could not allocate a synthetic movie frame")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let pixels = CVPixelBufferGetBaseAddress(buffer) {
            memset(pixels, 0, CVPixelBufferGetDataSize(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? AppRegressionFailure.check("Could not start writing the synthetic movie")
        }
        writer.startSession(atSourceTime: .zero)
        guard adaptor.append(buffer, withPresentationTime: .zero) else {
            writer.cancelWriting()
            throw writer.error ?? AppRegressionFailure.check("Could not write the synthetic movie frame")
        }
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 30))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? AppRegressionFailure.check("Could not finish the synthetic movie")
        }
        completed.append(url)
        return url
    }
}

@MainActor
private final class LastGestureFixture {
    let session: CaptureSession
    private let gate: GestureFrameGate
    private let bounds = CGRect(x: 0, y: 0, width: 40, height: 40)

    init() throws {
        let gate = GestureFrameGate()
        self.gate = gate
        guard let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CaptureIssue.noImage }
        session = CaptureSession(target: .display(1, region: bounds), frame: bounds) { expected in
            gate.requests += 1
            if gate.requests == 2 {
                await withCheckedContinuation { pending in
                    gate.release = pending
                    gate.started?.resume()
                    gate.started = nil
                }
            }
            context.setFillColor(CGColor(gray: gate.requests == 1 ? 0.25 : 0.75, alpha: 1))
            context.fill(expected)
            guard let image = context.makeImage() else { throw CaptureIssue.noImage }
            return CapturedFrame(image: image, frame: expected, captured: 0)
        }
    }

    func captureFirst() async {
        session.select(.pen, at: bounds)
        session.begin(at: CGPoint(x: 5, y: 5))
        session.end(at: CGPoint(x: 15, y: 15))
        await session.pendingMark?.value
    }

    func beginLast() {
        session.select(.pen, at: bounds)
        session.begin(at: CGPoint(x: 20, y: 20))
    }

    func endLast() { session.end(at: CGPoint(x: 30, y: 30)) }

    func waitForCapture() async {
        if gate.release == nil { await withCheckedContinuation { gate.started = $0 } }
    }

    func releaseCapture() {
        gate.release?.resume()
        gate.release = nil
    }
}

@MainActor
private final class GestureFrameGate {
    var requests = 0
    var started: CheckedContinuation<Void, Never>?
    var release: CheckedContinuation<Void, Never>?
}
