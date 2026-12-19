import AppKit

enum PickMode: String, CaseIterable {
    case window, region, screen

    var next: PickMode {
        switch self {
        case .window: .region
        case .region: .screen
        case .screen: .window
        }
    }

    var instruction: String {
        switch self {
        case .window: "Click a window to capture it"
        case .region: "Drag a region to capture it"
        case .screen: "Click a screen to capture it"
        }
    }
}

extension CaptureTarget {
    var corner: CGFloat { if case .window = self { 14 } else { 0 } }
}

struct Pick: Equatable {
    var target: CaptureTarget
    var frame: CGRect
    var mode: PickMode
    var label: String
}

struct RegionDrag {
    static let slop: CGFloat = 4

    let display: DisplayArea
    var square = false
    var moving = false
    private(set) var live = false
    private var anchor: CGPoint
    private var corner: CGPoint
    private var pointer: CGPoint

    init(at point: CGPoint, on display: DisplayArea) {
        self.display = display
        anchor = Self.whole(point)
        corner = anchor
        pointer = point
    }

    private static func whole(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x.rounded(), y: point.y.rounded()) }

    var rect: CGRect {
        var end = corner
        if square {
            let right = corner.x >= anchor.x
            let up = corner.y >= anchor.y
            let side = min(max(abs(corner.x - anchor.x), abs(corner.y - anchor.y)),
                           right ? display.frame.maxX - anchor.x : anchor.x - display.frame.minX,
                           up ? display.frame.maxY - anchor.y : anchor.y - display.frame.minY)
            end = CGPoint(x: anchor.x + (right ? side : -side), y: anchor.y + (up ? side : -side))
        }
        return CGRect(x: min(anchor.x, end.x), y: min(anchor.y, end.y), width: abs(anchor.x - end.x),
                      height: abs(anchor.y - end.y))
    }

    var isLargeEnough: Bool { live && rect.width >= Self.slop && rect.height >= Self.slop }

    mutating func drag(to point: CGPoint) {
        if !live, hypot(point.x - pointer.x, point.y - pointer.y) < Self.slop { return }
        live = true
        let bounds = display.frame
        if moving {
            let rect = rect
            let x = min(max((point.x - pointer.x).rounded(), bounds.minX - rect.minX), bounds.maxX - rect.maxX)
            let y = min(max((point.y - pointer.y).rounded(), bounds.minY - rect.minY), bounds.maxY - rect.maxY)
            anchor = CGPoint(x: anchor.x + x, y: anchor.y + y)
            corner = CGPoint(x: corner.x + x, y: corner.y + y)
        } else {
            let end = Self.whole(point)
            corner = CGPoint(x: min(max(end.x, bounds.minX), bounds.maxX), y: min(max(end.y, bounds.minY), bounds.maxY))
        }
        pointer = point
    }
}

@MainActor
final class SelectionOverlay {
    let panes: [SpotlightPane]
    private(set) var mode: PickMode
    private(set) var lit: Pick?
    private(set) var lastUsed = false
    private(set) var drag: RegionDrag?
    private(set) var pointer: CGPoint
    var windows: [WindowChoice]
    var picked: ((Pick) -> Void)?
    var changed: (() -> Void)?
    var dragging: ((Bool) -> Void)?
    var reachedDisplay: ((DisplayArea) -> Void)?
    private let present: (OverlayPanel, Bool) -> Void
    private let setCursor: (NSCursor) -> Void
    private var rested: CGPoint?
    private var pressed = false

    init(mode: PickMode, displays: [DisplayArea], windows: [WindowChoice], pointer: CGPoint, dims: Bool,
         present: @escaping (OverlayPanel, Bool) -> Void, setCursor: @escaping (NSCursor) -> Void = { $0.set() }) {
        self.mode = mode
        self.windows = windows
        self.pointer = pointer
        self.present = present
        self.setCursor = setCursor
        panes = displays.map { SpotlightPane($0, view: SelectionView(frame: .zero)) }
        for pane in panes {
            pane.panel.level = .popUpMenu
            pane.panel.acceptsMouseMovedEvents = true
            pane.panel.ignoresMouseEvents = false
            pane.panel.backgroundColor = NSColor.black.withAlphaComponent(0.02)
            pane.view.dress(.choosing(dims: dims), over: 0)
            guard let view = pane.view as? SelectionView else { continue }
            view.overlay = self
            view.origin = pane.display.frame.origin
        }
    }

    var isDragging: Bool { drag?.live == true }

    private var display: DisplayArea? {
        panes.first { $0.display.frame.contains(pointer) }?.display ?? panes.first?.display
    }

    func open(last: Pick?) {
        enter(mode, last: last)
        for pane in panes { present(pane.panel, false) }
        takeKeyboard()
        setCursor(.crosshair)
        for pane in panes { pane.view.fadeIn() }
    }

    func takeKeyboard() {
        guard let pane = panes.first(where: { $0.display.id == display?.id }), !pane.panel.isKeyWindow else { return }
        present(pane.panel, true)
    }

    func enter(_ mode: PickMode, last: Pick? = nil) {
        self.mode = mode
        for pane in panes { pane.view.setAccessibilityLabel(mode.instruction) }
        rested = last == nil ? nil : pointer
        light(last ?? underPointer, lastUsed: last != nil)
    }

    func refresh(_ windows: [WindowChoice]) {
        self.windows = windows
        rested = nil
        light(underPointer, lastUsed: false)
    }

    private var underPointer: Pick? {
        switch mode {
        case .window:
            guard let window = windows.first(where: { $0.frame.contains(pointer) }) else { return nil }
            return window.pick
        case .screen:
            return display?.pick
        case .region:
            return nil
        }
    }

