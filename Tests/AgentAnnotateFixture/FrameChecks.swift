@testable import AgentAnnotateKit
import AppKit

@MainActor
struct FrameReport {
    #if DEBUG
    static let build = "debug"
    #else
    static let build = "release"
    #endif

    static func header() {
        print("Build: \(build). Times are main-thread milliseconds, median / p95 / worst.")
        print(line("Scenario", "per event and frame", "handler only", "main CPU", "longest work between", "views drawn", "overlay redrawn"))
    }

    static func line(_ name: String, _ columns: String...) -> String {
        ([name.padding(toLength: 62, withPad: " ", startingAt: 0)]
            + columns.map { $0.padding(toLength: 22, withPad: " ", startingAt: 0) }).joined(separator: "| ")
    }

    static func show(_ name: String, _ meter: FrameMeter, canvas: CGSize? = nil) {
        let area = canvas.map { size in
            String(format: "%.3f of the view", meter.ticks.map { Double($0.overlayArea / (size.width * size.height)) }.reduce(0, +)
                / Double(max(meter.ticks.count, 1)))
        }
        print(line(name, Meter.triple(meter.totals), Meter.triple(meter.ticks.map(\.handler)), Meter.triple(meter.ticks.map(\.cpu)),
                   String(format: "%.2f", meter.longestBetween),
                   String(format: "%.1f", Double(meter.ticks.map(\.views).reduce(0, +)) / Double(max(meter.ticks.count, 1))),
                   area ?? ""))
    }

    static func show(_ name: String, milliseconds: Double, blocking: Double) {
        print(line(name, String(format: "%.1f in all", milliseconds), String(format: "%.1f blocking", blocking)))
    }

    static func limit(_ what: String, _ value: Double, _ ceiling: Double, _ unit: String) throws {
        try VoiceCheck.expect(value <= ceiling, String(format: "%@: %.1f %@, over the limit of %.0f %@", what, value, unit, ceiling, unit))
    }

    static func show(_ name: String, megabytes: Double) { print(line(name, String(format: "%.0f MB", megabytes))) }
}

extension AnnotateApp {
    private static let strokeEvents = 240

    static func checkFrames(only: String? = nil) async throws {
        func wanted(_ scenario: String) -> Bool { only == nil || only == scenario }
        DrawCount.install()
        FrameReport.header()
        for display in StageDisplay.all {
            guard let frame = display.frame else {
                print("\(display.name): skipped, no connected display has this scale")
                continue
            }
            if wanted("pen") {
                for marks in [1, 30, 100] { try await stroke(display, frame, marks: marks, screenshots: 1) }
                for screenshots in [10, 30] { try await stroke(display, frame, marks: 100, screenshots: screenshots) }
            }
            if wanted("finish") {
                try await finish(display, frame)
                try await openReview(display, frame)
            }
            if wanted("eraser") { try await erase(display, frame) }
            if wanted("laser") { try await laser(display, frame) }
            if wanted("voice") { try await talk(display, frame) }
            if wanted("video") { try await film(display, frame) }
        }
        if wanted("history") { try await historyFrames() }
    }

    private static func stroke(_ display: StageDisplay, _ frame: CGRect, marks: Int, screenshots: Int) async throws {
        let stage = try FrameStage(display, frame: frame)
        defer { stage.close() }
        try await stage.take(screenshots: screenshots, marks: marks)
        let name = "\(display.name) pen, \(marks) marks, \(screenshots) screenshots"
        let meter = stage.meter()
        try await draw(stage, meter)
        FrameReport.show(name, meter, canvas: frame.size)
        let landing = stage.meter()
        landing.measure { stage.lift(stage.point(1)) }
        while stage.session.savingMark { try await landing.idle(until: 0) }
        try await landing.idle(until: Meter.wall + 100)
        FrameReport.show("  lifting the pen and landing its screenshot", landing, canvas: frame.size)
    }

    private static func finish(_ display: StageDisplay, _ frame: CGRect) async throws {
        let stage = try FrameStage(display, frame: frame)
        defer { stage.close() }
        try await stage.take(screenshots: 5, marks: 1)
        let few = Meter.footprint
        try await stage.take(screenshots: 30, marks: 100)
        let held = (Meter.footprint - few) / 25
        FrameReport.show("\(display.name) memory held per screenshot", megabytes: held)
        try FrameReport.limit("Memory held per screenshot", held, 10, "MB")
        var shown = 0
        stage.app.showViewer = { images, _ in shown = images.count }
        let opening = stage.meter()
        var began = Meter.wall
        opening.measure { stage.app.handle(.viewer) }
        while shown == 0 { try await opening.idle(until: 0) }
        FrameReport.show("\(display.name) opening the viewer on 30 screenshots", milliseconds: Meter.wall - began,
                         blocking: max(opening.totals.max() ?? 0, opening.longestBetween))
        try FrameReport.limit("Main-thread work opening the viewer on 30 screenshots", opening.longestWork, 100, "ms")
        let finishing = stage.meter()
        began = Meter.wall
        finishing.measure { stage.app.finish() }
        while stage.app.landing == nil { try await finishing.idle(until: 0) }
        FrameReport.show("\(display.name) Finish with 30 screenshots, to the clipboard", milliseconds: Meter.wall - began,
                         blocking: max(finishing.totals.max() ?? 0, finishing.longestBetween))
        try FrameReport.limit("Main-thread work in Finish with 30 screenshots", finishing.longestWork, 100, "ms")
        try VoiceCheck.expect(shown == 30 && stage.rig.pasteboard.pasteboardItems?.count == 30, "Finish must copy the 30 screenshots")
    }

