@testable import AgentAnnotateKit
import AppKit
import Carbon.HIToolbox
import VikyEngineCore

@MainActor
extension ToolbarCheck {
    static let voiceChecks: [(String, @MainActor () async throws -> Void)] = [
        ("voice joins a recording", voiceJoins), ("voice gaps", voiceGaps), ("quick toggling", quickToggling),
        ("voice while paused", voiceWhilePaused), ("denied microphone", deniedMicrophone), ("closed lid", closedLid),
        ("lid closed mid-take", lidClosedMidTake), ("picker with the lid closed", pickerLid), ("soundless take", soundlessTake),
        ("silent microphone", silentMicrophone),
        ("refused key", refusedKey),
        ("voice before Finish", voiceBeforeFinish), ("remembered voice", rememberedVoice), ("no key", noKey),
        ("keys while drawing", keysStayUnread), ("meter motion", meterMotion), ("meter range", meterRange),
        ("meter on screen", meterOnScreen), ("level of every packet", levelOfEveryPacket), ("meter tells the truth", meterTellsTheTruth),
    ]

    static func voiceJoins() async throws {
        let spoken = speech(0.5, frequency: 0.1)
        let rig = try VoiceRig(takes: [(spoken, 1_000_000_000)], replies: [.text("Joined late.")])
        defer { rig.finish() }
        let (app, session, dock, _) = try recording(rig)
        try VoiceCheck.expect(app.voice == nil && !dock.voice.isHidden && !dock.voice.selected && dock.voice.toolTip == "Turn voice on · M",
                              "With a key saved the mic must show, off, in a capture that began without voice")
        await line(session, y: 100)
        try press(app, kVK_ANSI_M, "m")
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        try VoiceCheck.expect(dock.voice.selected && dock.voice.toolTip == "Turn voice off · M" && app.wantsVoice, "M must turn voice on")
        dock.voice.performClick(nil)
        try await VoiceCheck.waitUntil("the take is transcribed") { app.voice?.spoken.count == 1 }
        try VoiceCheck.expect(!dock.voice.selected && !rig.microphone.isOpen && session.phase == .recording
                              && app.voice?.takes.first?.samples.prefix(spoken.count).elementsEqual(spoken) == true,
                              "Turning voice off must end the take, keep its audio and words and go on recording")
        try await JourneyCheck.finish(app)
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == VoiceCheck.notes("Joined late.") && app.landing?.silence == false
                              && rig.archive.saved.first?.voice.count == 1,
                              "Finish must copy and keep what was said before voice went off, got \(VoiceCheck.copiedText(rig) ?? "nil")")
        app.teardown()
    }

    static func voiceGaps() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000_000_000), (speech(0.5, frequency: 0.2), 9_000_000_000)],
                               replies: [.words([WordTiming(word: "header", start: 0.1, end: 0.3)]),
                                         .words([WordTiming(word: "footer", start: 0.2, end: 0.4)])])
        defer { rig.finish() }
        let app = rig.app(voice: true)
        let session = try rig.session()
        _ = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        rig.clock = 900_000_000
        try await VoiceCheck.mark(session)
        app.handle(.voice)
        try await VoiceCheck.waitUntil("the first take is transcribed") { app.voice?.spoken.count == 1 }
        rig.clock = 8_000_000_000
        try await VoiceCheck.mark(session)
        app.handle(.voice)
        try await VoiceCheck.waitUntil("a second take starts") { rig.microphone.opened == 2 }
        app.handle(.voice)
        try await VoiceCheck.waitUntil("the second take is transcribed") { app.voice?.spoken.count == 2 }
        try VoiceCheck.expect(session.spokenNotes == VoiceCheck.notes("[1] header\n[2] footer"),
                              "Words must stay under the screenshot they were said over across a gap, got \(session.spokenNotes ?? "nil")")
        let starts = app.voice?.takes.flatMap(\.stretches).map(\.start) ?? []
        try VoiceCheck.expect(starts == [1_000_000_000, 9_000_000_000], "The soundtrack must keep the silence between takes, got \(starts)")
        app.teardown()
    }

    static func quickToggling() async throws {
        let rig = try VoiceRig(takes: (0..<8).map { (speech(0.4, frequency: 0.1), UInt64($0 + 1) * 1_000_000_000) },
                               replies: (0..<8).map { .text("Take \($0).") })
        defer { rig.finish() }
        let (app, session, dock, _) = try recording(rig, voice: true)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        rig.script.hold()
        app.handle(.voice)
        app.handle(.voice)
        try await VoiceCheck.waitUntil("a new take starts while the last one is transcribing") {
            rig.microphone.opened == 2 && rig.microphone.isOpen && app.voice?.takes.first?.state == .transcribing
        }
        for _ in 0..<6 { app.handle(.voice) }
        for _ in 0..<40 { await Task.yield() }
        try await VoiceCheck.waitUntil("voice settles on") { dock.voice.selected && rig.microphone.isOpen }
        rig.script.release()
        app.handle(.voice)
        try await VoiceCheck.waitUntil("every take is transcribed") { app.voice?.isPending == false }
        let takes = app.voice?.takes ?? []
        try VoiceCheck.expect(takes.count == rig.microphone.opened && takes.allSatisfy { $0.state == .done && $0.timing.firstSample != nil }
                              && session.phase == .recording && !dock.voice.selected && !rig.microphone.isOpen,
                              "Fast toggling must lose no take and keep every take's timing, got \(takes.count) of \(rig.microphone.opened)")
        app.teardown()
    }

    static func voiceWhilePaused() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000), (speech(0.5, frequency: 0.1), 5_000_000_000)],
                               replies: [.text("One."), .text("Two.")])
        defer { rig.finish() }
        let (app, _, dock, _) = try recording(rig, voice: true)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        app.handle(.pause)
        app.handle(.voice)
        try await VoiceCheck.waitUntil("the paused take ends") { app.voice?.spoken.count == 1 }
        app.handle(.voice)
        try await VoiceCheck.waitUntil("voice is on again") { dock.voice.selected }
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(rig.microphone.opened == 1, "Turning voice on while paused must not listen yet")
        app.handle(.pause)
        try await VoiceCheck.waitUntil("Resume starts the new take") { rig.microphone.opened == 2 }
        app.teardown()
    }

    static func deniedMicrophone() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("Allowed.")])
        defer { rig.finish() }
        rig.access = false
        let (app, session, dock, _) = try recording(rig)
        app.handle(.voice)
        try await VoiceCheck.waitUntil("the refusal shows") { dock.noticeText != nil }
        try VoiceCheck.expect(dock.noticeText == "Voice is off: microphone access is denied." && dock.noticeActions == ["Open System Settings"]
                              && !dock.voice.selected && !app.wantsVoice && session.phase == .recording && dock.shownNotice?.close != nil,
                              "A denied microphone must say so, offer System Settings and leave the capture running, got \(dock.noticeText ?? "nil")")
        dock.shownNotice?.close?()
        try VoiceCheck.expect(dock.noticeText == nil, "The notice must close")
        rig.access = true
        app.handle(.voice)
        try await VoiceCheck.waitUntil("voice starts once allowed") { rig.microphone.isOpen && dock.voice.selected }
        app.teardown()

        rig.access = false
        let (begun, _, start, _) = try recording(rig, voice: true)
        try await VoiceCheck.waitUntil("voice is refused at the start") { begun.voice?.disabled == true }
        rig.access = true
        begun.handle(.voice)
        try await VoiceCheck.waitUntil("the mic recovers in the same capture") { start.voice.selected && rig.microphone.opened == 2 }
        begun.teardown()
    }

    static func refusedKey() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let (app, session, dock, _) = try recording(rig)
        app.keys.reject(.openai, status: 401)
        app.handle(.voice)
        try VoiceCheck.expect(dock.noticeText == "OpenAI refused the key: 401. Voice is off." && dock.noticeActions == ["Open Providers"]
                              && !dock.voice.selected && rig.accessRequests == 0 && session.phase == .recording,
                              "A refused key must name the refusal without opening the microphone, got \(dock.noticeText ?? "nil")")
        app.teardown()
    }

    static func voiceBeforeFinish() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("Last words.")])
        defer { rig.finish() }
        let (app, session, _, _) = try recording(rig, voice: true)
        await line(session, y: 100)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        app.handle(.voice)
        try await JourneyCheck.finish(app)
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == VoiceCheck.notes("Last words."), "Finish right after voice goes off must wait for its words")
        app.teardown()

        rig.holdingAccess = true
        let (asking, second, _, _) = try recording(rig, voice: false)
        await line(second, y: 100)
        asking.handle(.voice)
        try await VoiceCheck.waitUntil("the microphone is asked for") { rig.accessRequests > 1 }
        try await JourneyCheck.finish(asking)
        let opened = rig.microphone.opened
        rig.grantAccess()
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(asking.landing != nil && rig.microphone.opened == opened, "An answer that comes after Finish must not start a take")
        asking.teardown()
    }

    private static let lidNotice = "Voice is off: the MacBook’s microphone doesn’t work while the lid is closed."

    static func closedLid() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("Open again.")])
        defer { rig.finish() }
        rig.lidClosed = true
        let (app, session, dock, _) = try recording(rig, voice: true)
        try await VoiceCheck.waitUntil("the closed lid is reported") { dock.noticeText == lidNotice }
        try VoiceCheck.expect(!dock.voice.selected && rig.inputs == 0 && rig.accessRequests == 0 && session.phase == .recording,
                              "A closed lid must leave Voice off, the microphone alone and the capture running")
        app.handle(.voice)
        try VoiceCheck.expect(dock.noticeText == lidNotice && !dock.voice.selected && rig.inputs == 0, "Pressing Voice must give the same answer")
        await line(session, y: 100)
        try await JourneyCheck.finish(app)
        try VoiceCheck.expect(app.landing?.silence == false && rig.script.received.isEmpty, "A capture that never listened must not report silence")
        app.teardown()
        try VoiceCheck.expect(app.wantsVoice && rig.defaults.bool(forKey: AnnotateApp.voiceDefaultsKey), "The remembered choice must stay on")

        rig.moveLid(closed: false)
        let (next, _, opened, _) = try recording(rig, voice: nil)
        try await VoiceCheck.waitUntil("the next session listens") { rig.microphone.isOpen && opened.voice.selected }
        try VoiceCheck.expect(opened.noticeText == nil, "An open lid must leave no notice, got \(opened.noticeText ?? "nil")")
        next.teardown()

        rig.lidClosed = true
        let (off, _, _, _) = try recording(rig, voice: false)
        off.handle(.voice)
        try VoiceCheck.expect(off.voiceNotice?.text == lidNotice && !off.wantsVoice, "A closed lid must not change a choice that was off")
        off.teardown()
    }

    static func lidClosedMidTake() async throws {
        let spoken = speech(0.5, frequency: 0.1)
        let rig = try VoiceRig(takes: [(spoken, 1_000), (speech(0.5, frequency: 0.2), 9_000_000_000)],
                               replies: [.text("Before the lid."), .text("After the lid.")])
        defer { rig.finish() }
        let (app, session, dock, _) = try recording(rig, voice: true)
        await line(session, y: 100)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        rig.microphone.report(.deviceLost(AudioDevice(id: "other", name: "Other")))
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(rig.microphone.isOpen && dock.voice.selected, "Losing another device must not end the take")
        rig.moveLid(closed: true)
        try await VoiceCheck.waitUntil("the take is transcribed") { app.voice?.spoken.count == 1 }
        try VoiceCheck.expect(!rig.microphone.isOpen && !dock.voice.selected && dock.noticeText == lidNotice && app.wantsVoice
                              && app.voice?.takes.first?.samples.prefix(spoken.count).elementsEqual(spoken) == true,
                              "Closing the lid must keep what was said, turn Voice off and say why, got \(dock.noticeText ?? "nil")")
        rig.moveLid(closed: false)
        app.handle(.voice)
        try await VoiceCheck.waitUntil("Voice starts again") { rig.microphone.opened == 2 && dock.voice.selected }
        try await JourneyCheck.finish(app)
        try VoiceCheck.expect(VoiceCheck.copiedText(rig)?.contains("Before the lid.") == true
                              && VoiceCheck.copiedText(rig)?.contains("After the lid.") == true, "Finish must copy both takes")
        app.teardown()
    }

    static func pickerLid() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        rig.lidClosed = true
        let app = rig.app(voice: true)
        app.openPicker()
        defer { app.teardown() }
        try VoiceCheck.expect(app.picker?.voice.selected == false && app.pickerNotice?.text == lidNotice && app.wantsVoice,
                              "The picker must show Voice off with the reason and keep the choice")
        app.toggleVoice()
        try VoiceCheck.expect(app.wantsVoice && app.picker?.voice.selected == false, "Pressing Voice with the lid closed must not change the choice")
        rig.moveLid(closed: false)
        try VoiceCheck.expect(app.picker?.voice.selected == true && app.pickerNotice == nil, "Opening the lid must turn Voice on in the open picker")
        app.setVoice(false)
        rig.moveLid(closed: true)
        app.setVoice(true)
        try VoiceCheck.expect(app.picker?.voice.selected == false && app.pickerNotice?.text == lidNotice,
                              "Voice turned on by a newly saved key must not look on with the lid closed")
        rig.moveLid(closed: false)
        rig.moveLid(closed: true)
        try VoiceCheck.expect(app.picker?.voice.selected == false && app.pickerNotice?.text == lidNotice, "Closing it must turn Voice off again")
        app.start(Pick(target: .display(1, region: nil), frame: CGRect(x: 0, y: 0, width: 800, height: 600), mode: .screen, label: "Screen"), remembers: false)
        guard let dock = app.recording else { throw VoiceFailure(message: "The recording toolbar must show") }
        try await VoiceCheck.waitUntil("Voice is off in the recording") { app.voice?.disabled == true }
        try VoiceCheck.expect(dock.noticeText == nil && !dock.voice.selected && rig.lidWatchers.isEmpty,
                              "The recording must not repeat what the picker said, got \(dock.noticeText ?? "nil")")
    }

    static func soundlessTake() async throws {
        let rig = try VoiceRig(takes: [([Float](repeating: 0, count: 16_000), 1_000)], replies: [.text("Invented words.")])
        defer { rig.finish() }
        let (app, session, _, _) = try recording(rig, voice: true)
        await line(session, y: 100)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        try await JourneyCheck.finish(app)
        try VoiceCheck.expect(rig.archive.saved.count == 1 && rig.archive.saved.first?.voice.isEmpty == true,
                              "History must not hold a voice take that has no sound")
        try VoiceCheck.expect(rig.script.received.isEmpty && VoiceCheck.copiedText(rig)?.contains("Invented") != true
                              && app.landingNotice?.detail?.contains("The microphone sent no sound.") == true,
                              "Exact silence must not be uploaded, and the result must say so, got \(app.landingNotice?.detail ?? "nil")")
        app.teardown()
    }

    static func silentMicrophone() async throws {
        let rig = try VoiceRig(takes: [([Float](repeating: 0, count: 1_600), 1_000)], replies: [.text("Heard.")])
        defer { rig.finish() }
        rig.soundDeadline = .milliseconds(50)
        let (app, session, dock, _) = try recording(rig, voice: true)
        await line(session, y: 100)
        try await VoiceCheck.waitUntil("a silent microphone is reported while recording") {
            dock.noticeText?.hasPrefix("The microphone is sending no sound.") == true
        }
        try VoiceCheck.expect(dock.voice.selected && app.voice?.disabled == false, "A silent microphone must leave Voice on")
        app.handle(.pause)
        try VoiceCheck.expect(dock.noticeText == nil, "A paused microphone is meant to be silent, got \(dock.noticeText ?? "nil")")
        app.handle(.pause)
        try await VoiceCheck.waitUntil("the report returns after the pause") { dock.noticeText != nil }
        rig.microphone.speak(speech(0.5, frequency: 0.1))
        try await VoiceCheck.waitUntil("sound takes the report back") { dock.noticeText == nil }
        rig.microphone.speak([Float](repeating: 0, count: 1_600))
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(dock.noticeText == nil, "Silence after speech must not be reported, got \(dock.noticeText ?? "nil")")
        app.teardown()
    }

    static func rememberedVoice() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("On.")])
        defer { rig.finish() }
        let (first, _, _, _) = try recording(rig, voice: false)
        first.handle(.voice)
        try await VoiceCheck.waitUntil("voice starts") { first.wantsVoice }
        first.teardown()
        let (_, _, dock, _) = try recording(rig, voice: nil)
        try VoiceCheck.expect(dock.voice.selected, "Voice turned on in the toolbar must survive a restart")
    }

    static func noKey() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, _, dock, _) = try recording(rig, voice: true)
        app.handle(.voice)
        try VoiceCheck.expect(dock.voice.isHidden && rig.accessRequests == 0 && !app.key(try ShortcutCheck.event(kVK_ANSI_M, "m")),
                              "Without a key voice must have no control and M must do nothing")
        app.teardown()
    }

    static func keysStayUnread() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let (app, session, dock, _) = try recording(rig, voice: true)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        let reads = rig.keys.reads
        await line(session, y: 100)
        app.updateSession()
        try VoiceCheck.expect(rig.keys.reads == reads && dock.voice.selected,
                              "Drawing must not read the Keychain, read it \(rig.keys.reads - reads) times")
        app.keys.remove(.openai)
        try VoiceCheck.expect(dock.voice.isHidden && !app.wantsVoice, "Removing the last key while recording must take Voice off the toolbar")
        app.keys.drafts[.openai] = fixtureKey
        app.keys.submit(.openai)
        await app.keys.verifications[.openai]?.value
        try VoiceCheck.expect(!dock.voice.isHidden && !dock.voice.selected, "Saving a key while recording must bring Voice back, off")
        app.teardown()
    }

    private static func tone(_ decibels: Double) -> Float { Float(pow(10, decibels / 20)) }

    private static func show(_ name: String, _ bars: VoiceBars) -> String {
        name + " " + bars.values.map { String(format: "%.2f", $0) }.joined(separator: " ")
    }

    static func meterMotion() throws {
        let frame = 1.0 / 120
        func frames(_ bars: inout VoiceBars, hearing energy: Double, until done: (VoiceBars) -> Bool) -> (count: Int, largest: Double) {
            var count = 0
            var largest = 0.0
            while !done(bars), count < 240 {
                if count % 12 == 0 { bars.hear(energy) }
                let before = bars.values
                bars.step(frame)
                largest = max(largest, zip(bars.values, before).map { abs($0 - $1) }.max() ?? 0)
                count += 1
            }
            return (count, largest)
        }
        var bars = VoiceBars()
        let rise = frames(&bars, hearing: 1) { $0.values[2] > 0.9 }
        _ = frames(&bars, hearing: 1) { $0.values.reduce(0, +) > 3.45 }
        let fall = frames(&bars, hearing: 0) { $0.values[2] < 0.1 }
        try VoiceCheck.expect(rise.count <= 18 && rise.largest < 0.2 && fall.largest < 0.1,
                              "A loud sound must lift the bars within 150 ms without a jump, took \(rise.count) frames, largest step \(rise.largest)")
        try VoiceCheck.expect(fall.count >= 2 * rise.count && fall.count <= 72,
                              "The bars must fall softer than they rise and be down within 600 ms, took \(fall.count) frames")
        let rest = frames(&bars, hearing: 0) { !$0.moving }
        try VoiceCheck.expect(!bars.moving && rest.count <= 240, show("Silence must bring every bar to a stop, left", bars))
        bars.hear(1)
        for _ in 0..<240 { bars.step(frame) }
        try VoiceCheck.expect(!bars.moving, show("Bars must fall when levels stop coming, left", bars))
        var slow = VoiceBars()
        var fast = VoiceBars()
        slow.hear(0.7)
        fast.hear(0.7)
        for _ in 0..<6 { slow.step(1.0 / 60) }
        for _ in 0..<12 { fast.step(1.0 / 120) }
        try VoiceCheck.expect(zip(slow.values, fast.values).allSatisfy { abs($0 - $1) < 0.001 },
                              "The same sound must look the same at 60 and 120 Hz, \(show("60 Hz", slow)), \(show("120 Hz", fast))")
    }

    static func meterRange() throws {
        for room in [-65.0, -55, -42] {
            var range = VoiceRange()
            let settling = (0..<60).map { range.energy(tone(room + [-2, 1, 2, -1, 0][$0 % 5])) }
            try VoiceCheck.expect(settling.suffix(20).allSatisfy { $0 == 0 }, "A steady \(room) dB room must leave the bars at rest, got \(settling.suffix(5))")
            for speech in [max(room + 16, -42), -22] {
                var spoken: [Double] = []
                for word in 0..<40 { spoken.append(range.energy(tone(word % 5 == 4 ? room : speech))) }
                let voiced = spoken.enumerated().filter { $0.offset % 5 != 4 }.map(\.element)
                try VoiceCheck.expect((voiced.min() ?? 0) * 0.46 * 16 >= 1,
                                      "Speech at \(speech) dB in a \(room) dB room must move even the shortest bar, got \(voiced.min() ?? 0)")
                try VoiceCheck.expect(spoken.enumerated().allSatisfy { $0.offset % 5 != 4 || $0.element == 0 }, "The gap between words must rest")
            }
        }
        var range = VoiceRange()
        try VoiceCheck.expect(range.energy(0) == 0 && range.energy(.nan) == 0 && range.energy(1) == 1, "No signal must read 0 and full scale 1")
    }

    static func meterOnScreen() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let (app, _, dock, _) = try recording(rig, voice: true)
        let still = Motion.reduced
        let accent = app.accent
        defer {
            Motion.reduced = still
            app.chooseAccent(accent)
            app.teardown()
        }
        Motion.reduced = { false }
        let meter = dock.voice.meter
        let rest = meter.heights
        app.dock.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        app.dock.orderFrontRegardless()
        defer { app.dock.orderOut(nil) }
        dock.setLevel(0.2)
        try VoiceCheck.expect(meter.running && meter.heights == rest, "A sound must start the motion from rest, not jump")
        for _ in 0..<30 { meter.advance(1.0 / 120) }
        try VoiceCheck.expect(zip(meter.heights, rest).allSatisfy { $0 > $1 + 2 } && meter.heights.allSatisfy { $0 <= VoiceMeter.size.height },
                              "Every bar must follow the sound inside the button, got \(meter.heights)")
        app.chooseAccent(.pink)
        app.dock.displayIfNeeded()
        CATransaction.flush()
        try VoiceCheck.expect(meter.color == Accent.pink.color.cgColor, "A new accent color must reach the bars")
        dock.setLevel(0.000_5)
        for _ in 0..<240 { meter.advance(1.0 / 120) }
        try VoiceCheck.expect(!meter.running && meter.heights == rest && dock.voice.hearing, "Silence must rest the bars and stop the frame clock")
        dock.setLevel(0.2)
        Motion.reduced = { true }
        app.handle(.pause)
        try VoiceCheck.expect(!meter.running && meter.isHidden, "Pausing must stop the frame clock")
        app.handle(.pause)
        dock.setLevel(0.000_6)
        let quiet = (meter.heights, meter.opacities)
        dock.setLevel(0.2)
        for _ in 0..<30 { meter.advance(1.0 / 120) }
        try VoiceCheck.expect(meter.heights == quiet.0 && zip(meter.opacities, quiet.1).allSatisfy { $0 > $1 + 0.2 },
                              "Reduce Motion must hold the bars still and show the level as brightness, got \(meter.heights) and \(meter.opacities)")
    }

    static func levelOfEveryPacket() async throws {
        let rig = try VoiceRig(takes: [([], 1_000)])
        defer { rig.finish() }
        let (app, _, _, _) = try recording(rig, voice: true)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        let voice = try JourneyCheck.unwrap(app.voice)
        var heard: [Float] = []
        voice.levelChanged = { heard.append(voice.level) }
        let packets = (1...10).map { Float($0) / 20 }
        for packet in packets { rig.microphone.speak([Float](repeating: packet, count: 1_600)) }
        try await VoiceCheck.waitUntil("the last packet's level arrives") { (heard.last ?? 0) > 0.49 }
        try VoiceCheck.expect(heard.count == packets.count, "Every packet must move the meter, got \(heard.count) of \(packets.count)")
        app.teardown()
    }

    static func meterTellsTheTruth() async throws {
        let rig = try VoiceRig(takes: [([], 1_000), ([], 5_000_000_000)], replies: [.text("One."), .text("Two.")])
        defer { rig.finish() }
        let (app, _, dock, _) = try recording(rig, voice: true)
        func speak() { rig.microphone.speak(speech(0.2, frequency: 0.1)) }
        func waiting(_ when: String) throws {
            try VoiceCheck.expect(dock.voice.selected && !dock.voice.hearing && dock.voice.meter.isHidden && dock.voice.level == 0,
                                  "The meter must not show \(when), level \(dock.voice.level)")
        }
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        try waiting("before the microphone delivers")
        speak()
        try await VoiceCheck.waitUntil("the meter shows") { dock.voice.hearing && !dock.voice.meter.isHidden }
        app.handle(.pause)
        try waiting("while paused")
        app.handle(.pause)
        try waiting("on Resume until sound arrives")
        speak()
        try await VoiceCheck.waitUntil("the meter shows after Resume") { dock.voice.hearing }
        app.handle(.voice)
        try VoiceCheck.expect(!dock.voice.selected && !dock.voice.hearing, "Voice off must take the meter away")
        app.handle(.voice)
        try await VoiceCheck.waitUntil("a second take starts") { rig.microphone.opened == 2 && rig.microphone.isOpen }
        try waiting("the level from before Voice was turned off")
        speak()
        try await VoiceCheck.waitUntil("the second take is heard") { dock.voice.hearing }
        try await VoiceCheck.waitUntil("a microphone that stops delivering takes the meter away", seconds: 3) { !dock.voice.hearing }
        try waiting("once the microphone stopped delivering")
        rig.microphone.speak([Float](repeating: 0, count: 8_000))
        try await VoiceCheck.quiet()
        try waiting("for a muted microphone")
        app.teardown()
    }
}
