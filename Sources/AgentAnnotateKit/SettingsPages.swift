import AppKit

enum SystemSettings {
    static let screenRecording = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    static let microphone = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    static let accessibility = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
}

@MainActor
final class PermissionRow {
    let row: SettingsRow
    let status = StatusView("Allowed", good: true)
    let open: TileButton

    init(glyph: Glyph, title: String, url: URL?, app: AnnotateApp) {
        open = TileButton("Open System Settings") { [weak app] in
            if let url { app?.environment.openURL(url) }
        }
        row = SettingsRow(glyph: glyph, title: title, trailing: [status, open])
    }

    func show(_ allowed: Bool) {
        status.set(allowed ? "Allowed" : "Not allowed", good: allowed)
        open.isHidden = allowed
    }
}

@MainActor
final class GeneralPage: SettingsPage {
    static let retentionChoices = [7, 30]

    let view: NSView
    let whenFinished = Dropdown("When finished")
    let dim: SwitchControl
    let accent: AccentPicker
    let provider = Dropdown("Voice provider")
    let model = Dropdown("Voice model")
    let keep = Dropdown("Keep sessions")
    let screen: PermissionRow
    let microphone: PermissionRow
    let accessibility: PermissionRow
    private let needsKey: SettingsRow
    private let voiceRows: [NSView]
    private unowned let app: AnnotateApp

    init(app: AnnotateApp) {
        self.app = app
        dim = SwitchControl("Dim outside the capture", isOn: app.dimsOutside) { [weak app] on in
            app?.environment.defaults.set(on, forKey: AnnotateApp.dimDefaultsKey)
        }
        accent = AccentPicker { [weak app] in app?.chooseAccent($0) }
        screen = PermissionRow(glyph: .display, title: "Screen Recording", url: SystemSettings.screenRecording, app: app)
        microphone = PermissionRow(glyph: .mic, title: "Microphone", url: SystemSettings.microphone, app: app)
        accessibility = PermissionRow(glyph: .accessibility, title: "Accessibility", url: SystemSettings.accessibility, app: app)
        needsKey = SettingsRow(glyph: .key, title: "Voice needs a provider key.", trailing: [
            TileButton("Open Providers", style: .primary) { [weak app] in app?.settings?.show(.providers) },
        ])
        let providerRow = SettingsRow(glyph: .mic, title: "Provider", trailing: [provider])
        let modelRow = SettingsRow(glyph: .sparkles, title: "Model", trailing: [model])
        voiceRows = [providerRow, modelRow]
        whenFinished.groups = [DropdownGroup(options: FinishDestination.allCases.map {
            DropdownOption(value: $0.rawValue, label: $0.label)
        })]
        keep.groups = [DropdownGroup(options: Self.retentionChoices.map { DropdownOption(value: String($0), label: "\($0) days") })]
        view = page("General", [
            group("Capture", [
                SettingsRow(glyph: .clipboardCheck, title: "When finished", trailing: [whenFinished]),
                SettingsRow(glyph: .squareDashed, title: "Dim outside the capture", trailing: [dim]),
            ]),
            group("Voice", [needsKey, providerRow, modelRow]),
            group("History", [SettingsRow(glyph: .folder, title: "Keep sessions", trailing: [keep])]),
            group("Appearance", [SettingsRow(glyph: .palette, title: "Accent color", trailing: [accent])]),
            group("Permissions", [screen.row, microphone.row, accessibility.row]),
        ])
        whenFinished.picked = { [weak self, weak app] value in
            app?.environment.defaults.set(value, forKey: FinishDestination.defaultsKey)
            self?.refresh()
        }
        keep.picked = { [weak app] value in
            guard let days = Int(value) else { return }
            app?.environment.defaults.set(days, forKey: HistoryKeeper.retentionDefaultsKey)
        }
        provider.picked = { [weak app] value in
            guard let app, let chosen = Provider(rawValue: value) else { return }
            app.chooseVoice(VoiceChoice(provider: chosen, model: chosen.voiceModels.first?.id ?? ""))
        }
        model.picked = { [weak app] value in
            guard let app else { return }
            app.chooseVoice(VoiceChoice(provider: app.voiceChoice.provider, model: value))
        }
    }

    var retentionDays: Int {
        let stored = app.environment.defaults.integer(forKey: HistoryKeeper.retentionDefaultsKey)
        return Self.retentionChoices.contains(stored) ? stored : 30
    }

    func refresh() {
        let destination = app.finishDestination
        whenFinished.selection = destination.rawValue
        dim.isOn = app.dimsOutside
        accent.show(app.accent)
        keep.selection = String(retentionDays)
        let saved = app.keys.saved
        let choice = app.voiceChoice
        needsKey.isHidden = !saved.isEmpty
        for row in voiceRows { row.isHidden = saved.isEmpty }
        provider.placeholder = "\(choice.provider.name) · no key"
        provider.groups = [DropdownGroup(options: saved.map { DropdownOption(value: $0.rawValue, label: $0.name) })]
        provider.selection = choice.provider.rawValue
        model.groups = [DropdownGroup(options: choice.provider.voiceModels.map { DropdownOption(value: $0.id, label: $0.label) })]
        model.selection = choice.model
        screen.show(app.environment.screenAccess())
        microphone.show(!app.environment.microphoneDenied())
        accessibility.row.isHidden = destination != .paste
        accessibility.show(app.environment.accessibilityTrusted())
    }
}

final class LinkButton: HoverControl {
    let link: String
    private(set) var copied = false
    private var reset: Task<Void, Never>?

    init(_ link: String, copy: @escaping (String) -> Void) {
        self.link = link
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("Copy " + link)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Copy " + link)
        onPress = { [weak self] in
            guard let self else { return }
            copy(link)
            copied = true
            needsDisplay = true
            reset?.cancel()
            reset = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
                self?.copied = false
                self?.needsDisplay = true
            }
        }
        widthAnchor.constraint(equalToConstant: 300).isActive = true
        heightAnchor.constraint(equalToConstant: Theme.controlHeight).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        bounds.fill(hovering ? Theme.tileHover : Theme.tile, radius: Theme.controlRadius)
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(13.5), .foregroundColor: Theme.ink]
        let size = link.size(withAttributes: attributes)
        link.draw(at: CGPoint(x: 14, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        let icon = CGRect(x: bounds.maxX - 12 - 18, y: (bounds.height - 18) / 2, width: 18, height: 18)
        (copied ? Glyph.check : Glyph.copy).draw(in: icon, color: copied ? Theme.accent : Theme.ink)
    }
}

@MainActor
final class LinksPage: SettingsPage {
    static let captureLink = "agent-annotate://capture"
    let view: NSView
    let copy: LinkButton
    private let detail: NSTextField
    private unowned let app: AnnotateApp

    init(app: AnnotateApp) {
        self.app = app
        copy = LinkButton(Self.captureLink) { [weak app] link in
            guard let board = app?.pasteboard() else { return }
            board.clearContents()
            board.setString(link, forType: .string)
        }
        let row = SettingsRow(glyph: .link, title: "Capture", detail: "Opens the picker", trailing: [copy])
        guard let detail = row.detailLabel else { preconditionFailure("The capture link row has a detail line") }
        self.detail = detail
        view = page("Links", [group(nil, [row])])
    }

    func refresh() {
        detail.stringValue = app.openShortcutLabel.map { "Opens the picker, same as \($0)" } ?? "Opens the picker"
    }
}