    private static func openReview(_ display: StageDisplay, _ frame: CGRect) async throws {
        let stage = try FrameStage(display, frame: frame)
        defer { stage.close() }
        try await stage.take(screenshots: 30, marks: 1)
        let meter = stage.meter()
        let began = Meter.wall
        meter.measure { stage.app.showReview() }
        while stage.session.phase != .review { try await meter.idle(until: 0) }
        meter.measure {}
        while stage.app.review?.isLoading == true { try await meter.idle(until: 0) }
        let shown = Meter.wall
        meter.measure {}
        FrameReport.show("\(display.name) opening review on 30 screenshots", milliseconds: shown - began,
                         blocking: max(meter.totals.max() ?? 0, meter.longestBetween))
        try FrameReport.limit("Main-thread work opening review on 30 screenshots", meter.longestWork, 200, "ms")
    }

    private static func draw(_ stage: FrameStage, _ meter: FrameMeter) async throws {
        stage.press(stage.point(0))
        meter.settle()
        try await meter.pace(strokeEvents) { index in
            stage.drag(stage.point(Double(index + 1) / Double(strokeEvents + 1)))
        }
    }

    private static func erase(_ display: StageDisplay, _ frame: CGRect) async throws {
        for marks in [30, 100] {
            let stage = try FrameStage(display, frame: frame)
            defer { stage.close() }
            try await stage.take(screenshots: 1, marks: marks)
            stage.session.select(.eraser, at: frame)
            let meter = stage.meter()
            try await draw(stage, meter)
            try VoiceCheck.expect(!stage.session.doomed.isEmpty, "The eraser drag must reach marks")
            FrameReport.show("\(display.name) eraser, \(marks) marks", meter, canvas: frame.size)
            stage.lift(stage.point(1))
        }
    }

    private static func laser(_ display: StageDisplay, _ frame: CGRect) async throws {
        let stage = try FrameStage(display, frame: frame, video: true)
        defer { stage.close() }
        try await stage.take(screenshots: 1, marks: 100)
        stage.session.select(.laser, at: frame)
        let meter = stage.meter()
        try await draw(stage, meter)
        FrameReport.show("\(display.name) laser, 100 marks", meter, canvas: frame.size)
        stage.lift(stage.point(1))
        let fading = stage.meter()
        try await fading.pace(strokeEvents) { _ in }
        FrameReport.show("  laser fading out", fading, canvas: frame.size)
    }

    private static func talk(_ display: StageDisplay, _ frame: CGRect) async throws {
        let stage = try FrameStage(display, frame: frame, voice: true)
        defer { stage.close() }
        try await stage.take(screenshots: 1, marks: 30)
        try await VoiceCheck.waitUntil("the scripted microphone opens") { stage.rig.microphone.isOpen }
        let quiet = stage.meter()
        try await quiet.pace(strokeEvents) { index in
            if index % 12 == 0 { stage.rig.microphone.speak(speech(0.1, frequency: 0.07)) }
        }
        try VoiceCheck.expect((stage.app.voice?.level ?? 0) > 0, "The microphone level must reach the recorder")
        FrameReport.show("\(display.name) microphone level, no drawing", quiet, canvas: frame.size)
        let meter = stage.meter()
        stage.press(stage.point(0))
        meter.settle()
        try await meter.pace(strokeEvents) { index in
            if index % 12 == 0 { stage.rig.microphone.speak(speech(0.1, frequency: 0.07)) }
            stage.drag(stage.point(Double(index + 1) / Double(strokeEvents + 1)))
        }
        FrameReport.show("\(display.name) pen while talking, 30 marks", meter, canvas: frame.size)
    }

