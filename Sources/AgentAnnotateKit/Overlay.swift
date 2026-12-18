import AppKit
import QuartzCore

final class InkView: NSView {
    struct TrailPoint {
        let point: CGPoint
        let time: ContinuousClock.Instant
        let stroke: Int
        let tool: InkTool
    }

    static let laserLife = Duration.seconds(2)
    static let eraserLife = Duration.milliseconds(450)

    var marks: [InkMark] = []
    var start: ((CGPoint) -> Void)?
    var move: ((CGPoint) -> Void)?
    var end: ((CGPoint) -> Void)?
    var clock: () -> ContinuousClock.Instant = { .now }
    private(set) var trail: [TrailPoint] = []
    private(set) var flashes = 0
    private var stroke = 0
    private var fade: Timer?
    private let flashLayer = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        flashLayer.backgroundColor = NSColor.white.cgColor
        flashLayer.opacity = 0
        layer?.addSublayer(flashLayer)
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit { fade?.invalidate() }

    override func layout() {
        super.layout()
        flashLayer.frame = bounds
    }

    static func life(_ tool: InkTool) -> Duration { tool == .laser ? laserLife : eraserLife }

    func beginTrail(_ point: CGPoint, tool: InkTool) {
        stroke += 1
        addTrail(point, tool: tool)
    }

    func addTrail(_ point: CGPoint, tool: InkTool) {
        trail.append(TrailPoint(point: point, time: clock(), stroke: stroke, tool: tool))
        needsDisplay = true
        guard fade == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.prune() }
        }
        RunLoop.main.add(timer, forMode: .common)
        fade = timer
    }

    func prune() {
        let now = clock()
        trail.removeAll { now - $0.time > Self.life($0.tool) }
        needsDisplay = true
        if trail.isEmpty {
            fade?.invalidate()
            fade = nil
        }
    }

    func flash() {
        flashes += 1
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.32
        pulse.toValue = 0
        pulse.duration = 0.28
        flashLayer.add(pulse, forKey: "shutter")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        InkDrawing.draw(marks, in: context)
        drawTrail(in: context)
    }

    private func drawTrail(in context: CGContext) {
        let now = clock()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for (previous, point) in zip(trail, trail.dropFirst()) where previous.stroke == point.stroke {
            let life = Self.life(point.tool)
            let left = max(0, 1 - (now - point.time) / life)
            guard left > 0 else { continue }
            if point.tool == .laser {
                context.setShadow(offset: .zero, blur: 10, color: InkDrawing.ink.copy(alpha: left))
                context.setStrokeColor(InkDrawing.ink.copy(alpha: left) ?? InkDrawing.ink)
                context.setLineWidth(5)
            } else {
                context.setShadow(offset: .zero, blur: 0, color: nil)
                context.setStrokeColor(CGColor(gray: 1, alpha: 0.45 * left))
                context.setLineWidth(14)
            }
            context.beginPath()
            context.move(to: previous.point)
            context.addLine(to: point.point)
            context.strokePath()
        }
        context.setShadow(offset: .zero, blur: 0, color: nil)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) { start?(convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { move?(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) { end?(convert(event.locationInWindow, from: nil)) }
}

@MainActor
final class DrawingOverlay {
    let panel: OverlayPanel
    let canvas: InkView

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
        session.shutter = { [weak canvas] in canvas?.flash() }
    }

    func update(_ session: CaptureSession) {
        let takes = session.capturesPointer || session.drawing || session.savingMark
        panel.ignoresMouseEvents = !takes
        panel.backgroundColor = takes ? NSColor.black.withAlphaComponent(0.02) : .clear
        if panel.frame != session.frame { panel.setFrame(session.frame, display: true) }
        canvas.marks = session.visibleMarks
        canvas.needsDisplay = true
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
