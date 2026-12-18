import AppKit

@MainActor
final class DrawingOverlay {
    let panel: OverlayPanel
    let canvas: InkView
    let effects = InkEffects()

    init(session: CaptureSession, validateStart: @escaping () -> Bool) {
        panel = OverlayPanel(frame: session.frame)
        panel.allowsKey = false
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        let canvas = InkView(frame: CGRect(origin: .zero, size: session.frame.size))
        self.canvas = canvas
        canvas.autoresizingMask = [.width, .height]
        canvas.start = { [weak session, weak canvas] point in
            guard let session, validateStart() else { return }
            session.begin(at: point)
            if let tool = session.tool, !tool.leavesMark, session.drawing { canvas?.beginTrail(point, tool: tool) }
        }
        canvas.move = { [weak session, weak canvas] point in
            guard let session else { return }
            session.drag(to: point)
            if let tool = session.tool, !tool.leavesMark, session.drawing { canvas?.addTrail(point, tool: tool) }
        }
        canvas.end = { [weak session] point in session?.end(at: point) }
        panel.contentView = canvas
        session.drew = { [weak self, weak session] in
            guard let self, let session else { return }
            draw(session)
        }
        session.shutter = { [weak self] in
            guard let self else { return }
            effects.flash(over: panel)
        }
    }

    var recordsVideo: Bool { panel.sharingType != .none }

    func update(_ session: CaptureSession) {
        let takes = session.capturesPointer || session.drawing || session.savingMark
        if panel.ignoresMouseEvents == takes {
            panel.ignoresMouseEvents = !takes
            panel.backgroundColor = takes ? NSColor.black.withAlphaComponent(0.02) : .clear
        }
        let moved = panel.frame != session.frame
        if moved { panel.setFrame(session.frame, display: true) }
        let gone = draw(session)
        if !moved, session.phase != .review { effects.fadeAway(gone, over: panel) }
    }

    @discardableResult
    private func draw(_ session: CaptureSession) -> InkView.Leaving {
        canvas.show(session.settledMarks, live: session.liveMark, fades: !recordsVideo)
    }

    func hide() {
        if panel.isVisible { effects.fadeAway(canvas.show([]), over: panel) }
        panel.orderOut(nil)
    }
}

final class DimView: NSView {
    var hole: CGRect? { didSet { needsDisplay = true } }
    var dim: CGFloat = 0 { didSet { needsDisplay = true } }
    var ring: NSColor? { didSet { needsDisplay = true } }
    var ringWidth: CGFloat = 1 { didSet { needsDisplay = true } }
    var origin = CGPoint.zero

    override func draw(_ dirtyRect: NSRect) {
        let local = hole.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
        if dim > 0 {
            let path = NSBezierPath(rect: bounds)
            if let local {
                path.appendRect(local)
                path.windingRule = .evenOdd
            }
            NSColor.black.withAlphaComponent(dim).setFill()
            path.fill()
        }
        if let local, let ring {
            let edge = NSBezierPath(rect: local.insetBy(dx: -ringWidth / 2, dy: -ringWidth / 2))
            edge.lineWidth = ringWidth
            ring.setStroke()
            edge.stroke()
        }
    }
}

@MainActor
final class DimPanel {
    enum Look { case armed, idle, paused }

    let panel: OverlayPanel
    let view = DimView()

    init() {
        let displays = DisplayArea.available.reduce(CGRect.null) { $0.union($1.frame) }
        let frame = displays.isNull ? .zero : displays
        panel = OverlayPanel(frame: frame)
        panel.allowsKey = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        view.frame = CGRect(origin: .zero, size: frame.size)
        view.origin = frame.origin
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
    }

    static func dim(_ look: Look, enabled: Bool) -> CGFloat {
        guard enabled else { return 0 }
        return look == .paused ? 0.15 : 0.3
    }

    func show(around target: CGRect, look: Look, dims: Bool) {
        view.hole = target
        view.dim = Self.dim(look, enabled: dims)
        switch look {
        case .armed:
            view.ring = Theme.accent
            view.ringWidth = 2
        case .idle:
            view.ring = NSColor.white.withAlphaComponent(0.55)
            view.ringWidth = 1
        case .paused:
            view.ring = NSColor.white.withAlphaComponent(0.35)
            view.ringWidth = 1
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() { panel.orderOut(nil) }
}
