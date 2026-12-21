@testable import AgentAnnotateKit
import AppKit
import VikyEngineAppleAudio

@MainActor
enum SettingsCheck {
    static func control<T: NSView>(_ identity: String, in view: NSView, as type: T.Type = T.self) throws -> T {
        guard let found = VoiceCheck.subviews(of: view).compactMap({ $0 as? T })
            .first(where: { $0.identifier?.rawValue == identity && !hidden($0) }) else {
            throw VoiceFailure(message: "Missing visible settings control: \(identity)")
        }
        return found
    }

    static func hidden(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let next = current {
            if next.isHidden { return true }
            current = next.superview
        }
        return false
    }

    static func press(_ identity: String, in view: NSView) throws {
        let found = try control(identity, in: view, as: HoverControl.self)
        try VoiceCheck.expect(found.isEnabled, "Expected \(identity) to be enabled")
        found.press()
    }

    static func shows(_ string: String, in view: NSView) -> Bool {
        VoiceCheck.subviews(of: view).compactMap { $0 as? NSTextField }
            .contains { $0.stringValue == string && !hidden($0) }
    }

    static func png(_ view: NSView, to path: String) throws {
        view.layoutSubtreeIfNeeded()
        let frame = view.bounds
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: frame) else {
            throw VoiceFailure(message: "Offscreen AppKit rendering could not create a bitmap")
        }
        view.cacheDisplay(in: frame, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw VoiceFailure(message: "Offscreen AppKit rendering could not produce PNG")
        }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    static func render(_ app: AnnotateApp, _ section: SettingsSection, to directory: String, name: String? = nil) throws {
        let content = try open(app, section)
        let frame = app.settings?.window.contentView?.superview ?? content
        try png(frame, to: directory + "/settings-\(name ?? section.rawValue).png")
    }
}

extension AnnotateApp {
    static func checkSettings() async throws {
        try checkGeneralAndLinks()
        try checkEditMenu()
        try checkStatusMenuPlace()
        try checkPointer()
        try checkHide()
        try await checkSettingsPanel()
        try checkDockAccent()
        try await checkProviderKeys()
        try await checkVoiceChoice()
        print("Settings general, links, remembered section, provider keys, voice choice, window and status menu place checks passed")
    }

