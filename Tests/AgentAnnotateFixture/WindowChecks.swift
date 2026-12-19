@testable import AgentAnnotateKit
import AppKit

final class EditRecorder: NSTextView {
    var edits: [String] = []
    override func copy(_ sender: Any?) { edits.append("copy") }
    override func cut(_ sender: Any?) { edits.append("cut") }
    override func paste(_ sender: Any?) { edits.append("paste") }
}

extension AnnotateApp {
    static func checkStatusMenuPlace() throws {
        let notch = MenuBarScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), barHeight: 37)
        let button = CGSize(width: 38, height: 24)
        func place(_ x: CGFloat, _ y: CGFloat, offset: CGPoint?, screens: [MenuBarScreen]) -> CGPoint? {
            MenuBarScreen.menuOrigin(pointer: CGPoint(x: x, y: y), inButton: offset, button: button, menuWidth: 190, screens: screens)
        }
        let layouts: [(String, MenuBarScreen)] = [
            ("beside", MenuBarScreen(frame: CGRect(x: 1512, y: -458, width: 2560, height: 1440), barHeight: 24)),
            ("above", MenuBarScreen(frame: CGRect(x: -500, y: 982, width: 2560, height: 1440), barHeight: 24)),
        ]
        for (name, external) in layouts {
            let screens = [notch, external]
            try VoiceCheck.expect(place(880, 970, offset: CGPoint(x: 11, y: 12), screens: screens) == CGPoint(x: 869, y: 937),
                                  "\(name): the menu must start at the icon's left edge, clear of the notch display's taller bar so it does not scroll")
            let x = external.frame.minX + 1715
            let top = external.frame.maxY
            try VoiceCheck.expect(place(x, top - 12, offset: CGPoint(x: 20, y: 12), screens: screens) == CGPoint(x: x - 20, y: top - 32),
                                  "\(name): the menu must open on the display that was clicked")
            for stale in [CGPoint(x: -210, y: 12), CGPoint(x: 211, y: 12), CGPoint(x: 20, y: 600)] {
                try VoiceCheck.expect(place(x, top - 12, offset: stale, screens: screens) == CGPoint(x: x - 19, y: top - 32),
                                      "\(name): a stale icon frame must not move the menu away from the pointer")
            }
            try VoiceCheck.expect(place(x, top, offset: nil, screens: screens)?.y == top - 32,
                                  "\(name): a click on the very top edge must still open there")
        }
        try VoiceCheck.expect(place(1500, 970, offset: CGPoint(x: 19, y: 12), screens: [notch])?.x == 1512 - 190,
                              "The menu must stay on the clicked display")

        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let icon = NSButton(frame: CGRect(x: 0, y: 0, width: 38, height: 24))
        var opened: [CGPoint] = []
        var lit: [Bool] = []
        var pressed = 0
        func open(_ event: NSEvent?) {
            app.openStatusMenu(app.makeStatusMenu(), from: icon, event: event, pointer: CGPoint(x: 400, y: 970), screens: [notch],
                               popUp: { opened.append($0); lit.append(icon.isHighlighted) }, press: { pressed += 1 })
        }
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
            open(NSEvent.mouseEvent(with: type, location: CGPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0, windowNumber: 0,
                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        try VoiceCheck.expect(opened == [CGPoint(x: 381, y: 937), CGPoint(x: 381, y: 937)] && lit == [true, true]
                              && !icon.isHighlighted && pressed == 0,
                              "A click must open the menu under the pointer with the icon highlighted only meanwhile, got \(opened)")
        open(try VoiceCheck.enter())
        open(nil)
        try VoiceCheck.expect(pressed == 2 && opened.count == 2, "The keyboard and VoiceOver must open the menu from the button")
    }

    static func checkPointer() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try JourneyCheck.unwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        func crossing(_ type: NSEvent.EventType) throws -> NSEvent {
            try JourneyCheck.unwrap(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                           context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        }
        let dimmed = TileButton("Dimmed") {}
        dimmed.alphaValue = 0.6
        dimmed.mouseDown(with: try event(.leftMouseDown, .zero))
        try VoiceCheck.expect(dimmed.alphaValue < 0.6, "A dimmed button must look pressed too")
        dimmed.mouseUp(with: try event(.leftMouseUp, CGPoint(x: -50, y: -50)))
        try VoiceCheck.expect(abs(dimmed.alphaValue - 0.6) < 0.001, "A dimmed button must stay dimmed after a press")
        var presses = 0
        let tile = TileButton("Tile") { presses += 1 }
        let dock = DockButton("Dock") { presses += 1 }
        let (inside, outside) = (CGPoint(x: 20, y: 20), CGPoint(x: 150, y: 80))
        for control in [tile, dock] as [NSControl] {
            control.translatesAutoresizingMaskIntoConstraints = true
            control.frame = CGRect(x: 10, y: 10, width: 60, height: 30)
            window.contentView?.addSubview(control)
            presses = 0
            control.mouseDown(with: try event(.leftMouseDown, inside))
            try VoiceCheck.expect(presses == 0 && control.alphaValue < 1, "A button must look pressed and wait for the release")
            control.mouseDragged(with: try event(.leftMouseDragged, outside))
            try VoiceCheck.expect(control.alphaValue == 1, "Sliding off must let the button go")
            control.mouseUp(with: try event(.leftMouseUp, outside))
            try VoiceCheck.expect(presses == 0, "Releasing outside must cancel the press")
            control.mouseDown(with: try event(.leftMouseDown, inside))
            control.mouseUp(with: try event(.leftMouseUp, inside))
            control.mouseUp(with: try event(.leftMouseUp, inside))
            try VoiceCheck.expect(presses == 1 && control.alphaValue == 1, "One click must act once, got \(presses)")
            control.mouseEntered(with: try crossing(.mouseEntered))
            control.isHidden = true
            try VoiceCheck.expect(!(tile.hovering || dock.hover), "A hidden button must not come back lit")
            control.isHidden = false
            control.mouseEntered(with: try crossing(.mouseEntered))
            control.frame.origin = CGPoint(x: -500, y: 0)
            control.updateTrackingAreas()
            try VoiceCheck.expect(!(tile.hovering || dock.hover), "A button scrolled away from the pointer must not stay lit")
            control.removeFromSuperview()
        }
    }

    static func checkHide() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let (app, session, _, _) = try ToolbarCheck.recording(rig)
        let items = makeMainMenu().items[0].submenu?.items.filter { $0.keyEquivalent == "h" } ?? []
        func hides() -> [Bool] { items.map(app.validateMenuItem) }
        try VoiceCheck.expect(session.phase == .recording && hides() == [false, false], "⌘H must not hide the toolbar of a running recording")
        app.showSettings()
        try VoiceCheck.expect(session.phase == .paused && hides() == [true, true], "⌘H must work in Settings, which has a Dock icon to come back from")
        app.togglePause()
        try VoiceCheck.expect(session.phase == .recording && hides() == [false, false], "Resuming with Settings open must guard the toolbar again")
        app.settings?.window.close()
        app.teardown()
    }

    static func checkSettingsPanel() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        let page = try SettingsCheck.providers(app)
        guard let window = app.settings?.window else { throw VoiceFailure(message: "Settings did not open") }
        try VoiceCheck.expect(!(window is NSPanel) && window.styleMask.contains(.titled) && rig.inDock
                              && window.collectionBehavior.contains([.moveToActiveSpace, .fullScreenAuxiliary]),
                              "Settings must be an ordinary window with a Dock icon, in the Space the user is in, also over a full-screen app")
        try VoiceCheck.expect(window.level == .normal && window.sharingType != .none,
                              "Settings must be an ordinary shareable window, or the picker can't offer it and screenshots leave it out")
        let plain = NSWindow(contentRect: window.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        func working(_ window: NSWindow) -> [Bool] {
            [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map {
                window.standardWindowButton($0).map { !$0.isHidden && $0.isEnabled } == true
            }
        }
        try VoiceCheck.expect(window.styleMask.isSuperset(of: plain.styleMask) && working(window) == working(plain),
                              "Close, Minimize and Zoom must work as in any window, got \(working(window)) against \(working(plain))")
        window.setContentSize(CGSize(width: SettingsWindow.size.width, height: 900))
        window.contentView?.layoutSubtreeIfNeeded()
        let scroll = VoiceCheck.subviews(of: try JourneyCheck.unwrap(window.contentView)).compactMap { $0 as? NSScrollView }.map(\.frame.height).max()
        try VoiceCheck.expect(scroll == 900, "A taller window must show more of the page, got \(scroll ?? 0)")
        try VoiceCheck.expect(!app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true) && app.picker == nil,
                              "The Dock icon must bring Settings back, not open the picker")
        try VoiceCheck.expect(window.accessibilityRole() == .window && window.accessibilitySubrole() == .standardWindow,
                              "VoiceOver must see an ordinary window, got \(String(describing: window.accessibilitySubrole()))")

        func press(_ key: String, _ code: Int, _ flags: NSEvent.ModifierFlags = .command) throws -> Bool {
            window.performKeyEquivalent(with: try ShortcutCheck.event(code, key, flags))
        }
        let row = try JourneyCheck.unwrap(page.row(.openai))
        row.add.press()
        try VoiceCheck.expect(window.makeFirstResponder(row.field.input), "The key field must take the keyboard")
        let editor = try JourneyCheck.unwrap(window.firstResponder as? NSTextView)
        editor.insertText("sk-typed", replacementRange: editor.selectedRange())
        try VoiceCheck.expect(editor.string == "sk-typed", "Typing must reach the key field")
        try VoiceCheck.expect(try press("a", 0) && editor.selectedRange().length == 8, "⌘A must select the key")

        _ = try SettingsCheck.open(app, .transformations)
        guard let transformations = app.settings?.page as? TransformationsPage else {
            throw VoiceFailure(message: "Transformations did not open")
        }
        app.setTransformations([Transformation(instruction: "Fix", provider: .openai, model: "gpt-6-luna")])
        transformations.refresh()
        transformations.edit(0)
        let text = try JourneyCheck.unwrap(app.settings?.dialog?.textView)
        try VoiceCheck.expect(window.firstResponder === text, "The instruction must take the keyboard")
        text.setSelectedRange(NSRange(location: 3, length: 0))
        text.insertText(" grammar", replacementRange: text.selectedRange())
        text.breakUndoCoalescing()
        try VoiceCheck.expect(text.string == "Fix grammar" && (try press("z", 6)) && text.string == "Fix", "⌘Z must undo typing, got \(text.string)")
        try VoiceCheck.expect(try press("z", 6, [.command, .shift]) && text.string == "Fix grammar", "⇧⌘Z must redo it, got \(text.string)")
        app.settings?.dismissDialog()

        let recorder = EditRecorder(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(recorder)
        try VoiceCheck.expect(window.makeFirstResponder(recorder), "A text view must take the keyboard")
        for (key, code) in [("c", 8), ("x", 7), ("v", 9)] { _ = try press(key, code) }
        try VoiceCheck.expect(recorder.edits == ["copy", "cut", "paste"], "⌘C, ⌘X and ⌘V must reach the text, got \(recorder.edits)")
        recorder.removeFromSuperview()
        try VoiceCheck.expect(try press("w", 13) && app.settings == nil && !rig.inDock, "⌘W must close Settings and take its Dock icon away")

        let alert = NSAlert().window
        WindowFront.prepare(alert)
        try VoiceCheck.expect(alert.styleMask.contains(.nonactivatingPanel) && alert.collectionBehavior.contains(.fullScreenAuxiliary),
                              "The quit question must be able to take the keyboard while another app is active")
    }
}
