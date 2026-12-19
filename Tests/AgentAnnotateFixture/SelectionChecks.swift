@testable import AgentAnnotateKit
import AppKit

@MainActor
final class SelectionRig {
    static let left = DisplayArea(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), name: "Left", topInset: 24)
    static let right = DisplayArea(id: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), name: "Right", topInset: 24)
    static let notes = WindowChoice(id: 77, owner: 9, frame: CGRect(x: 1600, y: 200, width: 400, height: 300), app: "Notes")
    static let mail = WindowChoice(id: 78, owner: 10, frame: CGRect(x: 1700, y: 100, width: 900, height: 700), app: "Mail")
    static let wide = WindowChoice(id: 79, owner: 11, frame: CGRect(x: 1300, y: 820, width: 900, height: 400), app: "Wide")

    let overlay: SelectionOverlay
    private(set) var picks: [Pick] = []
    private(set) var presented: [(panel: OverlayPanel, key: Bool)] = []
    private(set) var cursors: [NSCursor] = []
    private(set) var drags: [Bool] = []

    init(_ mode: PickMode, pointer: CGPoint = CGPoint(x: 100, y: 100), last: Pick? = nil,
         windows: [WindowChoice] = [notes, mail, wide], open: Bool = true) {
        final class Log { weak var rig: SelectionRig? }
        let log = Log()
        overlay = SelectionOverlay(mode: mode, displays: [Self.left, Self.right], windows: windows, pointer: pointer, dims: true,
                                   present: { log.rig?.presented.append(($0, $1)) }, setCursor: { log.rig?.cursors.append($0) })
        log.rig = self
        overlay.changed = { _ = log }
        overlay.picked = { [weak self] in self?.picks.append($0) }
        overlay.dragging = { [weak self] in self?.drags.append($0) }
        if open { overlay.open(last: last) }
    }

    func view(_ display: DisplayArea) throws -> SelectionView {
        guard let view = overlay.panes.first(where: { $0.display == display })?.view as? SelectionView else {
            throw VoiceFailure(message: "Missing the overlay for \(display.name)")
        }
        return view
    }

    func send(_ type: NSEvent.EventType, _ point: CGPoint, on display: DisplayArea, _ flags: NSEvent.ModifierFlags = []) throws {
        let view = try view(display)
        let local = CGPoint(x: point.x - display.frame.minX, y: point.y - display.frame.minY)
        guard let event = NSEvent.mouseEvent(with: type, location: local, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
            throw VoiceFailure(message: "Could not make a mouse event")
        }
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        default: view.mouseMoved(with: event)
        }
    }

    func drag(_ points: [CGPoint], on display: DisplayArea = left) throws {
        guard let first = points.first, let last = points.last else { return }
        try send(.leftMouseDown, first, on: display)
        for point in points.dropFirst() { try send(.leftMouseDragged, point, on: display) }
        try send(.leftMouseUp, last, on: display)
    }
}

extension AnnotateApp {
    static func checkSelection() async throws {
        var failures: [String] = []
        for (name, check) in SelectionCheck.checks {
            do { try await check() } catch { failures.append("\(name): \(error.localizedDescription)") }
        }
        if !failures.isEmpty { throw VoiceFailure(message: failures.joined(separator: "\n")) }
        print("Window, region and screen selection, drag without redraws, last used, keys, the bar, closed windows, display changes, permission, remembered choices, global actions and the hand over to recording passed")
    }
}

@MainActor
enum SelectionCheck {
    static let checks: [(String, @MainActor () async throws -> Void)] = [
        ("window", window), ("window list", windowList), ("region", region), ("drag cost", dragCost), ("drag keys", dragKeys), ("escape", escape),
        ("screen", screen), ("last used", lastUsed), ("cursor and keyboard", cursorAndKeyboard), ("motion", motion),
        ("start", start), ("picker keys", pickerKeys), ("remembered", remembered), ("closed window", closedWindow),
        ("display change", displayChange), ("permission", permission), ("bar", bar), ("global actions", globalActions),
        ("hand over", handOver), ("double click", doubleClick), ("keyboard back", keyboardBack),
    ]

    static func expect(_ condition: Bool, _ message: String) throws { try VoiceCheck.expect(condition, message) }