    private static func checkProviderKeys() async throws {
        try VoiceCheck.expect(Provider.allCases.map(\.name) == ["Groq", "OpenAI", "ElevenLabs", "Mistral", "Fireworks", "xAI", "OpenRouter"],
                              "Providers must list exactly the seven built providers in order")
        try VoiceCheck.expect(Provider.allCases.map(\.account) == Provider.allCases.map { "\($0.rawValue)-api-key" }
                              && Provider.openai.account == "openai-api-key",
                              "Keys must use the <provider>-api-key account so the existing OpenAI key keeps working")
        try VoiceCheck.expect(Provider.allCases.filter(\.writesText) == [.groq, .openai, .mistral, .openrouter],
                              "Only Groq, OpenAI, Mistral and OpenRouter offer text models")
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let page = try SettingsCheck.providers(app)
        guard let groq = page.row(.groq) else { throw VoiceFailure(message: "Missing Groq row") }
        try VoiceCheck.expect(!groq.add.isHidden && groq.field.isHidden && groq.message.isHidden, "A provider without a key shows Add key")
        var checked: [Provider] = []
        rig.verify = { provider, key in
            checked.append(provider)
            return .refused("401 Unauthorized: \(key) is not valid.")
        }
        try await SettingsCheck.saveKey("gsk_refused-groq-key", for: .groq, in: app)
        try VoiceCheck.expect(checked == [.groq] && rig.keys.stored[.groq] == nil, "A refused key must be verified by its provider and not stored")
        try VoiceCheck.expect(groq.message.label.stringValue == "401 Unauthorized: [key] is not valid." && !groq.message.isHidden
                              && !groq.save.isHidden, "A refused key shows the provider's reason without the key")
        rig.verify = { _, _ in .unreachable("The network connection was lost.") }
        try await SettingsCheck.saveKey("gsk_unreachable-groq-key", for: .groq, in: app)
        try VoiceCheck.expect(groq.message.label.stringValue == "Groq is unreachable: The network connection was lost."
                              && rig.keys.stored[.groq] == nil, "An unreachable provider must say so and store nothing")
        rig.verify = { _, _ in .valid }
        rig.holdingVerification = true
        try await SettingsCheck.typeKey("gsk_live-groq-key-1234", for: .groq, in: app)
        try VoiceCheck.expect(!groq.busy.isHidden && groq.save.isHidden && !groq.field.input.isEnabled,
                              "A key being verified shows Verifying and locks the field")
        rig.releaseVerification()
        await app.keys.verifications[.groq]?.value
        let shown = VoiceCheck.subviews(of: groq.view).compactMap { $0 as? NSTextField }.map(\.stringValue)
        try VoiceCheck.expect(rig.keys.stored[.groq] == "gsk_live-groq-key-1234" && !groq.remove.isHidden,
                              "A verified key must be stored under its provider")
        try VoiceCheck.expect(shown.contains("gsk_••••••••••••1234") && !shown.contains { $0.contains("live-groq") },
                              "A saved key must show masked, never in clear, got \(shown)")
        rig.keys.refusesRemoval = true
        try SettingsCheck.press("Remove Groq", in: page.view)
        try VoiceCheck.expect(rig.keys.stored[.groq] != nil && !groq.message.isHidden && !groq.remove.isHidden
                              && groq.message.label.stringValue.hasPrefix("The Keychain refused the Groq key"),
                              "A failed Remove must show the Keychain's reason, got \(groq.message.label.stringValue)")
        rig.keys.refusesRemoval = false
        try SettingsCheck.press("Remove Groq", in: page.view)
        try VoiceCheck.expect(rig.keys.stored[.groq] == nil && !groq.add.isHidden && groq.message.isHidden,
                              "Remove must delete the key and clear the failure")
        app.settings?.window.close()
    }

    private static func checkVoiceChoice() async throws {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text("Through Groq.")], key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        var page = try SettingsCheck.general(app)
        try VoiceCheck.expect(SettingsCheck.shows("Voice needs a provider key.", in: page.view)
                              && SettingsCheck.hidden(page.provider), "General without a key must say Voice needs one")
        try SettingsCheck.press("Open Providers", in: page.view)
        try VoiceCheck.expect(app.settings?.section == .providers, "Open Providers must show Providers")
        try await SettingsCheck.saveKey("sk-openai-key", for: .openai, in: app)
        try await SettingsCheck.saveKey("gsk_groq-key", for: .groq, in: app)
        page = try SettingsCheck.general(app)
        try VoiceCheck.expect(app.voiceChoice == .standard && page.provider.selection == "openai"
                              && page.model.shownLabel == "GPT Transcribe · $0.27/hr"
                              && !SettingsCheck.shows("Voice needs a provider key.", in: page.view),
                              "The default voice choice stays OpenAI with gpt-transcribe")
        try VoiceCheck.expect(page.provider.options.map(\.label) == ["Groq", "OpenAI"], "Provider lists only providers with a saved key")
        app.setVoice(true)
        page.provider.choose("groq")
        try VoiceCheck.expect(page.model.options.map(\.value) == ["whisper-large-v3-turbo", "whisper-large-v3"],
                              "Model lists the chosen provider's catalog")
        page.model.choose("whisper-large-v3")
        try VoiceCheck.expect(rig.app(voice: true).voiceChoice == VoiceChoice(provider: .groq, model: "whisper-large-v3"),
                              "The voice choice must be remembered")
        try VoiceCheck.expect(page.microphone.open.isHidden && SettingsCheck.shows("Allowed", in: page.microphone.row),
                              "Microphone shows Allowed and no button while access is allowed")
        rig.microphoneDenied = true
        app.settings?.refresh()
        try VoiceCheck.expect(!page.microphone.open.isHidden && SettingsCheck.shows("Not allowed", in: page.microphone.row),
                              "Microphone must say Not allowed when access is denied")
        page.microphone.open.press()
        try VoiceCheck.expect(rig.opened.last?.absoluteString.contains("Privacy_Microphone") == true,
                              "Open System Settings must open the Microphone pane")
        app.settings?.window.close()

