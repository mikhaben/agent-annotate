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
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let app = offscreenApp(pasteboard)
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
            try expect(pasteboard.pasteboardItems?.isEmpty != false && app.session === session,
                       "Interrupting the last gesture must leave the capture open and the pasteboard empty")
            session.togglePause()
            fixture.beginLast()
            fixture.endLast()
            let retry = session.pendingMark
            _ = try app.key(enter())
            await retry?.value
            try expect(session.phase == .closed && pasteboard.pasteboardItems?.count == 2,
                       "A fresh Return after pausing must copy both marks and close")
        }

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let app = offscreenApp(pasteboard)
        let fixture = try LastGestureFixture()
        await fixture.captureFirst()
        _ = app.attachFixture(fixture.session)
        fixture.beginLast()
        await fixture.waitForCapture()
        _ = try app.key(enter())
        let copiedEarly = pasteboard.pasteboardItems?.isEmpty == false || fixture.session.phase == .closed
        fixture.endLast()
        let mark = fixture.session.pendingMark
        fixture.releaseCapture()
        await mark?.value
        try expect(!copiedEarly, "Return during a drag copied the older mark before the gesture ended")
        try expect(fixture.session.phase == .closed && pasteboard.pasteboardItems?.count == 2,
                   "Return during a drag must copy both committed marks and close")
        print("Copy waits for the final gesture and can be retried after interruption")
    }

    static func checkPublicInterface() async throws {
        try await checkCopyAndClose()
        try await checkAgentSizedImages()
        try checkPinLabels()
        try checkCaptureURL()
        print("Recording dock Return, Capture v1 pasteboard, agent-sized images, pin labels and capture URL passed")
    }

    private static func checkCopyAndClose() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let app = offscreenApp(pasteboard)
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
        try expect(app.session == nil && session.phase == .closed && app.review == nil,
                   "Return must close the capture")
        guard let confirmation = app.dock.contentView else {
            throw AppRegressionFailure.check("Return left the dock without a copy confirmation")
        }
        try expect(allSubviews(of: confirmation).compactMap { $0 as? NSTextField }.contains {
            $0.stringValue == "Copied"
        }, "Return must show Copied")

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

        let imageOnly = try await sampleSession()
        let imageDock = app.attachFixture(imageOnly)
        try button("Copy capture", in: imageDock.view).performClick(nil)
        try expect(imageOnly.phase == .closed && pasteboard.pasteboardItems?.map(\.types) == [[pngType]],
                   "The checkmark must replace the clipboard without adding an empty text item")

        let cleared = try await sampleSession()
        let clearedDock = app.attachFixture(cleared)
        try button("Clear marks", in: clearedDock.view).performClick(nil)
        let count = pasteboard.changeCount
        try expect(try app.key(enter()) && app.session === cleared && pasteboard.changeCount == count,
                   "Return on an empty capture must leave the clipboard and session intact")
        try button("Review captures", in: clearedDock.view).performClick(nil)
        try expect(cleared.phase == .review && app.review != nil && cleared.export.isEmpty,
                   "The Review button must still open review without taking a screenshot")
    }

    private static func checkAgentSizedImages() async throws {
        let cases: [(points: CGSize, scale: Int, expected: (Int, Int))] = [
            (CGSize(width: 6000, height: 3000), 1, (2576, 1288)),
            (CGSize(width: 2000, height: 1250), 2, (2420, 1512)),
            (CGSize(width: 1512, height: 982), 2, (2380, 1546)),
            (CGSize(width: 1500, height: 3000), 2, (1288, 2576)),
        ]
        for (points, scale, expected) in cases {
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let app = offscreenApp(pasteboard)
            let session = try await pinnedSession(points: points, scale: scale)
            _ = app.attachFixture(session)
            try expect(app.dock.performKeyEquivalent(with: try enter()) && session.phase == .closed,
                       "Return must copy the large capture")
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
        session.arm(.pin, at: bounds)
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
                let app = AnnotateApp(presentDock: { _, key in presentedPicker = key })
                app.application(NSApplication.shared, open: [url])
                try expect((app.picker != nil && presentedPicker) == shouldOpen,
                           "Unexpected picker behavior for \(string)")
                if !shouldOpen {
                    try expect(app.picker == nil && !presentedPicker, "An unrelated URL started opening the picker")
                }
            }
        }
    }

    private static func offscreenApp(_ pasteboard: NSPasteboard) -> AnnotateApp {
        AnnotateApp(pasteboard: { pasteboard }, presentDock: { _, _ in })
    }

    private func attachFixture(_ session: CaptureSession) -> RecordingDock {
        dismissCopyConfirmation()
        anchor = DisplayArea(id: 1, frame: session.frame)
        self.session = session
        let recording = makeRecordingDock()
        self.recording = recording
        session.changed = { [weak self] in self?.updateSession() }
        updateSession()
        return recording
    }

    static func checkReviewRegressions() async throws {
        var failures: [String] = []
        for check in [checkScopedPicker, checkVideoSave, checkUnsavedRecording, checkCancelWithVideo, checkEscape,
                      checkEarlierScene, checkClear] {
            do {
                try await check()
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        if !failures.isEmpty { throw AppRegressionFailure.check(failures.joined(separator: "\n")) }
        print("App review regressions passed, including unsaved video after Return and after a failed save")
    }

    private static func checkUnsavedRecording() async throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: "build/video-fixture-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let app = offscreenApp(pasteboard)
        let session = try await sampleSession()
        let video = try SilentVideo(temporaryRoot: root)
        let first = try await video.writeFixtureClip("first.mov")
        app.video = video
        let recording = app.attachFixture(session)
        try expect(app.dock.performKeyEquivalent(with: try enter()), "The recording dock must handle Return with video")
        try expect(files.fileExists(atPath: first.path), "Return deleted the unsaved movie")
        try app.expectCopiedReview(session, pasteboard: pasteboard)

        let invalid = root.appending(path: "missing/export.mov")
        app.exportVideo { try await video.save(to: invalid) }
        await app.videoExport?.value
        try expect(app.videoExportMessage != nil && app.videoExportMessage != "Video saved",
                   "The save must fail when the destination's parent is missing")
        try await app.resumeFixtureRecording()
        try button("Copy capture", in: recording.view).performClick(nil)
        try expect(files.fileExists(atPath: first.path), "The checkmark deleted the movie after a failed save and resume")
        try app.expectCopiedReview(session, pasteboard: pasteboard)

        let saved = root.appending(path: "saved.mov")
        app.exportVideo { try await video.save(to: saved) }
        await app.videoExport?.value
        try expect(app.videoExportMessage == "Video saved" && files.fileExists(atPath: saved.path),
                   "A successful save must leave a movie at the requested destination")
        try await app.resumeFixtureRecording()

        let second = try await video.writeFixtureClip("second.mov")
        _ = try app.dock.performKeyEquivalent(with: enter())
        try expect(files.fileExists(atPath: second.path), "A clip recorded after saving was deleted on Return")
        try app.expectCopiedReview(session, pasteboard: pasteboard)
        let final = root.appending(path: "final.mov")
        app.exportVideo { try await video.save(to: final) }
        await app.videoExport?.value
        try expect(app.videoExportMessage == "Video saved", "The export must save both clips")
        try await app.resumeFixtureRecording()
        _ = try app.dock.performKeyEquivalent(with: enter())
        try expect(session.phase == .closed && app.review == nil, "Return must close once the recording is saved")
        try expect(!files.fileExists(atPath: second.path) && files.fileExists(atPath: final.path),
                   "Closing a saved capture should remove scratch files and retain the saved movie")
    }

    private static func checkCancelWithVideo() async throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: "build/video-fixture-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let app = offscreenApp(pasteboard)
        let session = try await sampleSession()
        let video = try SilentVideo(temporaryRoot: root)
        let clip = try await video.writeFixtureClip("cancel.mov")
        app.video = video
        let recording = app.attachFixture(session)
        try button("Cancel", in: recording.view).performClick(nil)
        guard let review = app.review, app.session === session, session.phase == .review else {
            throw AppRegressionFailure.check("Cancel with unsaved video closed the capture instead of opening review")
        }
        try expect(files.fileExists(atPath: clip.path), "Cancel deleted the unsaved movie")
        try expect(try button("Save video", in: review.view).isEnabled && button("Discard", in: review.view).isEnabled,
                   "Cancel with unsaved video must offer Save video and Discard")
        try button("Discard", in: review.view).performClick(nil)
        try expect(app.session == nil && !files.fileExists(atPath: clip.path), "Discard must close and remove the movie")

        let plain = try await sampleSession()
        let plainDock = app.attachFixture(plain)
        try button("Cancel", in: plainDock.view).performClick(nil)
        try expect(app.session == nil && plain.phase == .closed, "Cancel without video must still close at once")
        try expect(pasteboard.pasteboardItems?.isEmpty != false, "Cancel must never copy")
    }

    private func expectCopiedReview(_ session: CaptureSession, pasteboard: NSPasteboard) throws {
        guard let review, session.phase == .review, dock.contentView === review.view else {
            throw AppRegressionFailure.check("Copied capture with unsaved video must show review")
        }
        try Self.expect(try Self.button("Save video", in: review.view).isEnabled, "Review must offer Save video")
        try Self.expect(try Self.button("Discard", in: review.view).isEnabled, "Review must offer Discard")
        try Self.expect(Self.allSubviews(of: review.view).compactMap { $0 as? NSTextField }.contains {
            $0.stringValue == "Copied"
        }, "Review must show Copied")
        try Self.expect(pasteboard.pasteboardItems?.map(\.types) == [[.png]],
                        "A recording must leave only its screenshot on the pasteboard")
    }

    private func resumeFixtureRecording() async throws {
        guard let review else { throw AppRegressionFailure.check("Review must be open before resuming") }
        try Self.button("Resume", in: review.view).performClick(nil)
        let job = videoJob
        job?.cancel()
        await job?.value
        try Self.expect(session?.phase == .recording, "Resume must return to the recording dock")
    }

    private static func checkScopedPicker() async throws {
        let app = AnnotateApp()
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        app.anchor = DisplayArea(id: 1, frame: bounds)
        app.pickMode = .region
        app.chosen = .display(1, region: bounds.insetBy(dx: 100, dy: 100))
        let picker = PickerDock(select: { _ in }, toggleVideo: {}, toggleVoice: {}, begin: {}, cancel: {})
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
    }

    private static func checkVideoSave() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let app = offscreenApp(pasteboard)
        let session = try await sampleSession()
        let recording = app.attachFixture(session)
        let copy = try button("Copy capture", in: recording.view)
        try expect(copy.isEnabled, "A marked capture can be copied before video save")
        var finish: CheckedContinuation<Void, Never>?
        var started: CheckedContinuation<Void, Never>?
        app.exportVideo {
            await withCheckedContinuation { pending in
                finish = pending
                started?.resume()
                started = nil
            }
            throw AppRegressionFailure.check("Synthetic video finalization failed")
        }
        if finish == nil { await withCheckedContinuation { started = $0 } }
        let wasBlocked = !copy.isEnabled
        _ = app.key(try enter())
        let keptSession = app.session === session
        let export = app.videoExport
        finish?.resume()
        await export?.value
        try expect(wasBlocked && keptSession && pasteboard.pasteboardItems?.isEmpty != false,
                   "4 · Copy ran while video finalization was held")
        try expect(copy.isEnabled && session.marks.count == 1, "4 · Failed video save prevented copy or lost screenshots")
        try expect(app.videoExportMessage == "Synthetic video finalization failed", "4 · Failed video save lost its error")
        app.exportVideo {}
        await app.videoExport?.value
        try expect(copy.isEnabled && app.videoExportMessage == "Video saved", "4 · A successful retry did not unblock copy")
    }

    private static func checkEscape() async throws {
        let app = AnnotateApp()
        let session = try await sampleSession()
        session.text = "Keep these instructions."
        app.session = session
        let recording = RecordingDock { _ in }
        app.recording = recording
        let event = try escape()
        session.arm(.pen, at: session.frame)
        try expect(app.key(event) && session.phase == .recording && !session.capturesPointer,
                   "5 · Escape did not disarm the active tool")
        session.togglePause()
        try expect(app.key(event) && session.phase == .review && session.export.images.count == 1,
                   "5 · Escape discarded a paused capture instead of opening review")
        guard let review = app.review,
              let editor = allSubviews(of: review.view).compactMap({ $0 as? NSTextView }).first else {
            throw AppRegressionFailure.check("5 · The review instructions editor is missing")
        }
        app.dock.contentView = review.view
        try expect(app.dock.makeFirstResponder(editor), "The native instructions editor could receive focus")
        try expect(!app.key(event) && session.phase == .review, "5 · Escape in the editor was intercepted")
        try expect(app.dock.makeFirstResponder(nil), "The test can leave the instructions editor")
        try expect(app.key(try escape(repeating: true)) && session.phase == .review, "5 · Repeated Escape changed review")
        try expect(app.key(event) && session.phase == .recording && session.marks.count == 1
                   && session.text == "Keep these instructions.", "5 · Escape from review did not resume with work intact")
        try expect(app.key(event) && session.phase == .review, "5 · Escape from recording did not open review")
        try button("Discard", in: app.review?.view ?? review.view).performClick(nil)
        try expect(session.phase == .closed && session.export.isEmpty, "Explicit Discard clears the session")
    }

    private static func checkEarlierScene() async throws {
        let session = try await sampleSession(twoScenes: true)
        session.undo()
        try expect(session.marks.count == 1 && session.visibleMarks.isEmpty, "The earlier scene stays off the live overlay")
        try session.review()
        let review = ReviewDock(session: session, video: false, resume: {},
                                discard: {}, captureClean: {}, saveVideo: {}, copyCapture: {}, retryVoice: {})
        session.changed = { [weak review] in review?.update() }
        try button("Remove capture", in: review.view).performClick(nil)
        try expect(session.export.images.isEmpty && session.marks.count == 0,
                   "6 · The earlier capture survived removal from review")
        session.resume()
        session.undo()
        try session.review()
        try expect(session.export.images.count == 1, "6 · Undo did not restore the removed capture")
    }

    private static func checkClear() async throws {
        let session = try await sampleSession()
        let overlay = DrawingOverlay(session: session, validateStart: { true })
        session.changed = { [weak session, weak overlay] in
            if let session { overlay?.update(session) }
        }
        let recording = RecordingDock { action in
            if case .clear = action { session.clear() }
        }
        session.arm(.pen, at: session.frame)
        recording.update(session)
        try expect(!overlay.panel.ignoresMouseEvents, "The armed overlay receives the gesture")
        try button("Clear marks", in: recording.view).performClick(nil)
        try expect(overlay.panel.ignoresMouseEvents && session.marks.count == 0,
                   "7 · Clear left the overlay armed")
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
            session.arm(.pen, at: bounds)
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
        session.arm(.pen, at: bounds)
        session.begin(at: CGPoint(x: 5, y: 5))
        session.end(at: CGPoint(x: 15, y: 15))
        await session.pendingMark?.value
    }

    func beginLast() {
        session.arm(.pen, at: bounds)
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