    static func window() throws {
        let rig = SelectionRig(.window, pointer: CGPoint(x: 1750, y: 300))
        let right = try rig.view(SelectionRig.right)
        try expect(rig.overlay.lit == SelectionRig.notes.pick && right.hole == CGRect(x: 160, y: 200, width: 400, height: 300)
                   && right.label.name == "Notes" && right.label.layer.opacity == 1,
                   "The front window under the pointer must be lit with its name as soon as the overlay opens")
        try rig.send(.mouseMoved, CGPoint(x: 2100, y: 300), on: SelectionRig.right)
        try expect(rig.overlay.lit == SelectionRig.mail.pick && right.label.name == "Mail" && right.cover.opacity == 0,
                   "Moving off the front window must light the one behind it")
        try rig.send(.mouseMoved, CGPoint(x: 2000, y: 850), on: SelectionRig.right)
        let left = try rig.view(SelectionRig.left)
        try expect(rig.overlay.lit == SelectionRig.wide.pick && left.hole?.minX == 1300 && right.hole?.minX == -140
                   && left.label.layer.opacity == 0 && right.label.layer.opacity == 1,
                   "A window across two displays must be lit on both and named once")
        try expect(right.corner == SelectionRig.wide.pick.target.corner && right.corner > 0 && right.corners.allSatisfy { $0.opacity == 1 },
                   "The hole must follow a window's round corners")
        let covered = right.sides.map(\.frame).reduce(0) { $0 + $1.width * $1.height }
        try expect(covered == 1920 * 1080 - 760 * 260 && right.ring.frame.minX < 0,
                   "The dim must cover all but the visible part of a window that hangs off the display")
        try rig.send(.mouseMoved, CGPoint(x: 100, y: 100), on: SelectionRig.left)
        try expect(rig.overlay.lit == nil && left.cover.opacity == 1 && right.cover.opacity == 1, "The desktop must light nothing")
        try rig.drag([CGPoint(x: 100, y: 100)])
        try expect(rig.picks.isEmpty, "A click on the desktop must select nothing")
        try rig.drag([CGPoint(x: 1620, y: 220), CGPoint(x: 1660, y: 260)], on: SelectionRig.right)
        try expect(rig.picks == [SelectionRig.notes.pick] && rig.drags.isEmpty,
                   "A click that slips a few points must still pick the window, once, and never a region")
    }

    static func windowList() throws {
        func choice(_ changes: [CFString: Any]) -> WindowChoice? {
            var entry: [String: Any] = [
                kCGWindowNumber as String: 12, kCGWindowOwnerPID as String: 4242, kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0, kCGWindowSharingState as String: 1, kCGWindowOwnerName as String: "Notes",
                kCGWindowBounds as String: ["X": 10, "Y": 20, "Width": 300, "Height": 200],
            ]
            for (key, value) in changes { entry[key as String] = value }
            return WindowChoice(entry)
        }
        let found = try JourneyCheck.unwrap(choice([:]))
        let top = try JourneyCheck.unwrap(DisplayArea.available.first { $0.id == CGMainDisplayID() }).frame.maxY
        try expect(found.app == "Notes" && found.frame == CGRect(x: 10, y: top - 220, width: 300, height: 200),
                   "A listed window must keep its place in AppKit coordinates, got \(found.frame)")
        let hidden: [[CFString: Any]] = [[kCGWindowLayer: 25], [kCGWindowAlpha: 0.0], [kCGWindowSharingState: 0],
                                         [kCGWindowBounds: ["X": 0, "Y": 0, "Width": 0, "Height": 10]]]
        try expect(hidden.allSatisfy { choice($0) == nil }, "Menus, invisible, unshareable and empty windows must not be offered")
    }

