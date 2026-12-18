import AppKit

struct ShortcutRecording: Equatable {
    let command: Command
    var preview: [String] = []
    var note: String?
    var taken: KeyCombo?
}

final class ShortcutField: HoverControl {
    let command: Command
    weak var page: ShortcutsPage?
    var combo: KeyCombo? { didSet { changed() } }
    var recording: ShortcutRecording? { didSet { changed() } }

    init(_ command: Command) {
        self.command = command
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("Change \(command.name) shortcut")
        setAccessibilityRole(.button)
        onPress = { [weak self] in
            guard let self, recording == nil else { return }
            page?.start(command)
        }
        heightAnchor.constraint(equalToConstant: 36).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    private static let tileFont = Theme.mono(14)
    private static let quietFont = Theme.font(Theme.textSize, .semibold)
    private static let noteFont = Theme.font(Theme.textSize - 1, .semibold)

    private enum Content {
        case tiles([String])
        case words(String, NSColor, NSFont)
    }

    private var content: Content {
        if let recording {
            if let note = recording.note { return .words(note, Theme.ink, Self.noteFont) }
            if !recording.preview.isEmpty { return .tiles(recording.preview) }
            return .words("Record…", Theme.inkFaint, Self.quietFont)
        }
        if let combo { return .tiles(combo.tiles) }
        return .words("Disabled", Theme.inkFaint, Self.quietFont)
    }

    private static func tileWidth(_ key: String) -> CGFloat {
        max(28, ceil(key.size(withAttributes: [.font: tileFont]).width) + 12)
    }

    private var contentWidth: CGFloat {
        switch content {
        case let .tiles(keys): keys.map(Self.tileWidth).reduce(0, +) + CGFloat(max(0, keys.count - 1)) * 5
        case let .words(words, _, font): ceil(words.size(withAttributes: [.font: font]).width) + 8
        }
    }

    override var intrinsicContentSize: NSSize {
        let padding: CGFloat = recording == nil ? 12 : 24
        return NSSize(width: max(recording == nil ? 64 : 124, contentWidth + padding), height: 36)
    }

    private func changed() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
        let keys = combo.map { $0.tiles.joined(separator: " ") } ?? "Disabled"
        setAccessibilityLabel(recording == nil ? "Change \(command.name) shortcut, \(keys)" : "Recording \(command.name) shortcut")
        setAccessibilityValue(recording?.note)
    }

    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 13, yRadius: 13).fill() }

    override func draw(_ dirtyRect: NSRect) {
        if let recording {
            bounds.fill(Theme.field, radius: 13, ring: recording.note == nil ? Theme.accent : Theme.attention, ringWidth: 2)
        } else if hovering {
            bounds.fill(.clear, radius: 13, ring: Theme.inkFaint, ringWidth: 1.5)
        }
        let width = contentWidth
        var x = recording == nil ? bounds.width - 6 - width : (bounds.width - width) / 2
        switch content {
        case let .tiles(keys):
            for key in keys {
                let tile = CGRect(x: x, y: 4, width: Self.tileWidth(key), height: 28)
                tile.fill(Theme.tile, radius: Theme.controlRadius, ring: Theme.selectionRing)
                let attributes: [NSAttributedString.Key: Any] = [.font: Self.tileFont, .foregroundColor: Theme.ink]
                let size = key.size(withAttributes: attributes)
                key.draw(at: CGPoint(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2), withAttributes: attributes)
                x += tile.width + 5
            }
        case let .words(words, color, font):
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = words.size(withAttributes: attributes)
            words.draw(at: CGPoint(x: x + 4, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        }
    }

    override func keyDown(with event: NSEvent) {
        if recording != nil { page?.record(event) } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording != nil, event.type == .keyDown, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        page?.record(event)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        if recording != nil { page?.held(event.modifierFlags) } else { super.flagsChanged(with: event) }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, recording != nil { page?.stop() }
        return resigned
    }
}

@MainActor
final class ShortcutRow {
    let command: Command
    weak var page: ShortcutsPage? { didSet { field.page = page } }
    let view: SettingsRow
    let field: ShortcutField
    let reset: TileButton
    let remove: TileButton
    let reassign: TileButton
    private let hint = text("Del disables · Esc cancels", size: 12, color: Theme.inkFaint)
    private let actions = NSView()

    init(_ command: Command) {
        self.command = command
        field = ShortcutField(command)
        reset = TileButton("Reset \(command.name) shortcut", glyph: .back, style: .icon) {}
        remove = TileButton("Disable \(command.name) shortcut", glyph: .cross, style: .icon) {}
        reassign = TileButton("Reassign") {}
        reassign.refusesFocus = true
        reset.toolTip = "Reset to default"
        remove.toolTip = "Disable"
        actions.translatesAutoresizingMaskIntoConstraints = false
        actions.alphaValue = 0.6
        actions.addSubview(reset)
        actions.addSubview(remove)
        NSLayoutConstraint.activate([
            actions.widthAnchor.constraint(equalToConstant: 60),
            actions.heightAnchor.constraint(equalToConstant: 30),
            reset.leadingAnchor.constraint(equalTo: actions.leadingAnchor),
            reset.centerYAnchor.constraint(equalTo: actions.centerYAnchor),
            remove.trailingAnchor.constraint(equalTo: actions.trailingAnchor),
            remove.centerYAnchor.constraint(equalTo: actions.centerYAnchor),
        ])
        view = SettingsRow(glyph: command.glyph, title: command.name, detail: "macOS could not register this shortcut.",
                           trailing: [hint, reassign, field, actions],
                           padding: NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 10))
        view.content.spacing = 8
        view.detailLabel?.textColor = Theme.attentionInk
        view.identifier = NSUserInterfaceItemIdentifier("shortcut \(command.rawValue)")
        reset.onPress = { [weak self] in self?.page?.reset(command) }
        remove.onPress = { [weak self] in self?.page?.remove(command) }
        reassign.onPress = { [weak self] in self?.page?.take() }
    }

    func update(_ combo: KeyCombo?, changed: Bool, recording: ShortcutRecording?, failed: Bool) {
        field.combo = combo
        field.recording = recording
        let active = recording != nil
        hint.isHidden = !active || recording?.taken != nil
        reassign.isHidden = recording?.taken == nil
        actions.isHidden = active
        reset.isHidden = !changed
        remove.isHidden = combo == nil
        view.detailLabel?.isHidden = !failed
    }
}