        let session = try rig.session()
        try await VoiceCheck.mark(session)
        _ = app.attachVoiceFixture(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the take is copied") { VoiceCheck.copiedText(rig) != nil }
        try VoiceCheck.expect(rig.choices == [VoiceChoice(provider: .groq, model: "whisper-large-v3")]
                              && rig.usedKeys == ["gsk_groq-key"], "The next take must use the chosen provider, model and key")
        app.teardown()
        try await checkVoiceChoiceStays()
    }

    private static func checkVoiceChoiceStays() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        try await SettingsCheck.saveKey("gsk_first-key", for: .groq, in: app)
        try await SettingsCheck.saveKey("sk-later-key", for: .openai, in: app)
        try VoiceCheck.expect(app.voiceChoice == VoiceChoice(provider: .groq, model: "whisper-large-v3-turbo"),
                              "The first voice key becomes the choice and a later key does not take it over")
        try SettingsCheck.press("Remove Groq", in: try SettingsCheck.providers(app).view)
        try VoiceCheck.expect(app.voiceChoice.provider == .groq, "Removing the chosen provider's key must not switch provider")
        let page = try SettingsCheck.general(app)
        try VoiceCheck.expect(page.provider.shownLabel == "Groq · no key" && !SettingsCheck.hidden(page.provider)
                              && page.provider.options.map(\.label) == ["OpenAI"],
                              "Voice must show the chosen provider as missing its key, got \(page.provider.shownLabel)")
        app.settings?.window.close()
    }

    private static func checkEditMenu() throws {
        let menu = AnnotateApp.makeMainMenu()
        let keys = [0, 2].map { menu.items[$0].submenu?.items.filter { !$0.keyEquivalent.isEmpty }.map(\.keyEquivalent) ?? [] }
        try VoiceCheck.expect(menu.items.map(\.title) == ["Annotate", "Edit", "Window"] && keys == [[",", "h", "h", "q"], ["w", "m"]],
                              "While Settings is open the menu bar must work like any app's, got \(keys)")
        let edit = menu.items.first { $0.title == "Edit" }?.submenu?.items.filter { !$0.isSeparatorItem } ?? []
        let shown = edit.map { "\($0.title) \($0.action.map(NSStringFromSelector) ?? "") \($0.keyEquivalentModifierMask.contains(.shift) ? "⇧" : "")⌘\($0.keyEquivalent)" }
        try VoiceCheck.expect(menu.items.first?.title != "Edit" && edit.allSatisfy { $0.target == nil }
                              && shown == ["Undo undo: ⌘z", "Redo redo: ⇧⌘z", "Cut cut: ⌘x", "Copy copy: ⌘c",
                                           "Paste paste: ⌘v", "Select All selectAll: ⌘a"],
                              "The main menu must carry a standard Edit menu so text fields accept editing keys, got \(shown)")
    }

    private static func checkGeneralAndLinks() throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let page = try SettingsCheck.general(app)
        let general = page.view
        try VoiceCheck.expect(SettingsSection.allCases.map(\.title) == ["History", "General", "Providers", "Transformations", "Shortcuts", "Links"],
                              "History comes first, and Voice settings live in General, not in their own section")
        try VoiceCheck.expect(page.whenFinished.selection == "copy" && app.finishDestination == .copy
                              && SettingsCheck.hidden(page.accessibility.row),
                              "When finished starts at Copy to clipboard and hides Accessibility")
        page.whenFinished.choose("paste")
        try VoiceCheck.expect(app.finishDestination == .paste && !SettingsCheck.hidden(page.accessibility.row)
                              && SettingsCheck.shows("Not allowed", in: page.accessibility.row),
                              "Choosing paste back must show the Accessibility permission row")
        page.accessibility.open.press()
        try VoiceCheck.expect(rig.opened.last?.absoluteString.contains("Privacy_Accessibility") == true,
                              "Accessibility's button must open its pane")
        rig.accessibility = true
        app.settings?.refresh()
        try VoiceCheck.expect(SettingsCheck.shows("Allowed", in: page.accessibility.row) && page.accessibility.open.isHidden,
                              "A trusted app shows Accessibility Allowed")
        page.whenFinished.choose("copy")
        try VoiceCheck.expect(page.dim.isOn && app.dimsOutside, "Dim outside the capture starts on")
        try SettingsCheck.press("Dim outside the capture", in: general)
        try VoiceCheck.expect(!app.dimsOutside && rig.defaults.object(forKey: AnnotateApp.dimDefaultsKey) as? Bool == false,
                              "The dim switch must be remembered")
        try VoiceCheck.expect(page.keep.selection == "30" && page.keep.options.map(\.label) == ["7 days", "30 days"],
                              "Keep sessions offers 7 or 30 days and starts at 30")
        page.keep.choose("7")
        try VoiceCheck.expect(rig.defaults.integer(forKey: HistoryKeeper.retentionDefaultsKey) == 7,
                              "Keep sessions must store the days History reads")
        try SettingsCheck.accent(app, page, rig)
        app.setVideo(true)
        app.teardown()
        try VoiceCheck.expect(rig.app(voice: false).wantsVideo, "A new launch must start with the remembered video mode")

        try VoiceCheck.expect(SettingsCheck.shows("Allowed", in: general), "Screen Recording must show Allowed")
        try VoiceCheck.expect((try? SettingsCheck.control("Open System Settings", in: general)) == nil,
                              "Allowed screen recording must not offer System Settings")
        rig.screenAccess = false
        app.settings?.refresh()
        try VoiceCheck.expect(SettingsCheck.shows("Not allowed", in: general), "Screen Recording must show Not allowed")
        try SettingsCheck.press("Open System Settings", in: general)
        try VoiceCheck.expect(rig.opened.last?.absoluteString.contains("Privacy_ScreenCapture") == true,
                              "Open System Settings must open the Screen Recording pane")

        let links = try SettingsCheck.open(app, .links)
        try VoiceCheck.expect(SettingsCheck.shows("Opens the picker, same as ⇧⌘A", in: links) || app.openShortcutLabel == nil,
                              "The capture link must name the picker shortcut")
        try SettingsCheck.press("Copy agent-annotate://capture", in: links)
        try VoiceCheck.expect(rig.pasteboard.string(forType: .string) == "agent-annotate://capture",
                              "Copy must put the capture link on the pasteboard")
        app.settings?.window.close()
        try VoiceCheck.expect(app.settings == nil, "Closing Settings must release the window")
        _ = try SettingsCheck.open(app, .general)
        app.settings?.show(.links)
        app.settings?.window.close()
        _ = try SettingsCheck.open(app, nil)
        try VoiceCheck.expect(app.settings?.section == .links, "Settings must reopen on the last section used")
        app.settings?.window.close()
    }

    static func exportSettings(_ directory: String) async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = rig.app(voice: true)
        app.setTransformations([
            Transformation(instruction: "Correct spelling", provider: .openai, model: "gpt-6-luna"),
            Transformation(instruction: "Remove filler words", provider: .openai, model: "gpt-6-luna"),
            Transformation(instruction: "Rewrite as short bullet points", provider: .openai, model: "gpt-6.2-sol"),
        ])
        for section in SettingsSection.allCases { try SettingsCheck.render(app, section, to: directory) }
        _ = try SettingsCheck.open(app, .transformations)
        guard let page = app.settings?.page as? TransformationsPage else {
            throw VoiceFailure(message: "Transformations did not open")
        }
        page.edit(2)
        try SettingsCheck.render(app, .transformations, to: directory, name: "transformation-dialog")
        app.settings?.dismissDialog()
        let shortcuts = try ShortcutCheck.page(app)
        shortcuts.start(.pen)
        try SettingsCheck.render(app, .shortcuts, to: directory, name: "shortcut-recording")
        shortcuts.record(try ShortcutCheck.event(0, "a"))
        try SettingsCheck.render(app, .shortcuts, to: directory, name: "shortcut-conflict")
        shortcuts.stop()
        shortcuts.start(.pen)
        shortcuts.record(try ShortcutCheck.event(40, "k"))
        try SettingsCheck.render(app, .shortcuts, to: directory, name: "shortcut-changed")
        shortcuts.reset(.pen)
        app.settings?.window.close()
        try await exportDockStates(directory)
        try exportSelection(directory)
        try await exportHistory(directory)
        try await exportHistoryTransformations(directory)
    }

    private static func exportDockStates(_ directory: String) async throws {
        let frame = CGRect(x: 0, y: 0, width: 1120, height: 650)
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let session = try rig.session()
        try await VoiceCheck.mark(session)
        try await VoiceCheck.mark(session)
        _ = session.recentThumbnails(2, height: 25)
        try await VoiceCheck.waitUntil("the captures stack is drawn") { !session.shots.isDrawing }
        let action = { (title: String, style: NoticeAction.Style) in NoticeAction(title: title, style: style) {} }
        let states: [(String, Bool, DockState)] = [
            ("recording", false, DockState(voiceAvailable: true, voice: true, level: 0.08)),
            ("video", true, DockState(video: true, videoSeconds: 83, voiceAvailable: true, voice: true, level: 0.02)),
            ("paused", false, DockState(voiceAvailable: true, voice: true)),
            ("eraser", false, DockState(voiceAvailable: true)),
            ("voice-off", false, DockState(voiceAvailable: true)),
            ("transcribing", false, DockState(voiceAvailable: true, voice: true, waiting: "Transcribing…")),
            ("voice-failed", false, DockState(voiceAvailable: true, voice: true, notice: Notice(
                text: "Transcription failed. The network connection was lost.", detail: "The audio is kept.", kind: .alert,
                actions: [action("Transcribe again", .primary), action("Copy without voice", .plain)]))),
            ("discard", false, DockState(notice: Notice(text: "Discard 2 screenshots and the voice take?",
                                                        actions: [action("Keep", .plain), action("Discard", .danger)]))),
            ("window-closed", false, DockState(notice: Notice(text: "Notes closed.", detail: "The 2 screenshots so far are kept.",
                                                              kind: .alert, actions: [action("Capture the screen", .primary),
                                                                                       action("Finish", .plain)]))),
        ]
        for (name, video, state) in states {
            let dock = RecordingDock(video: video) { _ in }
            if (session.phase == .paused) != (name == "paused") { session.togglePause(keepsScreenshot: true) }
            session.select(name == "eraser" ? .eraser : .pen, at: session.frame)
            dock.update(session, state: state)
            try place(dock.view, in: frame, to: directory + "/dock-\(name).png")
        }
        let results: [(String, Notice)] = [
            ("transcribing", Notice(text: "Transcribing…", kind: .working)),
            ("paste-later", Notice(text: "Copied 2 screenshots and notes", kind: .done,
                                   actions: [action("Paste into Terminal", .primary), action("Review", .plain),
                                             action("History", .plain)], close: {})),
            ("copied", Notice(text: "Copied 2 screenshots and notes", kind: .done,
                              actions: [action("Review", .plain), action("History", .plain)], close: {})),
            ("pasted", Notice(text: "Pasted 2 screenshots and notes into Notes", kind: .done,
                              actions: [action("Review", .plain), action("History", .plain)], close: {})),
            ("no-accessibility", Notice(text: "Copied 2 screenshots and notes", detail: "Paste back needs Accessibility.",
                                        kind: .alert, actions: [action("Allow paste back", .plain), action("Review", .plain),
                                                                action("History", .plain)], close: {})),
            ("not-saved", Notice(text: "Copied 1 screenshot", detail: "Not saved to History: the disk is full.", kind: .alert,
                                 actions: [action("Retry save", .primary), action("Save video…", .plain),
                                           action("Discard", .danger), action("Review", .plain)])),
        ]
        for (name, notice) in results {
            let pill = NoticePill()
            pill.show(notice)
            try place(pill, in: frame, to: directory + "/dock-result-\(name).png")
        }
        let picker = PickerDock(select: { _ in }, setVideo: { _ in }, toggleVoice: {}, cancel: {})
        picker.update(mode: .window, recordsVideo: false, recordsVoice: true, voiceAvailable: true, notice: nil)
        try place(picker.view, in: frame, to: directory + "/dock-picker.png")
        let refused = PickerDock(select: { _ in }, setVideo: { _ in }, toggleVoice: {}, cancel: {})
        refused.update(mode: .screen, recordsVideo: true, recordsVoice: false, voiceAvailable: true,
                       notice: Notice(text: "OpenAI refused the key: 401.", detail: "Voice is off.", kind: .alert,
                                      actions: [action("Open Providers", .primary)], close: {}))
        try place(refused.view, in: frame, to: directory + "/dock-picker-voice-error.png")
        refused.update(mode: .window, recordsVideo: false, recordsVoice: false, voiceAvailable: true,
                       notice: Notice(text: "Voice is off: " + VoiceServices.problem(BuiltInMicrophone.lidClosedFailure), kind: .alert,
                                      close: {}))
        try place(refused.view, in: frame, to: directory + "/dock-picker-lid-closed.png")
        try session.review()
        let review = ReviewDock(session: session, resume: {}, discard: {}, captureClean: {}, copyCapture: {}, retryVoice: {})
        review.setVoice(notes: VoiceCheck.notes("Fix the header.\n[2] And the footer."), transcribing: false, failure: nil,
                        retry: false)
        try await VoiceCheck.waitUntil("the review pictures load") { !review.isLoading }
        try place(review.view, in: frame, to: directory + "/dock-review.png")
        review.askDiscard("Discard 2 screenshots?") {}
        try place(review.view, in: frame, to: directory + "/dock-review-discard.png")
    }

    private static func checkDockAccent() throws {
        func center(_ button: DockButton) throws -> NSColor {
            button.frame = CGRect(x: 0, y: 0, width: 120, height: 37)
            guard let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds) else {
                throw VoiceFailure(message: "Offscreen AppKit rendering could not create a bitmap")
            }
            button.cacheDisplay(in: button.bounds, to: bitmap)
            return bitmap.colorAt(x: 4, y: 18)?.usingColorSpace(.sRGB) ?? .clear
        }
        let start = try center(DockButton("Start", caption: "Start", prominent: true) {})
        let picked = DockButton("Window", caption: "Window") {}
        picked.selected = true
        let selected = try center(picked)
        let mint = Theme.accent.usingColorSpace(.sRGB) ?? Theme.accent
        try VoiceCheck.expect(abs(start.redComponent - mint.redComponent) < 0.03 && abs(start.greenComponent - mint.greenComponent) < 0.03
                              && abs(start.blueComponent - mint.blueComponent) < 0.03,
                              "The picker's primary button must use the mint accent, got \(start)")
        try VoiceCheck.expect(selected.alphaComponent > 0.1 && selected.greenComponent > selected.redComponent + 0.2,
                              "A selected picker or review button must use the mint selection, got \(selected)")
    }

    private static func place(_ view: NSView, in frame: CGRect, to path: String) throws {
        let scene = DockFixtureBackdrop(frame: frame)
        let fit = view.fittingSize
        view.frame = CGRect(x: round(frame.midX - fit.width / 2), y: 26, width: fit.width, height: fit.height)
        scene.addSubview(view)
        try SettingsCheck.png(scene, to: path)
    }
}