    static func region() throws {
        let rig = SelectionRig(.region)
        try expect(rig.overlay.lit == nil, "Region must start with nothing lit")
        try rig.drag([CGPoint(x: 1300, y: 500), CGPoint(x: 1700, y: 300)])
        try expect(rig.picks.last?.target == .display(1, region: CGRect(x: 1300, y: 300, width: 140, height: 200)),
                   "A drag across a display edge must stop at the display it started on")
        let count = rig.picks.count
        try rig.drag([CGPoint(x: 100, y: 100)])
        try rig.drag([CGPoint(x: 100, y: 100), CGPoint(x: 103, y: 101)])
        try rig.drag([CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 101)])
        try expect(rig.picks.count == count && rig.overlay.lit == nil, "A click, a jitter under 4 points and a line must select nothing")
        try rig.drag([CGPoint(x: 100, y: 100), CGPoint(x: 105, y: 105)])
        let tiny = CGRect(x: 100, y: 100, width: 5, height: 5)
        try expect(rig.picks.last?.target == .display(1, region: tiny), "Releasing a short drag must select a small region")
        try expect(try rig.view(SelectionRig.left).corner == 0, "A region must keep its square corners")
        for scale: CGFloat in [1, 2] {
            let geometry = try CaptureGeometry.display(frame: SelectionRig.left.frame, region: tiny, scale: scale)
            try expect(geometry.width == 5 * Int(scale) && geometry.height == 5 * Int(scale) && geometry.frame == tiny,
                       "A five-point region at \(scale)x must capture \(5 * Int(scale)) px square")
        }
        try rig.drag([CGPoint(x: 100.5, y: 100.5), CGPoint(x: 200.25, y: 180.75)])
        try expect(rig.picks.last?.frame == CGRect(x: 101, y: 101, width: 99, height: 80), "A region must sit on whole points")
    }

    static func dragCost() async throws {
        let rig = SelectionRig(.region)
        let left = try rig.view(SelectionRig.left)
        let panel = rig.overlay.panes[0].panel
        panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await VoiceCheck.waitUntil("the overlay settles before the drag", seconds: 3) {
            !left.needsDisplay && left.layer?.needsDisplay() == false
        }
        try expect(left.wantsUpdateLayer && left.layerContentsRedrawPolicy == .never, "AppKit must have no reason to redraw a display")
        try rig.send(.leftMouseDown, CGPoint(x: 100, y: 100), on: SelectionRig.left)
        for step in 1...200 {
            let point = CGPoint(x: 100 + step * 5, y: 100 + step * 3)
            try rig.send(.leftMouseDragged, point, on: SelectionRig.left)
            try expect(!left.needsDisplay && left.layer?.needsDisplay() == false && left.layer?.contents == nil,
                       "Step \(step) of a drag must not redraw the display")
            try expect(left.cover.frame == CGRect(x: 100, y: 100, width: step * 5, height: step * 3)
                       && left.size.name == "\(step * 5) × \(step * 3)",
                       "The hole and the size must follow the pointer on every event")
        }
        try expect(left.cover.animation(forKey: "position") == nil && left.cover.animation(forKey: "bounds") == nil,
                   "The hole must not trail behind the pointer")
        try expect(left.size.layer.frame.minX > 1100 && left.size.layer.opacity == 1, "The size must sit beside the pointer")
        try rig.send(.leftMouseDragged, CGPoint(x: 1439, y: 2), on: SelectionRig.left)
        try expect(left.bounds.contains(left.size.layer.frame), "The size must stay on the display, got \(left.size.layer.frame)")
    }

    static func dragKeys() throws {
        let rig = SelectionRig(.region)
        try rig.send(.leftMouseDown, CGPoint(x: 100, y: 100), on: SelectionRig.left)
        try rig.send(.leftMouseDragged, CGPoint(x: 300, y: 200), on: SelectionRig.left)
        rig.overlay.holdToMove(true)
        try rig.send(.leftMouseDragged, CGPoint(x: 350, y: 260), on: SelectionRig.left)
        try expect(rig.overlay.drag?.rect == CGRect(x: 150, y: 160, width: 200, height: 100), "Space must move the region")
        try rig.send(.leftMouseDragged, CGPoint(x: -500, y: 260), on: SelectionRig.left)
        try expect(rig.overlay.drag?.rect == CGRect(x: 0, y: 160, width: 200, height: 100), "A moved region must stay on its display")
        rig.overlay.holdToMove(false)
        try rig.send(.leftMouseDragged, CGPoint(x: 120, y: 400), on: SelectionRig.left, .shift)
        try expect(rig.overlay.drag?.rect == CGRect(x: 0, y: 160, width: 240, height: 240), "Shift must make the region square")
        rig.overlay.square(false)
        try expect(rig.overlay.drag?.rect == CGRect(x: 0, y: 160, width: 120, height: 240),
                   "Letting Shift go must free the region without a mouse move")
        try rig.send(.leftMouseDragged, CGPoint(x: 900, y: 890), on: SelectionRig.left, .shift)
        try expect(rig.overlay.drag?.rect == CGRect(x: 0, y: 160, width: 740, height: 740), "A square must stay on its display")
    }

    static func escape() throws {
        let rig = SelectionRig(.region)
        let left = try rig.view(SelectionRig.left)
        try rig.send(.leftMouseDown, CGPoint(x: 100, y: 100), on: SelectionRig.left)
        try rig.send(.leftMouseDragged, CGPoint(x: 300, y: 200), on: SelectionRig.left)
        try expect(rig.overlay.dropDrag() && left.cover.opacity == 1 && left.size.layer.opacity == 0, "Esc must drop the drag")
        try rig.send(.leftMouseDragged, CGPoint(x: 400, y: 300), on: SelectionRig.left)
        try rig.send(.leftMouseUp, CGPoint(x: 400, y: 300), on: SelectionRig.left)
        try expect(rig.picks.isEmpty && left.hole == nil && rig.drags == [true, false], "A dropped drag must not start when the button comes up")
        try expect(!rig.overlay.dropDrag(), "Esc without a drag must be left for closing")
    }

    static func screen() throws {
        let rig = SelectionRig(.screen)
        let left = try rig.view(SelectionRig.left)
        let right = try rig.view(SelectionRig.right)
        try expect(rig.overlay.lit == SelectionRig.left.pick && left.cover.opacity == 0 && right.cover.opacity == 1
                   && left.ring.frame == left.bounds, "The display under the pointer must be lit, with its ring on the display")
        try expect(left.label.layer.frame.maxY <= 900 - 24, "The display's name must stay below the menu bar")
        try rig.send(.mouseMoved, CGPoint(x: 1500, y: 500), on: SelectionRig.right)
        try expect(rig.overlay.lit == SelectionRig.right.pick && left.cover.opacity == 1, "The light must follow the pointer")
        try rig.drag([CGPoint(x: 1500, y: 500)], on: SelectionRig.right)
        try expect(rig.picks == [SelectionRig.right.pick], "A click must pick the display")
    }

    static func lastUsed() throws {
        let region = CGRect(x: 200, y: 200, width: 300, height: 200)
        let last = Pick(target: .display(1, region: region), frame: region, mode: .region, label: "Region")
        let rig = SelectionRig(.region, last: last)
        let left = try rig.view(SelectionRig.left)
        try expect(rig.overlay.lit == last && rig.overlay.lastUsed && left.label.tail == "Last used ↩" && left.hole == region,
                   "The last target must be lit and marked Last used")
        try rig.send(.mouseMoved, CGPoint(x: 102, y: 101), on: SelectionRig.left)
        try rig.send(.mouseMoved, CGPoint(x: 1600, y: 700), on: SelectionRig.right)
        try rig.drag([CGPoint(x: 900, y: 600)])
        try expect(rig.overlay.lit == last && rig.overlay.lastUsed && left.hole == region && rig.picks.isEmpty,
                   "The last region must stay while the pointer moves or clicks, not flash and vanish")
        try rig.drag([CGPoint(x: 600, y: 500), CGPoint(x: 700, y: 600)])
        try expect(rig.picks.map(\.frame) == [CGRect(x: 600, y: 500, width: 100, height: 100)] && left.label.layer.opacity == 0,
                   "A drag must replace the last region")
        let windows = SelectionRig(.window, last: SelectionRig.notes.pick)
        try windows.send(.mouseMoved, CGPoint(x: 2100, y: 300), on: SelectionRig.right)
        try expect(windows.overlay.lit == SelectionRig.mail.pick && !windows.overlay.lastUsed,
                   "Moving the pointer must light the window under it")
    }

    static func cursorAndKeyboard() throws {
        let rig = SelectionRig(.window, pointer: CGPoint(x: 1700, y: 300))
        try expect(rig.cursors.first == .crosshair, "The crosshair must be there when the overlay opens")
        let first = rig.presented.filter(\.key).map(\.panel)
        try expect(first.count == 1 && first[0] === rig.overlay.panes[1].panel && first[0].canBecomeKey
                   && rig.presented.count == 3, "Every display must get a panel, and the one under the pointer the keyboard")
        try rig.send(.mouseMoved, CGPoint(x: 100, y: 300), on: SelectionRig.left)
        try expect(rig.presented.last?.key == true && rig.presented.last?.panel === rig.overlay.panes[0].panel,
                   "The keyboard must follow the pointer to the other display")
        for pane in rig.overlay.panes {
            let view = pane.view
            view.updateTrackingAreas()
            let options = view.trackingAreas.first?.options ?? []
            try expect(options.isSuperset(of: [.activeAlways, .mouseMoved, .mouseEnteredAndExited]) && view.acceptsFirstMouse(for: nil)
                       && !pane.panel.ignoresMouseEvents && pane.panel.frame == pane.display.frame,
                       "Each display must take the pointer while another app is active")
        }
        let view = try rig.view(SelectionRig.left)
        guard let event = NSEvent.enterExitEvent(with: .cursorUpdate, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                 context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else {
            throw VoiceFailure(message: "Could not make a cursor event")
        }
        rig.overlay.left()
        view.cursorUpdate(with: event)
        try expect(rig.cursors.last == .crosshair, "macOS asking for the cursor must get the crosshair, not the arrow")
        rig.overlay.left()
        try rig.send(.leftMouseDown, CGPoint(x: 100, y: 300), on: SelectionRig.left)
        try rig.send(.leftMouseDragged, CGPoint(x: 140, y: 340), on: SelectionRig.left)
        try expect(rig.cursors.last == .crosshair, "A drag must keep the crosshair")
        rig.overlay.close()
        try expect(rig.cursors.last == .arrow, "Closing must give the arrow back")
        try inkCursor(event)
    }

    private static func inkCursor(_ event: NSEvent) throws {
        let panel = OverlayPanel(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let ink = InkView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        var cursors: [NSCursor] = []
        ink.setCursor = { cursors.append($0) }
        var held = false
        ink.mouseHeld = { held }
        panel.contentView = ink
        panel.ignoresMouseEvents = true
        ink.cursorUpdate(with: event)
        try expect(cursors.isEmpty, "With no tool the app underneath must own the cursor")
        panel.ignoresMouseEvents = false
        ink.cursorUpdate(with: event)
        ink.mouseMoved(with: event)
        held = true
        ink.mouseExited(with: event)
        try expect(cursors == [.crosshair, .crosshair], "A stroke that leaves the display must keep the crosshair")
        held = false
        ink.mouseExited(with: event)
        try expect(cursors == [.crosshair, .crosshair, .arrow], "A drawing tool must hold the crosshair until the pointer leaves")
        ink.updateTrackingAreas()
        try expect(ink.trackingAreas.first?.options.contains([.activeAlways, .cursorUpdate, .mouseMoved]) == true,
                   "The drawing layer must hear the pointer while another app is active")
    }

    static func motion() throws {
        let host = SpotlightPane(SelectionRig.left, view: SpotlightView(frame: .zero))
        let view = host.view
        view.light(CGRect(x: 100, y: 100, width: 200, height: 200), slides: true)
        var durations: [Double] = []
        func slide(to x: CGFloat) -> CGFloat {
            view.light(CGRect(x: x, y: 100, width: 200, height: 200), slides: true)
            return view.cover.frame.minX
        }
        let reduced = Motion.reduced
        defer { Motion.reduced = reduced }
        for (value, expected) in [(false, Motion.slide), (true, 0)] {
            Motion.reduced = { value }
            let before = view.slides
            try expect(slide(to: value ? 300 : 500) == (value ? 300 : 500), "The hole must land on the window at once for clicks")
            durations.append(view.slides > before ? Motion.slide : 0)
            try expect(durations.last == expected, "Reduce Motion must turn the slide into a jump")
        }
        try expect((0.12...0.25).contains(Motion.shade) && (0.12...0.25).contains(Motion.slide)
                   && (0.12...0.25).contains(Motion.bar), "Motion must stay short")
        view.fadeIn()
        try expect((view.stage.animation(forKey: "opening") as? CABasicAnimation)?.fromValue as? Int == 0 && view.stage.opacity == 1,
                   "Opening must fade in")
    }

    static func app(_ rig: VoiceRig, mode: PickMode) -> AnnotateApp {
        rig.defaults.set(mode.rawValue, forKey: AnnotateApp.modeDefaultsKey)
        let app = rig.app(voice: false)
        app.openPicker()
        return app
    }

    static func real() throws -> DisplayArea { try JourneyCheck.unwrap(DisplayArea.available.first) }

    static func box(_ display: DisplayArea) -> CGRect {
        CGRect(x: display.frame.minX + 200, y: display.frame.minY + 200, width: 300, height: 200)
    }

    static func sweep(_ app: AnnotateApp, _ rect: CGRect, release: Bool = true) throws {
        let selection = try JourneyCheck.unwrap(app.selection)
        selection.press(at: rect.origin)
        selection.move(to: CGPoint(x: rect.maxX, y: rect.maxY), square: false)
        if release { selection.release(at: CGPoint(x: rect.maxX, y: rect.maxY), square: false) }
    }

    static func start() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let display = try real()
        let region = app(rig, mode: .region)
        try sweep(region, box(display))
        try expect(region.session?.target == .display(display.id, region: box(display)) && region.session?.frame == box(display)
                   && region.session?.phase == .recording && region.picker == nil, "Releasing a drag must start the capture at once")
        region.teardown()

        let window = WindowChoice(id: 4_000_000_001, owner: 4242, frame: display.frame, app: "Notes", bundle: "com.example.notes")
        rig.windows = [window]
        let picked = app(rig, mode: .window)
        let center = CGPoint(x: display.frame.midX, y: display.frame.midY)
        picked.selection?.moved(to: center)
        picked.selection?.press(at: center)
        picked.selection?.release(at: center, square: false)
        try expect(picked.session?.target == .window(window.id, owner: 4242), "One click must start the capture of a window")
        picked.teardown()

        let again = app(rig, mode: .window)
        try expect(again.selection?.lit == window.pick && again.selection?.lastUsed == true, "The last window must come back lit")
        try expect(again.key(try VoiceCheck.enter()) && again.session?.target == .window(window.id, owner: 4242),
                   "Return must start the last target")
        again.teardown()
        rig.windows = [WindowChoice(id: 4_000_000_002, owner: 4243, frame: box(display), app: "Notes", bundle: "com.example.notes"),
                       WindowChoice(id: window.id, owner: 9, frame: box(display), app: "Mail", bundle: "com.example.mail")]
        let moved = app(rig, mode: .window)
        try expect(moved.selection?.lit?.target == .window(4_000_000_002, owner: 4243),
                   "A reused window number must not stand in for the last app's window")
        moved.teardown()

        let screen = app(rig, mode: .screen)
        try expect(screen.key(try VoiceCheck.enter()) && screen.session != nil, "Return must start the lit screen")
        screen.teardown()
    }

    static func pickerKeys() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let display = try real()
        let app = app(rig, mode: .region)
        let selection = try JourneyCheck.unwrap(app.selection)
        app.openPicker()
        try expect(app.selection === selection, "A second shortcut while the picker is open must be ignored")
        try expect(app.key(try VoiceCheck.enter()) && app.session == nil, "Return with nothing lit must not start")
        let space = try VoiceCheck.key(49, " ")
        let tab = try VoiceCheck.key(48, "\t")
        for (event, mode) in [(space, PickMode.screen), (tab, .window), (space, .region)] {
            try expect(app.key(event) && app.pickMode == mode && selection.mode == mode, "Space and Tab must step to \(mode.rawValue)")
        }
        try expect(app.picker?.region.selected == true && app.picker?.window.selected == false, "The bar must show the mode")
        try sweep(app, box(display), release: false)
        try expect(app.key(space) && selection.drag?.moving == true && app.pickMode == .region, "Space during a drag must move the region")
        let up = try JourneyCheck.unwrap(NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
                                                          windowNumber: 0, context: nil, characters: " ",
                                                          charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        try expect(app.keyUp(up) && selection.drag?.moving == false, "Letting Space go must resize again")
        _ = app.key(tab)
        try expect(app.pickMode == .region, "Tab during a drag must change nothing")
        try expect(app.key(try VoiceCheck.escape()) && app.picker != nil && !selection.isDragging, "Esc must drop the drag first")
        try expect(app.key(try VoiceCheck.escape()) && app.picker == nil && app.selection == nil && !app.opening, "Esc must then close")
        var custom = Shortcuts()
        custom.set(KeyCombo(code: 40, key: "K"), for: .copy)
        custom.set(nil, for: .disarm)
        app.setShortcuts(custom)
        app.openPicker()
        try expect(app.key(try VoiceCheck.escape()) && app.picker == nil, "Changed shortcuts must leave the picker's own keys alone")
    }

    static func remembered() throws {
        let rig = try VoiceRig()
        defer { rig.finish() }
        let first = app(rig, mode: .window)
        first.select(.region)
        first.setVideo(true)
        first.setVoice(true)
        first.teardown()
        let next = AnnotateApp(pasteboard: { rig.pasteboard }, presentDock: { _, _ in }, environment: first.environment)
        next.openPicker()
        try expect(next.selection?.mode == .region && next.picker?.region.selected == true && next.picker?.video.selected == true
                   && next.picker?.voice.selected == true && next.wantsVideo && next.wantsVoice,
                   "The mode, Video and Voice must survive a relaunch")
        next.setVideo(false)
        next.setVoice(false)
        next.teardown()
        let last = AnnotateApp(pasteboard: { rig.pasteboard }, presentDock: { _, _ in }, environment: first.environment)
        try expect(!last.wantsVideo && !last.wantsVoice && last.pickMode == .region, "Turning them off must survive a relaunch too")
    }

    static func closedWindow() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let display = try real()
        rig.windows = [WindowChoice(id: 5, owner: 4242, frame: display.frame, app: "Notes"),
                       WindowChoice(id: 6, owner: 4243, frame: display.frame, app: "Mail")]
        let app = app(rig, mode: .window)
        let center = CGPoint(x: display.frame.midX, y: display.frame.midY)
        app.selection?.moved(to: center)
        rig.windows.removeFirst()
        app.selection?.press(at: center)
        app.selection?.release(at: center, square: false)
        try expect(app.session == nil && app.picker?.noticeText == "Notes closed. Choose another window."
                   && app.selection?.lit?.label == "Mail", "A window that closed under the pointer must say so and light the next one")
        app.selection?.press(at: center)
        app.selection?.release(at: center, square: false)
        try expect(app.session?.target == .window(6, owner: 4243), "The next click must start")
        app.teardown()
    }

    static func displayChange() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = app(rig, mode: .region)
        let before = try JourneyCheck.unwrap(app.selection)
        try sweep(app, box(try real()), release: false)
        app.screensChanged()
        try expect(app.selection !== before && app.selection?.isDragging == false && app.selection?.mode == .region
                   && app.selection?.panes.map(\.panel.frame) == DisplayArea.available.map(\.frame) && !app.dock.ignoresMouseEvents,
                   "A display change must drop the drag, cover the new layout and bring the bar back")
        before.release(at: .zero, square: false)
        try expect(app.session == nil && app.key(try VoiceCheck.enter()) && app.session == nil,
                   "The region of the old layout must not start")
        app.teardown()
    }

    static func permission() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        rig.screenAccess = false
        let display = try real()
        let app = app(rig, mode: .region)
        try sweep(app, box(display))
        try expect(rig.screenRequests == 1 && app.picker == nil && app.selection == nil && !app.dock.isVisible
                   && app.dock.attachedSheet == nil && app.session == nil,
                   "The first permission request must leave only the macOS prompt")
        rig.screenAccess = true
        app.openPicker()
        try expect(app.selection?.lit?.frame == box(display) && app.selection?.lastUsed == true,
                   "The picker must come back with the same region")
        app.teardown()
    }

    static func bar() async throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = app(rig, mode: .region)
        let titles = VoiceCheck.subviews(of: try JourneyCheck.unwrap(app.picker?.view)).compactMap { $0 as? DockButton }
            .filter { !$0.isHidden }.map(\.label)
        try expect(titles == ["Window", "Region", "Screen", "Screenshots", "Video", "Cancel"],
                   "The bar must hold only the modes, Screenshots, Video and Cancel without a voice key, got \(titles)")
        try sweep(app, box(try real()), release: false)
        try expect(app.dock.ignoresMouseEvents, "The bar must let the drag through")
        try await VoiceCheck.waitUntil("the bar fades out") { app.dock.alphaValue == 0 }
        _ = app.key(try VoiceCheck.escape())
        try expect(!app.dock.ignoresMouseEvents, "The bar must take clicks again after the drag")
        try await VoiceCheck.waitUntil("the bar fades back in") { app.dock.alphaValue == 1 }
        let other = DisplayArea(id: 99, frame: CGRect(x: 5000, y: 0, width: 1000, height: 800))
        app.moveBar(to: other)
        try expect(app.dock.frame.midX == 5500 && app.dock.frame.minY == 26, "The bar must sit on the display with the pointer")
        try sweep(app, box(try real()))
        try expect(app.session != nil && app.dock.alphaValue == 1 && !app.dock.ignoresMouseEvents,
                   "The recording toolbar must be visible as soon as a drag starts the capture")
        app.teardown()
    }

    static func globalActions() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        var shortcuts = Shortcuts()
        for (index, command) in Command.everywhere.enumerated() {
            shortcuts.set(KeyCombo(code: UInt16(18 + index), key: "\(index + 1)", option: true, control: true), for: command)
        }
        rig.defaults.set(PickMode.screen.rawValue, forKey: AnnotateApp.modeDefaultsKey)
        let app = rig.app(voice: false)
        app.setShortcuts(shortcuts)
        rig.hotKeys.press(.selectWindow)
        try expect(app.selection?.mode == .window, "Select a window must open the overlay in Window")
        let overlay = app.selection
        rig.hotKeys.press(.selectRegion)
        try expect(app.selection === overlay && overlay?.mode == .region, "Select a region must switch an open overlay")
        rig.hotKeys.press(.open)
        try expect(app.selection === overlay && overlay?.mode == .region, "The picker shortcut must leave an open overlay alone")
        app.teardown()
        rig.hotKeys.press(.open)
        try expect(app.selection?.mode == .region, "The picker shortcut must open the last mode")
        app.teardown()
        rig.hotKeys.press(.captureScreen)
        let session = try JourneyCheck.unwrap(app.session)
        guard case .display(_, region: nil) = session.target else { throw VoiceFailure(message: "Capture the screen must start a display") }
        try expect(session.phase == .recording && app.pickMode == .region && app.picker == nil,
                   "Capture the screen must start at once and keep the picker's mode")
        for command in Command.everywhere { rig.hotKeys.press(command) }
        try expect(app.session === session && session.phase == .recording && app.picker == nil && app.selection == nil,
                   "While a capture runs the global shortcuts must do nothing")
        app.teardown()
        rig.screenAccess = false
        rig.hotKeys.press(.captureScreen)
        try expect(app.session == nil && rig.screenRequests == 1 && !app.opening, "Without access Capture the screen must ask macOS once")
    }

    static func doubleClick() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let display = try real()
        rig.targetFrame = { _ in display.frame }
        let app = app(rig, mode: .screen)
        let center = CGPoint(x: display.frame.midX, y: display.frame.midY)
        app.selection?.press(at: center)
        app.selection?.release(at: center, square: false)
        let session = try JourneyCheck.unwrap(app.session)
        let canvas = try JourneyCheck.unwrap(app.overlay?.canvas)
        let local = CGPoint(x: center.x - display.frame.minX, y: center.y - display.frame.minY)
        canvas.start?(local)
        try expect(!session.drawing, "The second half of a double-click must not leave a mark")
        app.startingClick?.time -= .seconds(NSEvent.doubleClickInterval)
        canvas.start?(local)
        try expect(session.drawing, "A later press on the same spot must draw")
        session.releasePointer()
        app.startingClick?.time = .now
        canvas.start?(CGPoint(x: local.x + 40, y: local.y))
        try expect(session.drawing, "A quick press elsewhere must draw at once")
        app.teardown()
    }

    static func keyboardBack() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = app(rig, mode: .window)
        let panes = try JourneyCheck.unwrap(app.selection).panes
        try expect(panes.allSatisfy { $0.panel.canBecomeKey }, "The overlay must be able to take the keyboard")
        _ = app.key(try VoiceCheck.escape())
        try expect(panes.allSatisfy { !$0.panel.canBecomeKey }, "A fading overlay must not keep the keyboard from the app underneath")
    }

    static func handOver() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = app(rig, mode: .region)
        let panes = try JourneyCheck.unwrap(app.selection).panes
        let display = try real()
        try sweep(app, box(display))
        let dim = try JourneyCheck.unwrap(app.dim)
        try expect(dim.panes.map { ObjectIdentifier($0.panel) } == panes.map { ObjectIdentifier($0.panel) },
                   "Recording must keep the overlay's own panels, so nothing flashes")
        let pane = try JourneyCheck.unwrap(panes.first { $0.display.id == display.id })
        try expect(pane.view.hole == CGRect(x: 200, y: 200, width: 300, height: 200) && pane.view.cover.opacity == 0
                   && pane.view.look == DimPanel.look(.armed, dims: true) && pane.view.size.layer.opacity == 0,
                   "The hole must stay where it was released and take the recording look")
        try expect(panes.allSatisfy { $0.panel.ignoresMouseEvents && !$0.panel.canBecomeKey && $0.panel.level == DimPanel.level },
                   "The recording dim must let the pointer through")
        let count = app.session?.marks.count
        pane.view.mouseDown(with: try JourneyCheck.unwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)))
        try expect(app.session?.marks.count == count && app.selection == nil, "The old overlay must be deaf after the start")
        app.teardown()
    }
}
