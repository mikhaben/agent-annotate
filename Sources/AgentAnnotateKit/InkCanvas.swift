import AppKit
import CoreVideo
import IOSurface
import QuartzCore

@MainActor
final class InkGroup {
    let layer = CALayer()
    private(set) var marks: [InkMark]
    private let scale: CGFloat
    private let covers: Bool

    init(_ marks: [InkMark], scale: CGFloat, covers: Bool = false) {
        self.marks = marks
        self.scale = scale
        self.covers = covers
        build()
    }

    func redraw(_ marks: [InkMark]) {
        self.marks = marks
        if marks.count == 1, let mark = marks.first, let only = layer.sublayers?.first as? CAShapeLayer,
           layer.sublayers?.count == 1, let shape = InkDrawing.shape(mark) {
            Motion.still { set(shape, in: only) }
        } else {
            build()
        }
    }

    private var color: CGColor { covers ? InkDrawing.doomedInk : InkDrawing.ink }

    private func set(_ shape: (path: CGPath, filled: Bool), in layer: CAShapeLayer) {
        layer.path = shape.path
        layer.fillColor = shape.filled ? color : nil
        layer.strokeColor = shape.filled && !covers ? nil : color
        layer.lineWidth = (shape.filled ? 0 : InkDrawing.width) + (covers ? 1 : 0)
    }

    private func build() {
        let strokes = CGMutablePath()
        let dots = CGMutablePath()
        for shape in marks.compactMap({ InkDrawing.shape($0) }) { (shape.filled ? dots : strokes).addPath(shape.path) }
        Motion.still {
            layer.sublayers = nil
            if !strokes.isEmpty { add((strokes, false)) }
            if !dots.isEmpty { add((dots, true)) }
            for pin in marks where pin.tool == .pin { add(pin) }
        }
    }

    private func add(_ shape: (path: CGPath, filled: Bool)) {
        let part = CAShapeLayer()
        part.contentsScale = scale
        part.lineCap = .round
        part.lineJoin = .round
        set(shape, in: part)
        layer.addSublayer(part)
    }

    private func add(_ mark: InkMark) {
        guard let point = mark.points.first else { return }
        let weight: CGFloat = covers ? 1.06 : 1
        let frame = InkDrawing.badge(mark.pin, at: point, weight: weight).insetBy(dx: -1, dy: -1).integral
        let image = NSImage(size: frame.size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: -frame.minX, y: -frame.minY)
            InkDrawing.draw([mark], in: context, weight: weight)
            return true
        }
        let badge = CALayer()
        badge.contentsScale = scale
        badge.frame = frame
        badge.contents = image.layerContents(forContentsScale: scale)
        layer.addSublayer(badge)
    }
}

@MainActor
final class InkSheet {
    private final class Page {
        let surface: IOSurface
        let context: CGContext

        init?(_ marks: [InkMark], size: CGSize, scale: CGFloat) {
            let width = Int((size.width * scale).rounded(.up))
            let height = Int((size.height * scale).rounded(.up))
            guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4,
                                                       .pixelFormat: kCVPixelFormatType_32BGRA]) else { return nil }
            surface.lock(options: [], seed: nil)
            defer { surface.unlock(options: [], seed: nil) }
            guard let context = CGContext(data: surface.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: surface.bytesPerRow, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                              | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, CGColorSpace.sRGB)
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            InkDrawing.draw(marks, in: context)
            self.surface = surface
            self.context = context
        }
    }

    let layer = CALayer()
    private(set) var marks: [InkMark] = []
    private(set) var pages = 0
    private(set) var painting: Task<Void, Never>?
    private let size: CGSize
    private let scale: CGFloat
    private var page: Page?

    init(size: CGSize, scale: CGFloat) {
        self.size = size
        self.scale = scale
        layer.frame = CGRect(origin: .zero, size: size)
        layer.contentsScale = scale
    }

    func show(_ next: [InkMark]) {
        painting?.cancel()
        painting = nil
        guard next != marks, let page = Page(next, size: size, scale: scale) else { return }
        turn(to: page, with: next)
    }

    func paint(_ next: [InkMark], shown: @escaping () -> Void) {
        painting?.cancel()
        painting = Task { [weak self, size, scale] in
            let page = await Self.page(next, size: size, scale: scale)
            guard !Task.isCancelled, let self else { return }
            painting = nil
            guard let page else { return }
            Motion.still {
                turn(to: page, with: next)
                shown()
            }
        }
    }

    @concurrent
    private static func page(_ marks: [InkMark], size: CGSize, scale: CGFloat) async -> sending Page? {
        Page(marks, size: size, scale: scale)
    }

    private func turn(to next: Page, with marks: [InkMark]) {
        page = next
        pages += 1
        self.marks = marks
        Motion.still { layer.contents = next.surface }
    }

    var picture: CGImage? { page?.context.makeImage() }
}