extension SettingsCheck {
    static func accent(_ app: AnnotateApp, _ page: GeneralPage, _ rig: VoiceRig) throws {
        func chosen() -> [Accent] { page.accent.swatches.filter(\.selected).map(\.accent) }
        try VoiceCheck.expect(chosen() == [.green] && Theme.accent == Accent.green.color, "The accent must start green, got \(chosen())")
        let finish = ToolbarButton("Finish", go: true) {}
        let dock = app.dock.contentView
        app.dock.contentView = finish
        app.dock.setContentSize(NSSize(width: 100, height: 37))
        for accent in Accent.allCases.reversed() {
            finish.needsDisplay = false
            try press("Accent \(accent.name)", in: page.view)
            try VoiceCheck.expect(chosen() == [accent] && app.accent == accent && Theme.accent == accent.color && finish.needsDisplay,
                                  "\(accent.name) must be stored, shown as chosen and repaint an open toolbar")
            let contrast = (luminance(Theme.accent) + 0.05) / (luminance(Theme.onAccent) + 0.05)
            try VoiceCheck.expect(contrast >= 7, "Text on \(accent.name) must be easy to read, got a contrast of \(contrast)")
        }
        app.dock.contentView = dock
        try press("Accent Purple", in: page.view)
        Theme.use(.green)
        _ = rig.app(voice: false)
        try VoiceCheck.expect(Theme.accent == Accent.purple.color, "A new launch must start with the remembered accent")
        rig.defaults.set("plaid", forKey: Accent.defaultsKey)
        try VoiceCheck.expect(app.accent == .green, "An accent this version does not know must fall back to green")
        app.chooseAccent(.green)
    }

