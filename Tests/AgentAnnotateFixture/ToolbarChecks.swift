@testable import AgentAnnotateKit
import AppKit
import Carbon.HIToolbox

extension AnnotateApp {
    static func checkToolbar() async throws {
        var failures: [String] = []
        for (name, check) in ToolbarCheck.markChecks + ToolbarCheck.noticeChecks + ToolbarCheck.voiceChecks {
            do { try await check() } catch { failures.append("\(name): \(error.localizedDescription)") }
        }
        if !failures.isEmpty { throw VoiceFailure(message: failures.joined(separator: "\n")) }
        print("New screenshots, undo across them, mark layers, drags, Clear marks, countdowns, the preview, fades and voice during a recording passed")
    }
}

@MainActor
enum ToolbarCheck {
    static let markChecks: [(String, @MainActor () async throws -> Void)] = [
        ("a picture that moves", movingPicture), ("a mark after undo", markAfterUndo),
        ("a visit to the app", visitEndsScreenshot), ("New screenshot", newScreenshot), ("New screenshot while saving", endsWhileSaving),
        ("undo across screenshots", undoAcrossScreenshots), ("old marks stay out", oldMarksStayOut),
        ("saving keeps the stroke", savingKeepsStroke), ("layers match the export", layersMatch), ("drag", dragIsLocal),
        ("the captures stack", stackShowsTheNewestMark),
    ]

    static func steady(_ rig: VoiceRig, size: CGFloat = 400, at origin: CGPoint = .zero) throws -> CaptureSession {
        let bounds = CGRect(origin: origin, size: CGSize(width: size, height: size))
        guard let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw VoiceFailure(message: "Could not allocate generated pixels") }
        context.setFillColor(CGColor(gray: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        guard let image = context.makeImage() else { throw VoiceFailure(message: "Could not make a frame") }
        return CaptureSession(target: .display(1, region: bounds), frame: bounds) { _ in
            CapturedFrame(image: image, frame: bounds, captured: rig.microphone.now)
        }
    }

    static func recording(_ rig: VoiceRig, voice: Bool? = false, at origin: CGPoint = .zero) throws
        -> (app: AnnotateApp, session: CaptureSession, dock: RecordingDock, overlay: DrawingOverlay) {
        let app = rig.app(voice: voice)
        let session = try steady(rig, at: origin)
        let dock = app.attachVoiceFixture(session)
        let overlay = DrawingOverlay(session: session, validateStart: { true })
        app.overlay = overlay
        app.updateSession()
        return (app, session, dock, overlay)
    }

    static func stackShowsTheNewestMark() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let (app, session, dock, _) = try recording(rig)
        for y in [100.0, 300.0] {
            await line(session, y: y)
            try await VoiceCheck.waitUntil("the stack shows the mark at \(y)") {
                guard let shown = dock.captures.thumbnails.first?.tiffRepresentation else { return false }
                return !session.shots.isDrawing && shown == session.recentThumbnails(1, height: 25).first?.tiffRepresentation
            }
        }
        app.teardown()
    }

    static func stroke(_ session: CaptureSession, _ points: [CGPoint]) async {
        session.begin(at: points[0])
        for point in points.dropFirst() { session.drag(to: point) }
        session.end(at: points[points.count - 1])
        await session.pendingMark?.value
    }

    static func line(_ session: CaptureSession, y: CGFloat) async {
        await stroke(session, [CGPoint(x: 40, y: y), CGPoint(x: 300, y: y)])
    }

    static func press(_ app: AnnotateApp, _ code: Int, _ key: String, _ flags: NSEvent.ModifierFlags = []) throws {
        try VoiceCheck.expect(app.key(try ShortcutCheck.event(code, key, flags)), "\(key) must be handled while recording")
    }

    static func backgrounds(_ session: CaptureSession) throws -> [CGFloat] {
        try session.markedExport().images.map { CGFloat(try pixels(InkDrawing.image($0), scale: 1)[0]) / 255 }
    }

    static func near(_ found: [CGFloat], _ expected: [CGFloat]) -> Bool {
        found.count == expected.count && zip(found, expected).allSatisfy { abs($0 - $1) < 0.05 }
    }

    static func short(_ session: CaptureSession, y: CGFloat) async {
        await stroke(session, [CGPoint(x: 10, y: y), CGPoint(x: 30, y: y)])
    }