    private static func film(_ display: StageDisplay, _ frame: CGRect) async throws {
        let stage = try FrameStage(display, frame: frame, video: true)
        defer { stage.close() }
        try await stage.take(screenshots: 1, marks: 30)
        let file = URL(fileURLWithPath: "build/frames-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: file) }
        let feed = try ScreenFeed(url: file, width: Int(frame.width * display.scale), height: Int(frame.height * display.scale))
        let meter = stage.meter()
        var failure: (any Error)?
        var sends: [Double] = []
        stage.press(stage.point(0))
        meter.settle()
        try await meter.pace(strokeEvents) { index in
            if index % 4 == 0 {
                let began = Meter.wall
                do { try feed.send() } catch { failure = error }
                sends.append(Meter.wall - began)
            }
            stage.drag(stage.point(Double(index + 1) / Double(strokeEvents + 1)))
        }
        if let failure { throw failure }
        FrameReport.show("\(display.name) pen while a movie is written, 30 marks", meter, canvas: frame.size)
        print(FrameReport.line("  handing one frame to the movie writer", Meter.triple(sends)))
        try await feed.finish()
    }

    private static func historyFrames() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        guard let keeper = app.history else { throw VoiceFailure(message: "History is missing") }
        defer { keeper.stop() }
        let store = keeper.store
        let shots = try (0..<4).map { index in
            try InkDrawing.png(ShotSource.render(index, size: CGSize(width: 1512, height: 982), scale: 2))
        }
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        for index in 0..<100 {
            let finished = Date(timeIntervalSinceNow: -Double(index) * 6 * 3600 - 60)
            let folder = store.root.appendingPathComponent(String(format: "session %03d", index), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let count = index == 0 ? 10 : 2
            for shot in 0..<count { try shots[(index + shot) % shots.count].write(to: folder.appendingPathComponent("\(shot + 1).png")) }
            let notes = "Spoken notes:\n" + (1...count).map { "[\($0)] The row jumps when I tick it, so keep its height fixed." }.joined(separator: "\n")
            try SessionStore.write(SessionManifest(
                startedAt: finished.addingTimeInterval(-60), finishedAt: finished, target: "Window \(index)", copiedText: notes,
                instructions: "Fix both rows.", spokenNotes: notes, screenshots: (1...count).map { "\($0).png" }, video: nil,
                videoSeconds: nil, voice: [], voiceProvider: nil, voiceModel: nil, notesShots: []), in: folder)
        }
        guard app.settings == nil else { throw VoiceFailure(message: "Settings opened early") }
        let opened = Meter.wall
        let spent = Meter.cpu
        let page = try HistoryUI.page(app)
        let opening = Meter.cpu - spent
        guard let window = app.settings?.window, let scroll = page.content.enclosingScrollView else {
            throw VoiceFailure(message: "History did not open")
        }
        FrameReport.show("History, opening 100 sessions", milliseconds: Meter.wall - opened, blocking: Meter.wall - opened)
        try FrameReport.limit("Main-thread work opening 100 sessions", opening, 500, "ms")
        try VoiceCheck.expect(page.sessions.count == 100, "History must list the 100 stored sessions")
        let first = FrameMeter([window])
        first.measure {}
        try await first.idle(until: Meter.wall + 1_000)
        FrameReport.show("  its first frame and the second after it", first)
        let meter = FrameMeter([window])
        let reach = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
        try VoiceCheck.expect(reach > 5_000, "The list must scroll past 100 rows, it reaches \(reach)")
        try await meter.pace(strokeEvents) { index in
            scroll.contentView.scroll(to: CGPoint(x: 0, y: reach * Double(index) / Double(strokeEvents)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        FrameReport.show("History, scrolling 100 sessions in 2 s", meter)
        try FrameReport.limit("Views drawn per scroll step", Double(meter.ticks.map(\.views).max() ?? 0), 60, "views")
        let unchanged = try await step("History, focusing the window with nothing changed", [window]) { page.refresh() }
        try FrameReport.limit("Views drawn when nothing changed", Double(unchanged.ticks[0].views), 0, "views")
        try FileManager.default.removeItem(at: store.root.appendingPathComponent("session 050"))
        try await step("History, refreshing the list after a change", [window]) { page.refresh() }
        try await step("History, opening a session of 10 screenshots", [window]) { page.open("session 000") }
        var viewer: SessionViewer?
        try await step("Viewer, opening a stored screenshot", []) {
            app.openViewer(.stored("session 000"), at: 0)
            viewer = app.viewer
            viewer?.panel.displayIfNeeded()
        }
        guard let viewer else { throw VoiceFailure(message: "The viewer did not open") }
        let pictures = FrameMeter([viewer.panel])
        try await pictures.pace(9, every: 250) { _ in viewer.step(1) }
        FrameReport.show("Viewer, stepping through 10 screenshots", pictures)
        try FrameReport.limit("Views drawn per viewer step", Double(pictures.ticks.map(\.views).max() ?? 0), 10, "views")
        viewer.close()
        app.settings?.window.close()
    }

    @discardableResult
    private static func step(_ name: String, _ windows: [NSWindow], _ act: () -> Void) async throws -> FrameMeter {
        let meter = FrameMeter(windows)
        meter.measure(act)
        try await meter.idle(until: Meter.wall + 500)
        FrameReport.show(name, meter)
        return meter
    }
}