    private static func luminance(_ color: NSColor) -> CGFloat {
        guard let color = color.usingColorSpace(.sRGB) else { return 0 }
        let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
    }

    static func providers(_ app: AnnotateApp) throws -> ProvidersPage {
        _ = try open(app, .providers)
        guard let page = app.settings?.page as? ProvidersPage else { throw VoiceFailure(message: "Providers did not open") }
        return page
    }

    static func general(_ app: AnnotateApp) throws -> GeneralPage {
        _ = try open(app, .general)
        guard let page = app.settings?.page as? GeneralPage else { throw VoiceFailure(message: "General did not open") }
        return page
    }

    static func typeKey(_ key: String, for provider: Provider, in app: AnnotateApp) async throws {
        let page = try providers(app)
        guard let row = page.row(provider) else { throw VoiceFailure(message: "Missing provider row \(provider.name)") }
        if !row.add.isHidden { row.add.press() }
        try VoiceCheck.expect(!row.field.isHidden && !row.field.input.isHidden, "Add key must show the key field")
        row.field.input.stringValue = key
        row.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        try VoiceCheck.expect(row.save.isEnabled && !row.save.isHidden, "A typed key must enable Save")
        row.save.press()
    }

    static func saveKey(_ key: String, for provider: Provider, in app: AnnotateApp) async throws {
        try await typeKey(key, for: provider, in: app)
        await app.keys.verifications[provider]?.value
    }

    static func open(_ app: AnnotateApp, _ section: SettingsSection?) throws -> NSView {
        app.showSettings(section)
        guard let content = app.settings?.window.contentView else { throw VoiceFailure(message: "Settings did not open") }
        content.layoutSubtreeIfNeeded()
        return content
    }
}
