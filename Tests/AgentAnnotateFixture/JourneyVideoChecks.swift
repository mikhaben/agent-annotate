@testable import AgentAnnotateKit
import AVFoundation

@MainActor
extension JourneyCheck {
    static let videoChecks: [(String, @MainActor () async throws -> Void)] = [
        ("soundtrack alignment", soundtrackAlignment), ("recorded soundtrack", recordedSoundtrack),
        ("window geometry", windowGeometry), ("clipboard before movie", clipboardBeforeMovie),
        ("movie not written", movieNotWritten),
    ]

    static func videoRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "annotate-journey-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func tone(_ seconds: Double, loudAt marks: [Double]) -> [Float] {
        var samples = [Float](repeating: 0, count: Int(seconds * VoiceAudio.sampleRate))
        for mark in marks {
            let start = Int((mark * VoiceAudio.sampleRate).rounded())
            for index in start..<min(samples.count, start + 1_600) { samples[index] = 0.5 }
        }
        return samples
    }

    static func expectLoud(in movie: URL, at expected: [Double], _ message: String) async throws {
        let heard = try await ClipFixture.loud(in: movie).map(\.lowerBound)
        try VoiceCheck.expect(heard.count == expected.count && zip(heard, expected).allSatisfy { abs($0 - $1) < 0.005 },
                              "\(message), expected \(expected) s, heard \(heard) s")
    }

    static func soundtrackAlignment() async throws {
        let root = try videoRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let video = try SilentVideo(temporaryRoot: root)
        try await video.addClip("1.mov", from: 10, to: 12, frames: [(10.3, 60)])
        try await video.addClip("2.mov", from: 15, to: 16.5, frames: [(15.2, 200), (16.8, 20)])
        let samples = tone(3.4, loudAt: [11.7 - 10.1, 1.9 + 0.5])
        let voice = VoiceRecorder.stretches(samples, from: clock(10.1), pauses: [.init(from: clock(12), to: clock(15))])
        try VoiceCheck.expect(voice.map(\.start) == [clock(10.1), clock(15)] && voice.map(\.samples.count) == [30_400, 24_000],
                              "A paused take must split where the clock jumped, got \(voice.map { ($0.start, $0.samples.count) })")
        let movie = root.appending(path: "aligned.mov")
        try await video.save(to: movie, voice: voice)
        let length = try await AVURLAsset(url: movie).load(.duration).seconds
        try VoiceCheck.expect(abs(length - 3.5) < 0.01, "The movie must run from Start to Pause and from Resume to Finish, got \(length) s")
        try await expectLoud(in: movie, at: [1.7, 2.5], "Speech must sit where it was said, even over a still screen")
        let shades = [try await ClipFixture.shade(in: movie, at: 0.05), try await ClipFixture.shade(in: movie, at: 1.9),
                      try await ClipFixture.shade(in: movie, at: 2.05), try await ClipFixture.shade(in: movie, at: 3.4)]
        try VoiceCheck.expect(abs(shades[0] - shades[1]) < 12 && abs(shades[2] - shades[3]) < 12 && shades[2] - shades[1] > 80,
                              "The picture must hold its last frame until Pause and drop frames after Finish, got \(shades)")
        video.discard()
    }

    static func recordedSoundtrack() async throws {
        let root = try videoRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig(takes: [(tone(1, loudAt: [0.7]), clock(10))], replies: [.text("Aligned.")])
        defer { rig.finish() }
        let (app, _, _) = try await recording(rig, voice: true)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        app.handle(.pause)
        rig.microphone.speak([Float](repeating: 0.5, count: 32_000))
        app.handle(.pause)
        rig.microphone.speak(tone(1, loudAt: [0.4]))
        let video = try SilentVideo(temporaryRoot: root)
        try await video.addClip("1.mov", from: 10, to: 11, frames: [(10.2, 60)])
        try await video.addClip("2.mov", from: 13, to: 14, frames: [(13.2, 200)])
        app.video = video
        let movie = root.appending(path: "kept.mov")
        rig.archive.inspect = { session in
            if let video = session.video { try FileManager.default.copyItem(at: video, to: movie) }
        }
        rig.script.hold()
        _ = app.key(try VoiceCheck.enter())
        let pressed = app.finishClock
        rig.microphone.speak([Float](repeating: 0.5, count: 16_000))
        try VoiceCheck.expect(pressed == clock(14) && app.finishClock == pressed,
                              "The video must end when Finish was pressed, not when the transcript arrives")
        rig.script.release()
        try await VoiceCheck.waitUntil("the result lands") { app.landing != nil && app.landingJob == nil }
        try await expectLoud(in: movie, at: [0.7, 1.4], "A paused take must line up with both clips")
        app.teardown()
    }

    static func windowGeometry() throws {
        let left = DisplayArea(id: 1, frame: CGRect(x: 0, y: 0, width: 1_000, height: 800))
        let right = DisplayArea(id: 2, frame: CGRect(x: 1_000, y: 0, width: 1_000, height: 800))
        let inside = CGRect(x: 100, y: 100, width: 300, height: 200)
        let hanging = CGRect(x: -100, y: 700, width: 300, height: 200)
        let across = CGRect(x: 900, y: 100, width: 300, height: 200)
        let whole = CaptureGeometry.part(of: inside, on: [left, right])
        let cut = CaptureGeometry.part(of: hanging, on: [left, right])
        let larger = CaptureGeometry.part(of: across, on: [left, right])
        try VoiceCheck.expect(whole?.region == inside && whole?.display == left,
                              "A window inside a display must record whole")
        try VoiceCheck.expect(cut?.region == CGRect(x: 0, y: 700, width: 200, height: 100) && cut?.display == left,
                              "A window hanging off a display must record the part on it, got \(String(describing: cut))")
        try VoiceCheck.expect(larger?.region == CGRect(x: 1_000, y: 100, width: 200, height: 200) && larger?.display == right,
                              "A window across two displays must record on the one showing most of it")
        try VoiceCheck.expect(CaptureGeometry.part(of: inside.offsetBy(dx: 5_000, dy: 0), on: [left, right]) == nil,
                              "A window on no display has nothing to record")
    }

    static func clipboardBeforeMovie() async throws {
        let root = try videoRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, _, _) = try await recording(rig)
        let video = try SilentVideo(temporaryRoot: root)
        _ = try await video.writeFixtureClip("1.mov")
        app.video = video
        var movieFirst: Bool?
        rig.copying = { movieFirst = FileManager.default.fileExists(atPath: video.directory.appending(path: "Session.mov").path) }
        _ = app.key(try VoiceCheck.enter())
        var replies: [Bool] = []
        try VoiceCheck.expect(app.landingJob != nil && app.landing == nil
                              && app.decideQuit { replies.append($0) } == .terminateLater && rig.quitQuestions.isEmpty,
                              "Quit must wait for a result that is still landing, asked \(rig.quitQuestions)")
        try await VoiceCheck.waitUntil("the landing answers Quit") { !replies.isEmpty }
        try VoiceCheck.expect(movieFirst == false, "The clipboard must not wait for the movie")
        try VoiceCheck.expect(replies == [true] && rig.archive.saved.count == 1 && rig.archive.saved[0].video != nil,
                              "Quit must go ahead once History has the session and its video")
        app.teardown()
    }

    static func movieNotWritten() async throws {
        let root = try videoRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, _) = try await recording(rig)
        let video = try SilentVideo(temporaryRoot: root)
        let clip = video.directory.appending(path: "broken.mov")
        try Data("not a movie".utf8).write(to: clip)
        video.completed = [VideoClip(url: clip, start: 0)]
        app.video = video
        try await finish(app)
        try VoiceCheck.expect(app.landing?.movieError != nil && !app.landingIsSafe
                              && app.resultNotice?.actionTitles.prefix(2) == ["Retry save", "Discard"],
                              "A movie that could not be written must offer Retry save and Discard, got \(app.resultNotice?.actionTitles ?? [])")
        _ = app.key(try VoiceCheck.escape())
        try VoiceCheck.expect(app.session === session && FileManager.default.fileExists(atPath: clip.path),
                              "Escape must not drop a recording that is not in History")
        app.teardown()
    }
}
