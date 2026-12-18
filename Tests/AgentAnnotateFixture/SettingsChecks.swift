@testable import AgentAnnotateKit
import AppKit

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
        try await checkStatusMenuDisplay()
        try checkDockAccent()
        try await checkProviderKeys()
        try await checkVoiceChoice()
        print("Settings general, links, remembered section, provider keys, voice choice and status menu display checks passed")
    }

    private static func checkStatusMenuDisplay() async throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let external = CGRect(x: 1512, y: -458, width: 2560, height: 1440)
        let screens = [builtIn, external]
        let item = NSWindow(contentRect: CGRect(x: 869, y: 949, width: 38, height: 33), styleMask: .borderless,
                            backing: .buffered, defer: true)
        item.isReleasedWhenClosed = false
        var opened = 0

        app.openStatusMenu(from: item, pointer: CGPoint(x: 880, y: 970), screens: screens) { opened += 1 }
        try VoiceCheck.expect(opened == 1, "A click on the icon in the bar that holds it must open the menu at once")

        app.openStatusMenu(from: item, pointer: CGPoint(x: 3227, y: 970), screens: screens) { opened += 1 }
        try VoiceCheck.expect(opened == 1, "A click in the other display's bar must wait for the icon to move there, not open under the old display's icon")
        item.setFrame(CGRect(x: 3017, y: 949, width: 38, height: 33), display: false)
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(opened == 1, "The menu must not open while the icon is still sliding into place on the clicked display")
        item.setFrame(CGRect(x: 3209, y: 949, width: 38, height: 33), display: false)
        try await VoiceCheck.waitUntil("the menu opens under the moved icon") { opened == 2 }
        item.setFrame(CGRect(x: 3100, y: 949, width: 38, height: 33), display: false)
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(opened == 2, "A later move must not open the menu again")

        app.openStatusMenu(from: item, pointer: CGPoint(x: 880, y: 970), screens: screens) { opened += 1 }
        app.openStatusMenu(from: item, pointer: CGPoint(x: 880, y: 970), screens: screens) { opened += 1 }
        try VoiceCheck.expect(opened == 2, "Clicks on another display's bar must wait")
        try await VoiceCheck.waitUntil("the menu opens after the move limit", seconds: 3) { opened == 3 }
        try await Task.sleep(for: AnnotateApp.statusMenuMoveLimit)
        try VoiceCheck.expect(opened == 3, "A repeated click must replace the earlier wait, so the menu opens once")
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
        var page = try SettingsCheck.voice(app)
        try VoiceCheck.expect(SettingsCheck.shows("Voice needs a provider key.", in: page.view)
                              && SettingsCheck.hidden(page.provider), "Voice without a key must ask for one")
        try SettingsCheck.press("Open Providers", in: page.view)
        try VoiceCheck.expect(app.settings?.section == .providers, "Open Providers must show Providers")
        try await SettingsCheck.saveKey("sk-openai-key", for: .openai, in: app)
        try await SettingsCheck.saveKey("gsk_groq-key", for: .groq, in: app)
        page = try SettingsCheck.voice(app)
        try VoiceCheck.expect(app.voiceChoice == .standard && page.provider.selection == "openai"
                              && page.model.shownLabel == "GPT Transcribe · $0.27/hr",
                              "The default voice choice stays OpenAI with gpt-transcribe")
        try VoiceCheck.expect(page.provider.options.map(\.label) == ["Groq", "OpenAI"], "Provider lists only providers with a saved key")
        try SettingsCheck.press("Voice for new captures", in: page.view)
        try VoiceCheck.expect(app.wantsVoice && page.voice.isOn, "The Voice switch turns Voice on")
        page.provider.choose("groq")
        try VoiceCheck.expect(page.model.options.map(\.value) == ["whisper-large-v3-turbo", "whisper-large-v3"],
                              "Model lists the chosen provider's catalog")
        page.model.choose("whisper-large-v3")
        try VoiceCheck.expect(rig.app(voice: true).voiceChoice == VoiceChoice(provider: .groq, model: "whisper-large-v3"),
                              "The voice choice must be remembered")
        try VoiceCheck.expect(page.microphoneHidden, "Microphone shows nothing while access is allowed")
        rig.microphoneDenied = true
        app.settings?.refresh()
        try VoiceCheck.expect(!page.microphoneHidden, "Microphone must show a row when access is denied")
        try SettingsCheck.press("Open System Settings", in: page.view)
        try VoiceCheck.expect(rig.opened.last?.absoluteString.contains("Privacy_Microphone") == true,
                              "Open System Settings must open the Microphone pane")
        try SettingsCheck.press("Voice for new captures", in: page.view)
        try VoiceCheck.expect(!app.wantsVoice && !page.microphoneHidden, "Microphone shows whenever access is denied, Voice on or off")
        try SettingsCheck.press("Voice for new captures", in: page.view)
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
        let page = try SettingsCheck.voice(app)
        try VoiceCheck.expect(page.provider.shownLabel == "Groq · no key" && !SettingsCheck.hidden(page.provider)
                              && page.provider.options.map(\.label) == ["OpenAI"],
                              "Voice must show the chosen provider as missing its key, got \(page.provider.shownLabel)")
        app.settings?.window.close()
    }

    private static func checkEditMenu() throws {
        let menu = AnnotateApp.makeMainMenu()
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
        let general = try SettingsCheck.open(app, .general)
        try VoiceCheck.expect(app.wantsVideo == false, "Video for new captures starts off")
        try SettingsCheck.press("Video for new captures", in: general)
        try VoiceCheck.expect(app.wantsVideo && rig.defaults.bool(forKey: AnnotateApp.videoDefaultsKey),
                              "The Settings video switch must turn the remembered default on")
        app.setVideo(false)
        let switchControl = try SettingsCheck.control("Video for new captures", in: general, as: SwitchControl.self)
        try VoiceCheck.expect(switchControl.isOn == false, "The picker's Video toggle must update the Settings switch")
        app.setVideo(true)
        app.teardown()
        try VoiceCheck.expect(app.wantsVideo, "Closing a capture must keep the remembered video default")
        try VoiceCheck.expect(rig.app(voice: false).wantsVideo, "A new launch must start with the remembered video default")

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
        app.settings?.window.close()
        try await exportDockStates(directory)
        try await exportHistory(directory)
    }

    private static func exportDockStates(_ directory: String) async throws {
        let frame = CGRect(x: 0, y: 0, width: 1120, height: 650)
        let session = CaptureSession(target: .display(1, region: nil), frame: frame) { _ in throw CaptureIssue.noImage }
        _ = session.marks.add(scene: 1, tool: .arrow, points: [CGPoint(x: 10, y: 10)])
        _ = session.marks.add(scene: 1, tool: .pin, points: [CGPoint(x: 70, y: 30)])
        let states: [(String, String?, NoticePill.Kind)] = [
            ("recording", nil, .info),
            ("transcribing", "Transcribing…", .busy),
            ("transforming", "Transforming…", .busy),
            ("failed", "Transcription failed: the network connection was lost.", .alert),
            ("microphone-denied", "Voice is off: microphone access is denied.", .alert),
        ]
        for (name, notice, kind) in states {
            let dock = RecordingDock { _ in }
            dock.update(session, notice: notice, kind: kind)
            try place(dock.view, in: frame, to: directory + "/dock-\(name).png")
        }
        let copied = NoticePill()
        copied.show("Copied", kind: .done)
        try place(copied, in: frame, to: directory + "/dock-copied.png")
        let picker = PickerDock(select: { _ in }, toggleVideo: {}, toggleVoice: {}, begin: {}, cancel: {})
        picker.update(mode: .window, hasTarget: true, recordsVideo: false, recordsVoice: true, busy: false,
                      needsSelection: false)
        try place(picker.view, in: frame, to: directory + "/dock-picker.png")
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let shots = try rig.session()
        try await VoiceCheck.mark(shots)
        try shots.review()
        let review = ReviewDock(session: shots, video: false, resume: {}, discard: {}, captureClean: {},
                                saveVideo: {}, copyCapture: {}, retryVoice: {})
        review.setVoice(notes: "Spoken notes:\nFix the header.", transcribing: false,
                        failure: "Transcription failed: the network connection was lost.", retry: true)
        try place(review.view, in: frame, to: directory + "/dock-review.png")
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
    static func providers(_ app: AnnotateApp) throws -> ProvidersPage {
        _ = try open(app, .providers)
        guard let page = app.settings?.page as? ProvidersPage else { throw VoiceFailure(message: "Providers did not open") }
        return page
    }

    static func voice(_ app: AnnotateApp) throws -> VoicePage {
        _ = try open(app, .voice)
        guard let page = app.settings?.page as? VoicePage else { throw VoiceFailure(message: "Voice did not open") }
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