final class InkView: NSView {
    static let laserLife = 2.0
    static let eraserLife = 0.45
    static let trailStep: CGFloat = 2

    struct Leaving {
        var marks: [InkMark] = []
        var sheet: InkSheet?
    }

    var start: ((CGPoint) -> Void)?
    var move: ((CGPoint) -> Void)?
    var end: ((CGPoint) -> Void)?
    var setCursor: (NSCursor) -> Void = { $0.set() }
    var mouseHeld: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    private(set) var shown: [InkMark] = []
    private(set) var sheet: InkSheet?
    private(set) var arriving: InkGroup?
    private(set) var doomed: InkGroup?
    private(set) var live: InkGroup?
    let ink = CALayer()
    let trail = CALayer()
    private var trailEnd: CGPoint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.addSublayer(ink)
        layer?.addSublayer(trail)
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        repaint()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let resized = newSize != frame.size
        super.setFrameSize(newSize)
        if resized { repaint() }
    }

    private func repaint() {
        dropSheet()
        settleSheet()
        if let doomed { self.doomed = replace(doomed, with: doomed.marks, covers: true) }
        if let live { self.live = replace(live, with: live.marks) }
    }

    private func replace(_ old: InkGroup?, with marks: [InkMark], covers: Bool = false) -> InkGroup? {
        Motion.still {
            old?.layer.removeFromSuperlayer()
            guard !marks.isEmpty else { return nil }
            let group = InkGroup(marks, scale: scale, covers: covers)
            ink.addSublayer(group.layer)
            return group
        }
    }

    private func dropSheet() {
        Motion.still { sheet?.layer.removeFromSuperlayer() }
        sheet = nil
    }

    private var settled: [InkMark] {
        shown.map { mark in
            var plain = mark
            plain.doomed = false
            return plain
        }
    }

    private func openSheet() -> InkSheet {
        if let sheet { return sheet }
        let sheet = InkSheet(size: bounds.size, scale: scale)
        self.sheet = sheet
        Motion.still { ink.insertSublayer(sheet.layer, at: 0) }
        return sheet
    }

    private func settleSheet() {
        Motion.still {
            arriving?.layer.removeFromSuperlayer()
            arriving = nil
            guard !shown.isEmpty else {
                dropSheet()
                return
            }
            openSheet().show(settled)
        }
    }

    private func land() {
        let sheet = openSheet()
        arriving = replace(arriving, with: settled.filter { mark in !sheet.marks.contains { $0.isSame(as: mark) } })
        absorbArriving()
    }

    private func absorbArriving() {
        guard let group = arriving else { return }
        openSheet().paint(settled) { [weak self, weak group] in
            guard let self, let group, arriving === group else { return }
            arriving = replace(group, with: [])
        }
    }

    @discardableResult
    func show(_ next: [InkMark], live stroke: InkMark? = nil, fades: Bool = false) -> Leaving {
        Motion.still {
            let leaving = shown == next ? Leaving() : settle(next, fades: fades)
            if let stroke {
                if let live { live.redraw([stroke]) } else { live = replace(nil, with: [stroke]) }
            } else if live != nil {
                live = replace(live, with: [])
            }
            return leaving
        }
    }

    private func settle(_ next: [InkMark], fades: Bool) -> Leaving {
        let before = shown
        shown = next
        let erasing = next.filter(\.doomed)
        if doomed?.marks ?? [] != erasing { doomed = replace(doomed, with: erasing, covers: true) }
        guard !next.elementsEqual(before, by: { $0.isSame(as: $1) }) else { return Leaving() }
        let gone = before.filter { mark in !next.contains { $0.isSame(as: mark) } }
        if next.isEmpty, let sheet, arriving == nil, !gone.contains(where: \.doomed) {
            dropSheet()
            settleSheet()
            return Leaving(marks: gone, sheet: sheet)
        }
        let added = next.filter { mark in !before.contains { $0.isSame(as: mark) } }
        let drawn = added.count == 1 && added[0].looks(like: live?.marks.last)
        if drawn, gone.isEmpty {
            land()
        } else if fades, !added.isEmpty, !drawn {
            arrive(added)
        } else {
            settleSheet()
        }
        return Leaving(marks: gone)
    }

    private func arrive(_ marks: [InkMark]) {
        if marks.count == shown.count {
            settleSheet()
            if let sheet { Motion.fade(sheet.layer, from: 0, to: 1) }
            return
        }
        openSheet().show(settled.filter { mark in !marks.contains { $0.isSame(as: mark) } })
        let group = replace(arriving, with: marks)
        arriving = group
        guard let group else { return }
        Motion.fade(group.layer, from: 0, to: 1) { [weak self, weak group] in
            guard let self, let group, arriving === group else { return }
            absorbArriving()
        }
    }

    func beginTrail(_ point: CGPoint, tool: InkTool) { trailEnd = point }

    func addTrail(_ point: CGPoint, tool: InkTool) {
        guard let from = trailEnd, hypot(point.x - from.x, point.y - from.y) >= Self.trailStep else { return }
        trailEnd = point
        let path = CGMutablePath()
        path.move(to: from)
        path.addLine(to: point)
        let segment = CAShapeLayer()
        segment.contentsScale = scale
        segment.path = path
        segment.lineCap = .round
        segment.fillColor = nil
        if tool == .laser {
            segment.lineWidth = 5
            segment.strokeColor = InkDrawing.ink
            segment.shadowColor = InkDrawing.ink
            segment.shadowPath = path.copy(strokingWithWidth: 5, lineCap: .round, lineJoin: .round, miterLimit: 10)
            segment.shadowRadius = 5
            segment.shadowOffset = .zero
            segment.shadowOpacity = 1
        } else {
            segment.lineWidth = 14
            segment.strokeColor = CGColor(gray: 1, alpha: 0.45)
        }
        Motion.still { trail.addSublayer(segment) }
        Motion.fade(segment, from: 1, to: 0, over: tool == .laser ? Self.laserLife : Self.eraserLife, timing: CAMediaTimingFunction(name: .linear)) {
            segment.removeFromSuperlayer()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func updateTrackingAreas() {
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: Pointer.options, owner: self))
        super.updateTrackingAreas()
    }

    private func point(_ cursor: NSCursor) { if window?.ignoresMouseEvents == false { setCursor(cursor) } }

    override func cursorUpdate(with event: NSEvent) { point(.crosshair) }
    override func mouseEntered(with event: NSEvent) { point(.crosshair) }
    override func mouseMoved(with event: NSEvent) { point(.crosshair) }
    override func mouseExited(with event: NSEvent) { if !mouseHeld() { point(.arrow) } }
    override func mouseDown(with event: NSEvent) { start?(convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { move?(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) { end?(convert(event.locationInWindow, from: nil)) }
}

@MainActor
final class InkEffects {
    let panel = OverlayPanel()
    private(set) var leaving: [InkMark] = []
    private(set) var flashes = 0
    private let view = NSView()
    private let flashLayer = CALayer()
    private var running = 0

    init() {
        panel.allowsKey = false
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        view.wantsLayer = true
        panel.contentView = view
        flashLayer.backgroundColor = NSColor.white.cgColor
        flashLayer.opacity = 0
        view.layer?.addSublayer(flashLayer)
    }

    func fadeAway(_ gone: InkView.Leaving, over overlay: NSPanel) {
        guard !gone.marks.isEmpty else { return }
        leaving = gone.marks
        cover(overlay)
        let layer = gone.sheet?.layer ?? InkGroup(gone.marks, scale: overlay.backingScaleFactor,
                                                  covers: gone.marks.contains(where: \.doomed)).layer
        Motion.still { view.layer?.addSublayer(layer) }
        running += 1
        Motion.fade(layer, from: 1, to: 0) { [self] in
            layer.removeFromSuperlayer()
            finished()
        }
    }

    func flash(over overlay: NSPanel) {
        flashes += 1
        cover(overlay)
        Motion.still { flashLayer.frame = view.bounds }
        running += 1
        Motion.fade(flashLayer, from: 0.32, to: 0, over: 0.25) { [self] in finished() }
    }

    private func cover(_ overlay: NSPanel) {
        if panel.frame != overlay.frame { panel.setFrame(overlay.frame, display: false) }
        if overlay.isVisible { panel.order(.above, relativeTo: overlay.windowNumber) }
    }

    private func finished() {
        running -= 1
        if running == 0 { hide() }
    }

    func hide() {
        leaving = []
        panel.orderOut(nil)
    }
}