    static func movingPicture() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let session = try rig.session()
        _ = app.attachVoiceFixture(session)
        await short(session, y: 10)
        app.handle(.tool(.arrow))
        await short(session, y: 20)
        let shown = try backgrounds(session)
        try VoiceCheck.expect(session.screenshotCount == 1 && session.visibleMarks.count == 2 && near(shown, [0.75]),
                              "A picture that changes between two marks must stay one screenshot with both marks and the newest picture, "
                              + "got \(session.screenshotCount) with \(session.visibleMarks.count) marks over \(shown)")
        session.updateFrame(CGRect(x: 8, y: 8, width: 40, height: 40))
        await short(session, y: 30)
        try VoiceCheck.expect(session.screenshotCount == 1, "A window that only moved must keep its screenshot")
        session.updateFrame(CGRect(x: 8, y: 8, width: 60, height: 40))
        try VoiceCheck.expect(session.visibleMarks.isEmpty, "Marks must leave a target whose size changed")
        await short(session, y: 30)
        try VoiceCheck.expect(session.screenshotCount == 2, "A changed size must start a new screenshot")
        app.teardown()
    }

    static func markAfterUndo() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let session = try rig.session()
        _ = app.attachVoiceFixture(session)
        await short(session, y: 10)
        app.handle(.tool(nil))
        app.handle(.tool(.pen))
        await short(session, y: 20)
        app.handle(.undo)
        app.handle(.undo)
        try VoiceCheck.expect(session.visibleMarks.map(\.points.first?.y) == [10], "Undo must show the screenshot from before the visit")
        session.begin(at: CGPoint(x: 10, y: 30))
        let left = session.settledMarks.isEmpty
        session.end(at: CGPoint(x: 30, y: 30))
        await session.pendingMark?.value
        let shown = try backgrounds(session)
        try VoiceCheck.expect(near(shown, [0.47, 1]),
                              "A mark drawn after undo reaches a finished screenshot must not replace that screenshot's picture, got \(shown)")
        try VoiceCheck.expect(left && session.visibleMarks.map(\.points.first?.y) == [30],
                              "The finished screenshot's marks must leave as the new stroke starts")
        app.teardown()
    }

    static func visitEndsScreenshot() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let visits: [(String, (AnnotateApp) throws -> Void)] = [
            ("Use the app, then a tool", { app in
                app.handle(.tool(nil))
                app.handle(.tool(.eraser))
            }),
            ("holding Space", { app in
                rig.spaceIsDown = true
                app.borrowPointer()
                rig.spaceIsDown = false
                app.endBorrowedPointer()
            }),
            ("Pause, then Resume", { app in
                app.togglePause()
                app.togglePause()
            }),
        ]
        for (name, visit) in visits {
            let (app, session, dock, overlay) = try recording(rig)
            await line(session, y: 100)
            await line(session, y: 140)
            try VoiceCheck.expect(session.screenshotCount == 1 && overlay.canvas.shown.count == 2,
                                  "Two marks in a row must share a screenshot before \(name)")
            try visit(app)
            try VoiceCheck.expect(session.visibleMarks.isEmpty && overlay.canvas.shown.isEmpty && overlay.effects.leaving.count == 2,
                                  "\(name) must fade the finished screenshot's marks at once, left \(overlay.canvas.shown.count), "
                                  + "fading \(overlay.effects.leaving.count)")
            app.handle(.tool(.pen))
            await line(session, y: 180)
            try VoiceCheck.expect(session.screenshotCount == 2 && session.visibleMarks.count == 1 && dock.captures.count == 2,
                                  "The mark after \(name) must start a new screenshot even when the picture is the same, got \(session.screenshotCount)")
            app.teardown()
        }
    }

    static func newScreenshot() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, dock, overlay) = try recording(rig)
        let add = try VoiceCheck.button("New screenshot", in: dock.view)
        try VoiceCheck.expect(!add.isEnabled && add.toolTip == "New screenshot · S", "+ must be off with no marks on screen, tip \(add.toolTip ?? "nil")")
        try press(app, kVK_ANSI_S, "s")
        await line(session, y: 100)
        let flashes = overlay.effects.flashes
        try VoiceCheck.expect(add.isEnabled && flashes == 1 && session.screenshotCount == 1, "The first mark must flash once and enable +")
        try press(app, kVK_ANSI_S, "s")
        try VoiceCheck.expect(session.visibleMarks.isEmpty && session.marks.count == 1 && !add.isEnabled && session.tool == .pen,
                              "S must end the screenshot, keep its mark and the tool")
        try press(app, kVK_ANSI_S, "s")
        await line(session, y: 100)
        add.performClick(nil)
        await line(session, y: 100)
        try VoiceCheck.expect(session.screenshotCount == 3 && overlay.effects.flashes == 3 && dock.captures.count == 3,
                              "S and + must each lead to one more screenshot, got \(session.screenshotCount)")
        app.teardown()

        var custom = Shortcuts()
        custom.set(Command.newScreenshot.standard, for: .pen)
        try VoiceCheck.expect(custom.combo(.newScreenshot) == nil
                              && custom.command(for: try ShortcutCheck.event(kVK_ANSI_S, "s")) == .pen,
                              "A key the user already gave another tool must stay with that tool")
    }

    static func endsWhileSaving() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let session = try rig.session()
        _ = app.attachVoiceFixture(session)
        rig.holdingShots = true
        session.begin(at: CGPoint(x: 10, y: 10))
        session.end(at: CGPoint(x: 30, y: 10))
        app.handle(.newScreenshot)
        let cleared = session.visibleMarks.isEmpty
        let saving = session.pendingMark
        rig.releaseShots()
        await saving?.value
        try VoiceCheck.expect(cleared, "S while a mark is saving must clear it from the screen at once")
        try VoiceCheck.expect(session.marks.count == 1 && session.visibleMarks.isEmpty && session.marksOnScreen == 0,
                              "The saved mark must stay in its own finished screenshot")
        app.teardown()
    }

    static func undoAcrossScreenshots() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, _, _) = try recording(rig)
        await line(session, y: 100)
        await line(session, y: 140)
        app.handle(.newScreenshot)
        await line(session, y: 180)
        app.handle(.undo)
        try VoiceCheck.expect(session.marks.count == 2 && session.visibleMarks.isEmpty, "The first undo must take the new screenshot's mark")
        app.handle(.undo)
        try VoiceCheck.expect(session.marks.count == 2 && session.visibleMarks.count == 2,
                              "Undo reaching an earlier screenshot must first show its marks, not change them unseen")
        app.handle(.undo)
        try VoiceCheck.expect(session.marks.count == 1 && session.visibleMarks.count == 1, "The next undo must take one of them")
        app.handle(.redo)
        app.handle(.redo)
        try VoiceCheck.expect(session.marks.count == 3 && session.visibleMarks.map(\.points.first?.y) == [180],
                              "Redo must bring each mark back on the screenshot it belongs to")
        app.teardown()
    }

    static func oldMarksStayOut() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, _, overlay) = try recording(rig)
        await line(session, y: 100)
        app.handle(.newScreenshot)
        try VoiceCheck.expect(overlay.canvas.sheet == nil && overlay.effects.leaving.count == 1 && overlay.effects.panel.sharingType == .none,
                              "Fading marks must leave the recorded drawing window at once and fade in one no capture sees")
        await line(session, y: 300)
        let images = try session.markedExport().images
        func red(_ data: Data, y: Int) throws -> Bool {
            let pixel = try pixels(InkDrawing.image(data), scale: 1)
            let at = ((400 - y) * 400 + 100) * 4
            return pixel[at] > 200 && pixel[at + 1] < 120
        }
        try VoiceCheck.expect(images.count == 2 && (try red(images[0], y: 100)) && !(try red(images[0], y: 300))
                              && (try red(images[1], y: 300)) && !(try red(images[1], y: 100)),
                              "Each screenshot must carry only its own marks")
        app.teardown()
    }

    static func savingKeepsStroke() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let session = try rig.session()
        let dock = app.attachVoiceFixture(session)
        rig.holdingShots = true
        session.begin(at: CGPoint(x: 10, y: 10))
        session.end(at: CGPoint(x: 30, y: 10))
        try VoiceCheck.expect(session.savingMark && session.visibleMarks.count == 1, "A stroke must stay on screen while its screenshot saves")
        try VoiceCheck.expect(try VoiceCheck.button("Pen", in: dock.tools).isEnabled && (try VoiceCheck.button("Undo", in: dock.tools).isEnabled),
                              "The toolbar must not blink off while a mark saves")
        app.handle(.undo)
        rig.releaseShots()
        try await VoiceCheck.waitUntil("the undo runs after the save") { !session.savingMark && session.marks.canRedo }
        try VoiceCheck.expect(session.marks.count == 0, "Undo during a save must take that mark once it is saved")
        app.teardown()
    }

    static func pixels(_ image: CGImage, scale: CGFloat) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                          bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw VoiceFailure(message: "Could not read pixels") }
        return bytes
    }

    static func picture(_ side: Int, _ draw: (CGContext) -> Void) throws -> [UInt8] {
        guard let context = CGContext(data: nil, width: side * 2, height: side * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw VoiceFailure(message: "Could not allocate generated pixels") }
        context.scaleBy(x: 2, y: 2)
        draw(context)
        guard let image = context.makeImage() else { throw VoiceFailure(message: "Could not make a frame") }
        return try pixels(image, scale: 2)
    }

    static func expectMatch(_ canvas: InkView, _ marks: [InkMark], _ when: String) throws {
        let expected = try picture(400) { InkDrawing.draw(marks, in: $0) }
        let sheet = canvas.sheet?.picture
        let shown = try picture(400) {
            if let sheet { $0.draw(sheet, in: CGRect(x: 0, y: 0, width: 400, height: 400)) }
            for group in [canvas.arriving, canvas.live].compactMap(\.self) { group.layer.render(in: $0) }
        }
        let off = zip(expected, shown).filter { abs(Int($0) - Int($1)) > 48 }.count
        let inked = expected.filter { $0 > 0 }.count
        try VoiceCheck.expect(sheet?.width ?? 800 == 800 && inked > 100 && off * 5000 < inked,
                              "The marks on screen must look like the exported ones \(when): \(off) of \(inked) inked values differ")
    }

    static func sample(_ count: Int) -> [InkMark] {
        (0..<count).map { index in
            let at = CGPoint(x: 30 + CGFloat(index * 37 % 330), y: 30 + CGFloat(index * 53 % 330))
            let far = CGPoint(x: 30 + CGFloat(index * 91 % 330), y: 30 + CGFloat(index * 17 % 330))
            return switch index % 5 {
            case 0: InkMark(scene: 1, tool: .pen, points: [at, CGPoint(x: at.x, y: far.y), far], pin: 0)
            case 1: InkMark(scene: 1, tool: .arrow, points: [at, far], pin: 0)
            case 2: InkMark(scene: 1, tool: .rectangle, points: [at, far], pin: 0)
            case 3: InkMark(scene: 1, tool: .pin, points: [at], pin: index)
            default: InkMark(scene: 1, tool: .pen, points: [at], pin: 0)
            }
        }
    }

    static func layersMatch() async throws {
        let canvas = InkView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        let marks = sample(20)
        for count in 1...marks.count {
            let live = InkMark(scene: 0, tool: marks[count - 1].tool, points: marks[count - 1].points, pin: marks[count - 1].pin)
            canvas.show(Array(marks.prefix(count - 1)), live: live)
            let pages = canvas.sheet?.pages ?? 0
            let waiting = canvas.arriving?.marks ?? []
            canvas.show(Array(marks.prefix(count)))
            try VoiceCheck.expect(canvas.sheet?.pages == pages && canvas.arriving?.marks == waiting + [marks[count - 1]],
                                  "Mark \(count) must land as its own layer while the picture is painted off the main thread")
            guard [1, 5, 9, 20].contains(count) else { continue }
            try expectMatch(canvas, Array(marks.prefix(count)), "as mark \(count) lands")
            await canvas.sheet?.painting?.value
            try VoiceCheck.expect(canvas.arriving == nil && canvas.sheet?.marks == Array(marks.prefix(count)),
                                  "Mark \(count) must move into the picture once it is painted")
            try expectMatch(canvas, Array(marks.prefix(count)), "after \(count) marks")
        }
        let painted = canvas.sheet?.pages ?? 0
        var erased = marks
        let gone = erased.remove(at: 4)
        try VoiceCheck.expect(canvas.show(erased).marks == [gone] && canvas.sheet?.pages == painted + 1,
                              "Erasing must redraw the picture once and report the mark that left so it can fade")
        try expectMatch(canvas, erased, "after one is erased")
        canvas.show(marks, fades: true)
        try VoiceCheck.expect(canvas.arriving?.marks == [gone], "A mark that returns must fade in by itself")
        try expectMatch(canvas, erased + [gone], "while the erased one returns")
        let before = canvas.sheet?.pages ?? 0
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while canvas.arriving != nil, canvas.sheet?.painting == nil, ContinuousClock.now < deadline { await Task.yield() }
        try VoiceCheck.expect(canvas.arriving?.marks == [gone] && canvas.sheet?.painting != nil && canvas.sheet?.pages == before,
                              "A mark that has faded in must stay its own layer until the picture holds it")
        await canvas.sheet?.painting?.value
        try VoiceCheck.expect(canvas.arriving == nil && canvas.sheet?.marks == marks, "The picture must take in the mark that returned")
        canvas.show(marks.map { mark in
            var doomed = mark
            doomed.doomed = mark == marks[3]
            return doomed
        })
        try VoiceCheck.expect(canvas.doomed?.marks.count == 1, "Marks under the eraser must be covered on their own")
        canvas.show(erased)
        let whole = canvas.sheet
        let left = canvas.show([])
        try VoiceCheck.expect(left.sheet === whole && left.marks.count == erased.count && canvas.sheet == nil,
                              "A finished screenshot must leave as one picture")
        for (name, next) in [("a new screenshot", []), ("undo", Array(marks.prefix(4)))] {
            canvas.show(Array(marks.prefix(4)))
            canvas.show(Array(marks.prefix(4)), live: marks[4])
            canvas.show(Array(marks.prefix(5)))
            let painting = canvas.sheet?.painting
            let left = canvas.show(next)
            await painting?.value
            try VoiceCheck.expect(painting != nil && left.sheet == nil && left.marks.contains(marks[4]) && canvas.arriving == nil
                                  && canvas.sheet?.marks ?? [] == next,
                                  "\(name.capitalized) while a mark's picture is painted must take the mark off and keep the late picture out")
        }

        let screen = InkView(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        let many = sample(101)
        screen.show(Array(many.prefix(99)))
        screen.show(Array(many.prefix(100)))
        screen.show(Array(many.prefix(100)), live: many[100])
        for (name, next) in [("landing a mark", many), ("undo", Array(many.prefix(100))), ("redo", many)] {
            let start = ContinuousClock.now
            screen.show(next)
            print(String(format: "  %@ over 100 marks at 5120 by 2880: %.2f ms", name, (ContinuousClock.now - start) / .milliseconds(1)))
        }
    }

    static func dragIsLocal() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, _, overlay) = try recording(rig)
        await line(session, y: 20)
        for index in 0..<100 {
            let points = (0..<60).map { CGPoint(x: 20 + CGFloat($0) * 6, y: 40 + CGFloat(index) * 3 + CGFloat($0 % 5)) }
            _ = session.marks.add(scene: 1, tool: .pen, points: points)
        }
        app.updateSession()
        var refreshes = 0
        session.changed = { refreshes += 1 }
        let sheet = overlay.canvas.sheet
        let pages = sheet?.pages
        for tool in [InkTool.pen, .laser, .eraser] {
            session.select(tool, at: session.frame)
            overlay.canvas.start?(CGPoint(x: 20, y: 380))
            refreshes = 0
            var times: [Double] = []
            for step in 0..<240 {
                let start = ContinuousClock.now
                overlay.canvas.move?(CGPoint(x: 20 + CGFloat(step), y: tool == .pen ? 380 : 380 - CGFloat(step)))
                CATransaction.flush()
                times.append((ContinuousClock.now - start) / .milliseconds(1))
            }
            times.sort()
            print(String(format: "  %@ drag over 100 marks: p95 %.2f ms, worst %.2f ms", tool.name, times[228], times[239]))
            try VoiceCheck.expect(refreshes == 0, "A \(tool.name) drag must not refresh the toolbar, got \(refreshes)")
            try VoiceCheck.expect(overlay.canvas.sheet === sheet && sheet?.pages == pages, "A \(tool.name) drag must leave the finished marks' picture alone")
            session.releasePointer()
        }
        app.teardown()
    }
}