    private func light(_ pick: Pick?, lastUsed: Bool) {
        guard pick != lit || lastUsed != self.lastUsed else {
            changed?()
            return
        }
        lit = pick
        self.lastUsed = lastUsed
        let home = pick.flatMap { CaptureGeometry.part(of: $0.frame, on: panes.map(\.display))?.display.id }
        for pane in panes {
            pane.light(pick?.frame, corner: pick?.target.corner ?? 0, slides: true)
            pane.view.name(pane.display.id == home ? pick?.label : nil, tail: lastUsed ? "Last used ↩" : "", slides: true)
        }
        changed?()
    }

    func moved(to point: CGPoint) {
        guard !pressed else { return }
        let before = display
        pointer = point
        if let display, display.id != before?.id { reachedDisplay?(display) }
        takeKeyboard()
        aim()
        if mode == .region { return }
        if let rested, hypot(point.x - rested.x, point.y - rested.y) < RegionDrag.slop { return }
        rested = nil
        let next = underPointer
        if next != lit || lastUsed { light(next, lastUsed: false) }
    }

    func aim() { setCursor(.crosshair) }

    func left() { if !pressed { setCursor(.arrow) } }

    func press(at point: CGPoint) {
        pressed = true
        pointer = point
        rested = nil
        if mode == .region {
            drag = panes.first { $0.display.frame.contains(point) }.map { RegionDrag(at: point, on: $0.display) }
        } else {
            follow()
        }
    }

    private func follow() {
        let next = underPointer
        if next != lit || lastUsed { light(next, lastUsed: false) }
    }

    func move(to point: CGPoint, square: Bool) {
        guard pressed else { return }
        pointer = point
        aim()
        guard mode == .region else {
            follow()
            return
        }
        let wasLive = isDragging
        drag?.square = square
        drag?.drag(to: point)
        guard isDragging else { return }
        showDrag()
        if !wasLive { dragging?(true) }
    }

    private func showDrag() {
        guard let drag else { return }
        let rect = drag.rect
        if lit != nil { light(nil, lastUsed: false) }
        for pane in panes {
            let here = pane.display.id == drag.display.id
            pane.view.light(here ? pane.local(rect) : nil, slides: false)
            pane.view.measure(here ? "\(Int(rect.width)) × \(Int(rect.height))" : nil, at: pane.local(pointer))
        }
    }

    func release(at point: CGPoint, square: Bool) {
        guard pressed else { return }
        move(to: point, square: square)
        pressed = false
        guard mode == .region else {
            if let lit { picked?(lit) }
            return
        }
        let finished = drag
        guard let finished, finished.isLargeEnough else {
            dropDrag()
            return
        }
        drag = nil
        for pane in panes { pane.view.measure(nil, at: .zero) }
        lit = Pick(target: .display(finished.display.id, region: finished.rect), frame: finished.rect, mode: .region,
                   label: "Region")
        dragging?(false)
        if let lit { picked?(lit) }
    }

    @discardableResult
    func dropDrag() -> Bool {
        let wasLive = isDragging
        pressed = false
        drag = nil
        guard wasLive else { return false }
        for pane in panes {
            pane.view.measure(nil, at: .zero)
            pane.view.light(nil, slides: false)
        }
        dragging?(false)
        return true
    }

    func holdToMove(_ held: Bool) { drag?.moving = held }

    func square(_ square: Bool) {
        guard isDragging, drag?.square != square else { return }
        drag?.square = square
        showDrag()
    }

    func close() {
        setCursor(.arrow)
        for pane in handOver() { pane.fadeAway() }
    }

    func handOver() -> [SpotlightPane] {
        pressed = false
        drag = nil
        picked = nil
        for pane in panes {
            (pane.view as? SelectionView)?.overlay = nil
            pane.panel.allowsKey = false
            pane.panel.invalidateCursorRects(for: pane.view)
            pane.view.measure(nil, at: .zero)
            pane.view.name(nil, slides: false)
        }
        return panes
    }
}

extension WindowChoice {
    var pick: Pick { Pick(target: .window(id, owner: owner), frame: frame, mode: .window, label: app) }
}

extension DisplayArea {
    var pick: Pick { Pick(target: .display(id, region: nil), frame: frame, mode: .screen, label: name) }
}

final class SelectionView: SpotlightView {
    weak var overlay: SelectionOverlay?
    var origin = CGPoint.zero

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { if overlay != nil { addCursorRect(bounds, cursor: .crosshair) } }

    override func updateTrackingAreas() {
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: Pointer.options, owner: self))
        super.updateTrackingAreas()
    }

    private func place(_ event: NSEvent) -> CGPoint {
        CGPoint(x: event.locationInWindow.x + origin.x, y: event.locationInWindow.y + origin.y)
    }

    override func mouseEntered(with event: NSEvent) { overlay?.moved(to: place(event)) }
    override func mouseMoved(with event: NSEvent) { overlay?.moved(to: place(event)) }
    override func cursorUpdate(with event: NSEvent) { overlay?.aim() }
    override func mouseExited(with event: NSEvent) { overlay?.left() }
    override func mouseDown(with event: NSEvent) { overlay?.press(at: place(event)) }

    override func mouseDragged(with event: NSEvent) {
        overlay?.move(to: place(event), square: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) {
        overlay?.release(at: place(event), square: event.modifierFlags.contains(.shift))
    }

    override func flagsChanged(with event: NSEvent) {
        overlay?.square(event.modifierFlags.contains(.shift))
        super.flagsChanged(with: event)
    }
}
