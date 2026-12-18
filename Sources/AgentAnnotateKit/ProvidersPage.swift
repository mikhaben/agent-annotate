import AppKit

final class KeyField: Surface {
    let input = NSSecureTextField()
    private let masked = NSTextField(labelWithString: "")

    init(_ provider: Provider) {
        super.init(fill: Theme.field, radius: Theme.controlRadius)
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = Theme.mono(13.5)
        input.textColor = Theme.ink
        input.placeholderAttributedString = NSAttributedString(string: "API key", attributes: [
            .font: Theme.font(13.5), .foregroundColor: Theme.inkFaint,
        ])
        input.setAccessibilityLabel("\(provider.name) API key")
        input.identifier = NSUserInterfaceItemIdentifier("\(provider.name) API key")
        input.cell?.isScrollable = true
        masked.font = Theme.mono(13.5)
        masked.textColor = Theme.ink
        masked.lineBreakMode = .byTruncatingTail
        masked.identifier = NSUserInterfaceItemIdentifier("\(provider.name) saved key")
        masked.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = stack([GlyphView(.key, color: Theme.inkFaint), input, masked], spacing: 10)
        pin(row, inside: self, insets: NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14))
        widthAnchor.constraint(equalToConstant: 250).isActive = true
        heightAnchor.constraint(equalToConstant: Theme.controlHeight).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    func show(mask: String?, enabled: Bool) {
        masked.stringValue = mask ?? ""
        masked.isHidden = mask == nil
        input.isHidden = mask != nil
        input.isEnabled = enabled
        input.alphaValue = enabled ? 1 : 0.5
    }
}

@MainActor
final class ProviderRow: NSObject, NSTextFieldDelegate {
    let provider: Provider
    let view = Surface(fill: Theme.card, radius: Theme.cardRadius, ring: Theme.cardRing)
    let field: KeyField
    let add: TileButton
    let save: TileButton
    let remove: TileButton
    let busy = stack([GlyphView(.spinner, side: 18, color: Theme.inkSoft), text("Verifying…", weight: .semibold, color: Theme.inkSoft)],
                     spacing: 8)
    let message = NoticeBox("")
    private unowned let keys: ProviderKeys

    init(_ provider: Provider, keys: ProviderKeys) {
        self.provider = provider
        self.keys = keys
        field = KeyField(provider)
        add = TileButton("Add key") { [weak keys] in
            keys?.edit(provider)
        }
        save = TileButton("Save", style: .primary) { [weak keys] in keys?.submit(provider) }
        remove = TileButton("Remove", style: .remove) { [weak keys] in keys?.remove(provider) }
        super.init()
        add.identifier = NSUserInterfaceItemIdentifier("Add key \(provider.name)")
        save.identifier = NSUserInterfaceItemIdentifier("Save \(provider.name)")
        remove.identifier = NSUserInterfaceItemIdentifier("Remove \(provider.name)")
        field.input.delegate = self
        var badges: [NSView] = [badge(.mic, "Speech to text")]
        if provider.writesText { badges.append(badge(.wand, "Transformations")) }
        let name = text(provider.name, weight: .semibold)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let line = stack([stack([name, stack(badges, spacing: 4)], spacing: 12), spacer, field, busy, add, save, remove],
                         spacing: 8)
        line.setCustomSpacing(14, after: spacer)
        let body = column([line, message], spacing: 10)
        pin(body, inside: view, insets: NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16))
        line.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.controlHeight).isActive = true
        view.identifier = NSUserInterfaceItemIdentifier("provider \(provider.name)")
    }

    private func badge(_ glyph: Glyph, _ label: String) -> NSView {
        let tile = Surface(fill: Theme.tile, radius: 6)
        tile.widthAnchor.constraint(equalToConstant: 20).isActive = true
        tile.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let icon = GlyphView(glyph, side: 11)
        tile.addSubview(icon)
        icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor).isActive = true
        icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor).isActive = true
        tile.toolTip = label
        tile.setAccessibilityElement(true)
        tile.setAccessibilityLabel(label)
        return tile
    }

    func refresh() {
        let state = keys.state(provider)
        var shown: Set<NSView> = []
        var note: String?
        switch state {
        case .none: shown = [add]
        case .editing: shown = [field, save]
        case .verifying: shown = [field, busy]
        case let .saved(mask):
            shown = [field, remove]
            field.input.stringValue = ""
            field.show(mask: mask, enabled: true)
            note = keys.failedRemovals[provider]
        case let .refused(reason), let .unreachable(reason):
            shown = [field, save]
            note = reason
        case let .unreadable(reason):
            shown = [add, remove]
            note = reason
        }
        if case .saved = state {} else {
            field.show(mask: nil, enabled: state != .verifying)
            if field.input.stringValue != keys.drafts[provider] ?? "" { field.input.stringValue = keys.drafts[provider] ?? "" }
        }
        for view in [field, busy, add, save, remove] as [NSView] { view.isHidden = !shown.contains(view) }
        save.isEnabled = !(keys.drafts[provider] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        message.label.stringValue = note ?? ""
        message.isHidden = note == nil
    }

    func controlTextDidChange(_ notification: Notification) {
        keys.drafts[provider] = field.input.stringValue
        save.isEnabled = !field.input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            keys.submit(provider)
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)), field.input.stringValue.isEmpty {
            keys.stopEditing(provider)
            return true
        }
        return false
    }
}

