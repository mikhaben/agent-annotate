@testable import AgentAnnotateKit
import AppKit
import Carbon

@MainActor
enum ShortcutCheck {
    static func event(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: 0, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false,
                                           keyCode: UInt16(code)) else {
            throw VoiceFailure(message: "Could not make a local key event")
        }
        return event
    }

    static func page(_ app: AnnotateApp) throws -> ShortcutsPage {
        _ = try SettingsCheck.open(app, .shortcuts)
        guard let page = app.settings?.page as? ShortcutsPage else { throw VoiceFailure(message: "Shortcuts did not open") }
        return page
    }

    static func row(_ page: ShortcutsPage, _ command: Command) throws -> ShortcutRow {
        guard let row = page.row(command) else { throw VoiceFailure(message: "Missing shortcut row \(command.name)") }
        return row
    }

    static func links(_ app: AnnotateApp) throws -> NSView {
        let view = try SettingsCheck.open(app, .links)
        app.settings?.refresh()
        return view
    }
}

extension AnnotateApp {
    private static func checkShortcutRows() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let pen = KeyCombo(code: 40, key: "K")
        var stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode(["pen": pen])) as? [String: Any] ?? [:]
        stored["arrow"] = "unreadable"
        stored["undo"] = NSNull()
        rig.defaults.set(try JSONSerialization.data(withJSONObject: stored), forKey: Shortcuts.defaultsKey)
        let read = Shortcuts(defaults: rig.defaults)
        try VoiceCheck.expect(read.combo(.pen) == pen && read.combo(.arrow) == Command.arrow.standard && read.combo(.undo) == nil,
                              "An unreadable shortcut must fall back alone, keeping the other rows")
    }

    private static func checkEverywhereShortcuts() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let menu = app.makeStatusMenu()
        app.applyShortcuts()
        let page = try ShortcutCheck.page(app)
        let added: [Command] = [.selectWindow, .selectRegion, .captureScreen]
        try VoiceCheck.expect(Command.groups.first?.commands == [.open] + added && added.allSatisfy { app.shortcuts.combo($0) == nil }
                              && Array(rig.hotKeys.live.keys) == [.open] && !app.shortcuts.isCustomized,
                              "The three new capture actions start without a shortcut")
        for (index, command) in added.enumerated() {
            let row = try ShortcutCheck.row(page, command)
            try VoiceCheck.expect(row.reset.isHidden && row.remove.isHidden, "\(command.name) has nothing to reset or remove yet")
            page.start(command)
            page.record(try ShortcutCheck.event(18 + index, "\(index + 1)"))
            try VoiceCheck.expect(page.recording != nil, "\(command.name) must refuse a key without ⌘, ⌃ or ⌥")
            page.record(try ShortcutCheck.event(18 + index, "\(index + 1)", [.control, .option]))
            let combo = KeyCombo(code: UInt16(18 + index), key: "\(index + 1)", option: true, control: true)
            let item = menu.items[index + 1]
            try VoiceCheck.expect(rig.hotKeys.live[command] == combo && item.title == command.name && item.keyEquivalent == "\(index + 1)"
                                  && item.keyEquivalentModifierMask == [.control, .option],
                                  "\(command.name) must register and show its key in the menu")
            try VoiceCheck.expect(row.reset.isHidden && !row.remove.isHidden, "\(command.name) must offer only removal")
        }
        page.start(.selectRegion)
        page.record(try ShortcutCheck.event(18, "1", [.control, .option]))
        try VoiceCheck.expect(page.recording?.note == "Already used by Select a window", "A conflict must name the other action")
        page.take()
        try VoiceCheck.expect(rig.hotKeys.live[.selectWindow] == nil && rig.hotKeys.live[.selectRegion]?.key == "1"
                              && menu.items[1].keyEquivalent.isEmpty, "Reassign must move the combination")
        rig.hotKeys.refused = [.selectRegion]
        app.applyShortcuts()
        try VoiceCheck.expect(app.failedHotKeys == [.selectRegion] && rig.hotKeys.live.keys.sorted { $0.rawValue < $1.rawValue } == [.captureScreen, .open]
                              && menu.items[2].keyEquivalent.isEmpty && menu.items[2].toolTip != nil && menu.items[0].toolTip == nil
                              && SettingsCheck.shows("macOS could not register this shortcut.", in: try ShortcutCheck.row(page, .selectRegion).view)
                              && !SettingsCheck.shows("macOS could not register this shortcut.", in: try ShortcutCheck.row(page, .open).view),
                              "A refused combination must fail alone, on its own row")
        rig.hotKeys.refused = []
        try ShortcutCheck.row(page, .selectRegion).remove.press()
        try VoiceCheck.expect(rig.hotKeys.live[.selectRegion] == nil && app.shortcuts.combo(.selectRegion) == nil
                              && !app.shortcuts.isChanged(.selectRegion), "Removing must unregister it")
        let read = Shortcuts(defaults: rig.defaults)
        try VoiceCheck.expect(read.combo(.captureScreen)?.key == "3" && read.combo(.selectWindow) == nil, "The new shortcuts are remembered")
        app.settings?.window.close()
    }

    static func checkShortcuts() async throws {
        try checkShortcutRows()
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let menu = app.makeStatusMenu()
        app.applyShortcuts()
        let open = KeyCombo(code: UInt16(kVK_ANSI_A), key: "A", command: true, shift: true)
        try VoiceCheck.expect(rig.hotKeys.registered == open && menu.items[0].keyEquivalent == "a"
                              && menu.items[0].keyEquivalentModifierMask == [.command, .shift],
                              "The default everywhere shortcut registers ⇧⌘A and shows it in the menu")
        try VoiceCheck.expect(SettingsCheck.shows("Opens the picker, same as ⇧⌘A", in: try ShortcutCheck.links(app)),
                              "Links names the current open shortcut")
        let session = try rig.session()
        let recording = app.attachVoiceFixture(session)
        try VoiceCheck.expect(try VoiceCheck.button("Pen", in: recording.view).toolTip == "Pen · P"
                              && (try VoiceCheck.button("Finish", in: recording.view).toolTip) == "Finish · Return"
                              && (try VoiceCheck.button("Use the app", in: recording.view).toolTip) == "Use the app · V, or hold Space",
                              "Dock tooltips name the tool and its current combination")

        var page = try ShortcutCheck.page(app)
        try VoiceCheck.expect(!page.restore.isEnabled, "Restore defaults is off while nothing changed")
        page.start(.open)
        try VoiceCheck.expect(rig.hotKeys.registered == nil, "Recording pauses the everywhere shortcut")
        app.settings?.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        try VoiceCheck.expect(page.recording == nil && rig.hotKeys.registered == open,
                              "Leaving Settings ends recording and registers the everywhere shortcut again")
        page.start(.open)
        page.record(try ShortcutCheck.event(40, "k"))
        page.record(try ShortcutCheck.event(40, "K", [.shift]))
        try VoiceCheck.expect(page.recording?.preview == ["⇧", "K"] && app.shortcuts.combo(.open) == open,
                              "The everywhere shortcut must include ⌘, ⌃ or ⌥")
        page.record(try ShortcutCheck.event(12, "q", [.command]))
        try VoiceCheck.expect(page.recording?.note == "That shortcut is reserved", "⌘Q stays fixed")
        page.record(try ShortcutCheck.event(96, "\u{F708}"))
        try VoiceCheck.expect(page.recording == nil && app.shortcuts.combo(.open) == KeyCombo(code: 96, key: "F5")
                              && rig.hotKeys.registered == KeyCombo(code: 96, key: "F5"),
                              "A bare function key works as the everywhere shortcut")
        page.start(.open)
        page.record(try ShortcutCheck.event(40, "k", [.control, .option]))
        let moved = KeyCombo(code: 40, key: "K", option: true, control: true)
        try VoiceCheck.expect(page.recording == nil && app.shortcuts.combo(.open) == moved && rig.hotKeys.registered == moved,
                              "A new everywhere shortcut is stored and registered")
        try VoiceCheck.expect(menu.items[0].keyEquivalent == "k" && menu.items[0].keyEquivalentModifierMask == [.control, .option],
                              "The menu shows the new combination")
        try VoiceCheck.expect(SettingsCheck.shows("Opens the picker, same as ⌃⌥K", in: try ShortcutCheck.links(app)),
                              "Links shows the new combination")
        page = try ShortcutCheck.page(app)
        try VoiceCheck.expect(!(try ShortcutCheck.row(page, .open).reset.isHidden) && page.restore.isEnabled,
                              "A changed row offers reset")
        page.view.layoutSubtreeIfNeeded()
        for command in Command.allCases {
            let row = try ShortcutCheck.row(page, command)
            guard command.standard != nil else { continue }
            let shown = [row.field, row.reset, row.remove].filter { !$0.isHidden }
            let gaps = zip(shown, shown.dropFirst()).map { $1.frame.minX - $0.frame.maxX }
            try VoiceCheck.expect(row.reset.isHidden == (command != .open) && !row.remove.isHidden && gaps.allSatisfy { (0...9).contains($0) },
                                  "\(command.name) must read key, reset when changed, then ×, gaps \(gaps)")
        }
        try VoiceCheck.expect(["Capture", "Tools", "Edit", "Session"].allSatisfy { SettingsCheck.shows($0, in: page.view) },
                              "Shortcuts must group rows as Capture, Tools, Edit and Session")
        try VoiceCheck.expect(SettingsCheck.shows("Or hold Space", in: try ShortcutCheck.row(page, .pointer).view),
                              "Use the app must say it also works by holding Space")

        page.start(.pen)
        page.record(try ShortcutCheck.event(0, "a"))
        let pen = try ShortcutCheck.row(page, .pen)
        try VoiceCheck.expect(page.recording?.note == "Already used by Arrow" && !pen.reassign.isHidden,
                              "A conflict names the other command and offers Reassign")
        page.record(try VoiceCheck.enter())
        try VoiceCheck.expect(app.shortcuts.combo(.pen)?.label == "A" && app.shortcuts.combo(.arrow) == nil,
                              "Reassign takes the combination and leaves the other row empty")
        try VoiceCheck.expect(app.shortcuts.command(for: try ShortcutCheck.event(0, "a")) == .pen,
                              "The toolbar follows the reassigned key")
        try VoiceCheck.expect(app.shortcuts.command(for: try ShortcutCheck.event(2, "ф")) == nil
                              && app.shortcuts.command(for: try ShortcutCheck.event(0, "ф")) == .pen,
                              "A non-Latin layout falls back to the physical key")
        try VoiceCheck.expect(try VoiceCheck.button("Pen", in: recording.view).toolTip == "Pen · A"
                              && (try VoiceCheck.button("Arrow", in: recording.view).toolTip) == "Arrow",
                              "Dock tooltips follow changes")

        page.reset(.arrow)
        try VoiceCheck.expect(page.recording?.command == .arrow && page.recording?.note == "Already used by Pen",
                              "Resetting onto a used combination asks to reassign")
        page.record(try VoiceCheck.escape())
        try VoiceCheck.expect(page.recording == nil && app.shortcuts.combo(.arrow) == nil, "Escape cancels recording")

        try ShortcutCheck.row(page, .undo).remove.press()
        try VoiceCheck.expect(app.shortcuts.combo(.undo) == nil
                              && app.shortcuts.command(for: try ShortcutCheck.event(6, "z", [.command])) == nil,
                              "The × removes the shortcut")
        try await VoiceCheck.mark(session)
        let before = session.marks.count
        _ = app.key(try ShortcutCheck.event(6, "z", [.command]))
        try VoiceCheck.expect(session.marks.count == before, "A removed shortcut does nothing")

        page.start(.redo)
        page.record(try ShortcutCheck.event(51, "\u{7f}"))
        try VoiceCheck.expect(page.recording == nil && app.shortcuts.combo(.redo) == nil, "Delete while recording removes the shortcut")

        try VoiceCheck.expect(rig.hotKeys.registered != nil, "The everywhere shortcut is registered before it is removed")
        try ShortcutCheck.row(page, .open).remove.press()
        try VoiceCheck.expect(app.shortcuts.combo(.open) == nil && rig.hotKeys.registered == nil
                              && menu.items[0].keyEquivalent.isEmpty, "Removing the everywhere shortcut unregisters it")
        try VoiceCheck.expect(SettingsCheck.shows("Opens the picker", in: try ShortcutCheck.links(app)),
                              "Links drops the combination when it is removed")

        let restored = Shortcuts(defaults: rig.defaults)
        try VoiceCheck.expect(restored.combo(.open) == nil && restored.combo(.pen)?.label == "A",
                              "Shortcuts are remembered")
        page = try ShortcutCheck.page(app)
        page.restore.press()
        try VoiceCheck.expect(!app.shortcuts.isCustomized && rig.hotKeys.registered == open
                              && app.settings?.toast.visibleText == "Default shortcuts restored",
                              "Restore defaults resets every row and offers Undo")
        app.settings?.toast.runUndo()
        try VoiceCheck.expect(app.shortcuts.combo(.pen)?.label == "A" && app.shortcuts.combo(.open) == nil,
                              "Undo brings back the changed shortcuts")
        page.restore.press()

        rig.hotKeys.accepts = false
        app.applyShortcuts()
        page = try ShortcutCheck.page(app)
        try VoiceCheck.expect(app.failedHotKeys == [.open] && SettingsCheck.shows("macOS could not register this shortcut.", in: page.view)
                              && menu.items[0].keyEquivalent.isEmpty && menu.items[0].toolTip != nil,
                              "A failed registration shows on its row and leaves the menu without a combination")
        try VoiceCheck.expect(SettingsCheck.shows("Opens the picker", in: try ShortcutCheck.links(app)),
                              "Links does not promise a shortcut that failed to register")
        rig.hotKeys.accepts = true
        app.applyShortcuts()
        app.settings?.window.close()

        try checkEverywhereShortcuts()
        print("Shortcuts record, reserve, reassign, remove, reset, restore, register, fail visibly and cover the four global actions passed")
    }
}