@MainActor
final class ShortcutsPage: SettingsPage {
    let view: NSView
    let restore: TileButton
    private(set) var rows: [ShortcutRow] = []
    private(set) var recording: ShortcutRecording?
    private unowned let app: AnnotateApp

    init(app: AnnotateApp) {
        self.app = app
        let restore = TileButton("Restore defaults") {}
        self.restore = restore
        let rows = Command.allCases.map { ShortcutRow($0) }
        self.rows = rows
        view = page("Shortcuts", trailing: restore, [
            group("Capture", rows.filter { $0.command == .open }.map(\.view)),
            group("Toolbar", rows.filter { $0.command != .open }.map(\.view)),
        ])
        for row in rows { row.page = self }
        restore.onPress = { [weak self] in self?.restoreDefaults() }
    }

    func row(_ command: Command) -> ShortcutRow? { rows.first { $0.command == command } }

    func refresh() {
        let shortcuts = app.shortcuts
        restore.isEnabled = shortcuts.isCustomized
        for row in rows {
            let command = row.command
            row.update(shortcuts.combo(command), changed: shortcuts.isChanged(command),
                       recording: recording?.command == command ? recording : nil,
                       failed: command == .open && app.hotKeyFailed)
        }
    }

    func leave() {
        if recording != nil { stop() }
    }

    func start(_ command: Command, taken: KeyCombo? = nil) {
        if recording != nil { stop() }
        var next = ShortcutRecording(command: command)
        if let taken, let owner = app.shortcuts.owner(of: taken, except: command) {
            next.preview = taken.tiles
            next.taken = taken
            next.note = "Already used by \(owner.name)"
        }
        recording = next
        app.pauseHotKey(true)
        if let field = row(command)?.field { field.window?.makeFirstResponder(field) }
    }

    func stop() {
        guard recording != nil else { return }
        recording = nil
        app.pauseHotKey(false)
    }

    func record(_ event: NSEvent) {
        guard var current = recording, !event.isARepeat else { return }
        let code = KeyCombo.code(event)
        let bare = event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
        if code == 48 || (code == 53 && bare) {
            stop()
            return
        }
        if code == 36, bare, current.taken != nil {
            take()
            return
        }
        if code == 51 || code == 117, bare {
            update { $0.set(nil, for: current.command) }
            stop()
            return
        }
        current.note = nil
        current.taken = nil
        guard let combo = KeyCombo(event: event) else {
            current.preview = KeyCombo.held(event.modifierFlags)
            recording = current
            refresh()
            return
        }
        current.preview = combo.tiles
        if !current.command.everywhere || combo.worksEverywhere {
            if Shortcuts.reserved.contains(combo.label) {
                current.note = "That shortcut is reserved"
            } else if let owner = app.shortcuts.owner(of: combo, except: current.command) {
                current.taken = combo
                current.note = "Already used by \(owner.name)"
            } else {
                update { $0.set(combo, for: current.command) }
                stop()
                return
            }
        }
        recording = current
        refresh()
    }

    func held(_ flags: NSEvent.ModifierFlags) {
        guard var current = recording, current.note == nil,
              current.preview.allSatisfy({ "⌃⌥⇧⌘".contains($0) }) else { return }
        current.preview = KeyCombo.held(flags)
        recording = current
        refresh()
    }

    func take() {
        guard let current = recording, let taken = current.taken else { return }
        update { shortcuts in
            while let owner = shortcuts.owner(of: taken, except: current.command) { shortcuts.set(nil, for: owner) }
            shortcuts.set(taken, for: current.command)
        }
        stop()
    }

    func reset(_ command: Command) {
        if app.shortcuts.owner(of: command.standard, except: command) != nil {
            start(command, taken: command.standard)
            refresh()
        } else {
            update { $0.custom[command] = nil }
        }
    }

    func remove(_ command: Command) {
        update { $0.set(nil, for: command) }
    }

    func restoreDefaults() {
        if recording != nil { stop() }
        let before = app.shortcuts
        app.setShortcuts(Shortcuts())
        app.settings?.toast.show("Default shortcuts restored") { [weak app] in app?.setShortcuts(before) }
    }

    private func update(_ change: (inout Shortcuts) -> Void) {
        var shortcuts = app.shortcuts
        change(&shortcuts)
        app.setShortcuts(shortcuts)
    }
}