@MainActor
final class ProvidersPage: SettingsPage {
    let view: NSView
    let rows: [ProviderRow]
    private var focusAfterEdit: Provider?

    init(app: AnnotateApp) {
        rows = Provider.allCases.map { ProviderRow($0, keys: app.keys) }
        view = page("Providers", [column(rows.map(\.view), spacing: 8)])
    }

    func row(_ provider: Provider) -> ProviderRow? { rows.first { $0.provider == provider } }

    func refresh() {
        for row in rows {
            let wasEditing = !row.field.isHidden && !row.field.input.isHidden
            row.refresh()
            if !wasEditing, !row.field.isHidden, !row.field.input.isHidden, row.field.input.isEnabled {
                row.field.window?.makeFirstResponder(row.field.input)
            }
        }
    }

    func focus(_ provider: Provider) {
        guard let row = row(provider), !row.field.input.isHidden else { return }
        row.field.window?.makeFirstResponder(row.field.input)
    }
}

@MainActor
final class VoicePage: SettingsPage {
    let view: NSView
    let voice: SwitchControl
    let provider = Dropdown("Transcription provider")
    let model = Dropdown("Transcription model")
    private let needsKey: SettingsRow
    private let transcription: NSView
    private let microphone: NSView
    private unowned let app: AnnotateApp

    init(app: AnnotateApp) {
        self.app = app
        voice = SwitchControl("Voice for new captures", isOn: false) { [weak app] _ in app?.toggleVoice() }
        needsKey = SettingsRow(glyph: .key, title: "Voice needs a provider key.", trailing: [
            TileButton("Open Providers", style: .primary) { [weak app] in app?.settings?.show(.providers) },
        ])
        transcription = group("Transcription", [
            SettingsRow(title: "Provider", trailing: [provider]),
            SettingsRow(title: "Model", trailing: [model]),
        ])
        let open = TileButton("Open System Settings", height: 32) { [weak app] in
            if let url = SystemSettings.microphone { app?.environment.openURL(url) }
        }
        microphone = group("Microphone", [NoticeBox("Microphone access is denied.", trailing: [open])])
        view = page("Voice", [
            group(nil, [SettingsRow(glyph: .mic, title: "Voice for new captures", trailing: [voice]), needsKey]),
            transcription, microphone,
        ])
        provider.picked = { [weak app] value in
            guard let app, let chosen = Provider(rawValue: value) else { return }
            app.chooseVoice(VoiceChoice(provider: chosen, model: chosen.voiceModels.first?.id ?? ""))
        }
        model.picked = { [weak app] value in
            guard let app else { return }
            app.chooseVoice(VoiceChoice(provider: app.voiceChoice.provider, model: value))
        }
    }

    var microphoneHidden: Bool { microphone.isHidden }

    func refresh() {
        let saved = app.keys.saved
        let choice = app.voiceChoice
        let ready = saved.contains(choice.provider)
        voice.isOn = app.wantsVoice && ready
        needsKey.isHidden = !saved.isEmpty
        transcription.isHidden = saved.isEmpty
        provider.placeholder = "\(choice.provider.name) · no key"
        provider.groups = [DropdownGroup(options: saved.map { DropdownOption(value: $0.rawValue, label: $0.name) })]
        provider.selection = choice.provider.rawValue
        model.groups = [DropdownGroup(options: choice.provider.voiceModels.map { DropdownOption(value: $0.id, label: $0.label) })]
        model.selection = choice.model
        microphone.isHidden = !app.environment.microphoneDenied()
    }
}
