import AppKit
import QuartzCore

@MainActor
enum OverlayMotion {
    static let fade = 0.18
    static let slide = 0.16
    static let barFade = 0.12

    static var reduced: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func animate(_ duration: Double, _ changes: () -> Void, done: (@MainActor @Sendable () -> Void)? = nil) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        CATransaction.setDisableActions(duration == 0)
        if let done { CATransaction.setCompletionBlock { MainActor.assumeIsolated { done() } } }
        changes()
        CATransaction.commit()
    }

    static func fade(_ panel: NSPanel, to alpha: CGFloat, over duration: Double = barFade,
                     done: (@MainActor @Sendable () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = alpha
        }, completionHandler: { MainActor.assumeIsolated { done?() } })
    }
}

struct SpotlightLook: Equatable {
    var dim: CGFloat
    var ring: NSColor
    var ringWidth: CGFloat

    static func choosing(dims: Bool) -> SpotlightLook {
        SpotlightLook(dim: dims ? 0.45 : 0, ring: .white, ringWidth: 2)
    }
}

@MainActor
final class SpotlightTag {
    static let height: CGFloat = 24
    let layer = CALayer()
    private(set) var name = ""
    private(set) var tail = ""
    private let nameLayer = CATextLayer()
    private let tailLayer = CATextLayer()
    private let bar = CALayer()

    init() {
        layer.backgroundColor = Theme.popover.cgColor
        layer.borderColor = Theme.popoverRing.cgColor
        layer.borderWidth = 1
        layer.cornerRadius = 7
        layer.opacity = 0
        bar.backgroundColor = Theme.dockLine.cgColor
        for part in [nameLayer, tailLayer, bar] { layer.addSublayer(part) }
    }

    func setScale(_ scale: CGFloat) {
        for part in [layer, nameLayer, tailLayer, bar] { part.contentsScale = scale }
    }

    func set(_ name: String, tail: String = "") {
        guard name != self.name || tail != self.tail else { return }
        self.name = name
        self.tail = tail
        let strong = NSAttributedString(string: name, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: Theme.ink,
        ])
        let soft = NSAttributedString(string: tail, attributes: [.font: Theme.font(12.5), .foregroundColor: Theme.inkSoft])
        let nameSize = strong.size()
        let tailSize = soft.size()
        nameLayer.string = strong
        tailLayer.string = soft
        nameLayer.frame = CGRect(x: 10, y: ((Self.height - nameSize.height) / 2).rounded(), width: ceil(nameSize.width),
                                 height: ceil(nameSize.height))
        bar.frame = CGRect(x: nameLayer.frame.maxX + 8, y: 6, width: 1, height: 12)
        bar.isHidden = tail.isEmpty
        tailLayer.frame = CGRect(x: bar.frame.maxX + 8, y: ((Self.height - tailSize.height) / 2).rounded(),
                                 width: ceil(tailSize.width), height: ceil(tailSize.height))
        let width = tail.isEmpty ? nameLayer.frame.maxX + 10 : tailLayer.frame.maxX + 10
        layer.bounds = CGRect(x: 0, y: 0, width: width, height: Self.height)
    }
}

class SpotlightView: NSView {
    private(set) var hole: CGRect?
    private(set) var look = SpotlightLook(dim: 0, ring: .clear, ringWidth: 1)
    private(set) var slides = 0
    let label = SpotlightTag()
    let size = SpotlightTag()
    var topInset: CGFloat = 0
    let stage = CALayer()
    let shade = CALayer()
    let ring = CALayer()
    let cover = CALayer()
    let sides = (0..<4).map { _ in CALayer() }
    let corners = (0..<4).map { _ in CAShapeLayer() }
    private(set) var corner: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for part in sides + [cover] {
            part.backgroundColor = .black
            shade.addSublayer(part)
        }
        for part in corners {
            part.fillColor = .black
            part.opacity = 0
            shade.addSublayer(part)
        }
        shade.opacity = 0
        shade.allowsGroupOpacity = false
        stage.allowsGroupOpacity = false
        ring.opacity = 0
        for part in [shade, ring, label.layer, size.layer] { stage.addSublayer(part) }
        layer?.addSublayer(stage)
        OverlayMotion.animate(0) { arrange(around: bounds) }
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        OverlayMotion.animate(0) {
            label.setScale(scale)
            size.setScale(scale)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        OverlayMotion.animate(0) { arrange(around: hole ?? bounds) }
    }

    func dress(_ look: SpotlightLook, over duration: Double = OverlayMotion.fade) {
        guard look != self.look else { return }
        self.look = look
        OverlayMotion.animate(duration) {
            shade.opacity = Float(look.dim)
            ring.borderColor = look.ring.cgColor
            ring.borderWidth = look.ringWidth
            ring.cornerRadius = corner == 0 ? 0 : corner + look.ringWidth
            if let hole { ring.frame = ringFrame(around: hole) }
        }
    }

    func light(_ next: CGRect?, corner: CGFloat = 0, slides: Bool) {
        let next = next.flatMap { $0.intersects(bounds) ? $0 : nil }
        guard next != hole else { return }
        let wasLit = hole != nil
        hole = next
        if let next {
            if corner != self.corner { OverlayMotion.animate(0) { round(corner) } }
            let glides = slides && wasLit && !OverlayMotion.reduced()
            if glides { self.slides += 1 }
            OverlayMotion.animate(glides ? OverlayMotion.slide : 0) { arrange(around: next) }
        }
        guard wasLit != (next != nil) else { return }
        OverlayMotion.animate(OverlayMotion.fade) {
            cover.opacity = next == nil ? 1 : 0
            for part in corners { part.opacity = next == nil ? 0 : 1 }
            ring.opacity = next == nil ? 0 : 1
        }
    }

    func name(_ name: String?, tail: String = "", slides: Bool) {
        guard let name, let hole else {
            OverlayMotion.animate(OverlayMotion.fade) { label.layer.opacity = 0 }
            return
        }
        let moves = slides && label.layer.opacity > 0 && !OverlayMotion.reduced()
        OverlayMotion.animate(0) { label.set(name, tail: tail) }
        let box = label.layer.bounds.size
        let x = min(max(hole.minX, 4), max(4, bounds.width - box.width - 4))
        let y = min(max(hole.maxY + 6, 4), bounds.height - topInset - box.height - 6)
        OverlayMotion.animate(moves ? OverlayMotion.slide : 0) { label.layer.position = Self.middle(x, y, box) }
        OverlayMotion.animate(OverlayMotion.fade) { label.layer.opacity = 1 }
    }

    func measure(_ text: String?, at pointer: CGPoint) {
        guard let text else {
            if size.layer.opacity > 0 { OverlayMotion.animate(OverlayMotion.barFade) { size.layer.opacity = 0 } }
            return
        }
        OverlayMotion.animate(0) {
            size.set(text)
            let box = size.layer.bounds.size
            let right = pointer.x + 14 + box.width <= bounds.width - 4
            let below = pointer.y - 14 - box.height >= 4
            size.layer.position = Self.middle(right ? pointer.x + 14 : pointer.x - 14 - box.width,
                                              below ? pointer.y - 14 - box.height : pointer.y + 14, box)
            size.layer.opacity = 1
        }
    }

    func fadeIn() {
        let rise = CABasicAnimation(keyPath: "opacity")
        rise.fromValue = 0
        rise.toValue = 1
        rise.duration = OverlayMotion.fade
        rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
        stage.add(rise, forKey: "opening")
    }

    final func fadeOut(done: @escaping @MainActor @Sendable () -> Void) {
        OverlayMotion.animate(OverlayMotion.fade, { stage.opacity = 0 }, done: done)
    }

    private static func middle(_ x: CGFloat, _ y: CGFloat, _ size: CGSize) -> CGPoint {
        CGPoint(x: x.rounded() + size.width / 2, y: y.rounded() + size.height / 2)
    }

    private func ringFrame(around hole: CGRect) -> CGRect {
        let width = look.ringWidth
        func low(_ edge: CGFloat) -> CGFloat { edge < 0 ? edge - width : max(0, edge - width) }
        func high(_ edge: CGFloat, _ limit: CGFloat) -> CGFloat { edge > limit ? edge + width : min(limit, edge + width) }
        let x = low(hole.minX)
        let y = low(hole.minY)
        return CGRect(x: x, y: y, width: high(hole.maxX, bounds.width) - x, height: high(hole.maxY, bounds.height) - y)
    }

    private func round(_ radius: CGFloat) {
        corner = radius
        ring.cornerRadius = radius == 0 ? 0 : radius + look.ringWidth
        for (index, part) in corners.enumerated() {
            let center = CGPoint(x: index % 2 == 0 ? radius : 0, y: index < 2 ? radius : 0)
            part.path = CGPath(rect: CGRect(x: 0, y: 0, width: radius, height: radius), transform: nil)
                .subtracting(CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2,
                                                      height: radius * 2), transform: nil))
            part.bounds = CGRect(x: 0, y: 0, width: radius, height: radius)
        }
    }

    private func arrange(around hole: CGRect) {
        let part = hole.intersection(bounds)
        stage.frame = bounds
        shade.frame = bounds
        cover.frame = part
        sides[0].frame = CGRect(x: 0, y: 0, width: bounds.width, height: part.minY)
        sides[1].frame = CGRect(x: 0, y: part.maxY, width: bounds.width, height: bounds.height - part.maxY)
        sides[2].frame = CGRect(x: 0, y: part.minY, width: part.minX, height: part.height)
        sides[3].frame = CGRect(x: part.maxX, y: part.minY, width: bounds.width - part.maxX, height: part.height)
        for (index, part) in corners.enumerated() {
            part.position = CGPoint(x: index % 2 == 0 ? hole.minX + corner / 2 : hole.maxX - corner / 2,
                                    y: index < 2 ? hole.minY + corner / 2 : hole.maxY - corner / 2)
        }
        ring.frame = ringFrame(around: hole)
    }
}

@MainActor
struct SpotlightPane {
    let display: DisplayArea
    let panel: OverlayPanel
    let view: SpotlightView

    init(_ display: DisplayArea, view: SpotlightView) {
        self.display = display
        self.view = view
        panel = OverlayPanel(frame: display.frame)
        view.frame = CGRect(origin: .zero, size: display.frame.size)
        view.topInset = display.topInset
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
    }

    func local(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY) }
    func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - display.frame.minX, y: point.y - display.frame.minY) }

    func light(_ rect: CGRect?, corner: CGFloat, slides: Bool) {
        view.light(rect.map(local), corner: rect?.contains(display.frame) == true ? 0 : corner, slides: slides)
    }

    func fadeAway() {
        guard panel.isVisible else { return }
        panel.ignoresMouseEvents = true
        let panel = panel
        view.fadeOut { panel.orderOut(nil) }
    }
}

@MainActor
final class DimPanel {
    enum Look { case armed, idle, paused }

    let panes: [SpotlightPane]
    private let present: (OverlayPanel, Bool) -> Void
    private var shown: Bool
    private let corner: CGFloat

    static let level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)

    init(displays: [DisplayArea] = DisplayArea.available, taking: [SpotlightPane]? = nil, corner: CGFloat = 0,
         present: @escaping (OverlayPanel, Bool) -> Void = { panel, _ in panel.orderFrontRegardless() }) {
        panes = taking ?? displays.map { SpotlightPane($0, view: SpotlightView(frame: .zero)) }
        shown = taking != nil
        self.corner = corner
        self.present = present
        for pane in panes {
            pane.panel.allowsKey = false
            pane.panel.ignoresMouseEvents = true
            pane.panel.backgroundColor = .clear
            pane.panel.level = Self.level
        }
    }

    var isVisible: Bool { panes.contains { $0.panel.isVisible } }

    static func look(_ look: Look, dims: Bool) -> SpotlightLook {
        let dim: CGFloat = !dims ? 0 : look == .paused ? 0.15 : 0.3
        return switch look {
        case .armed: SpotlightLook(dim: dim, ring: Theme.accent, ringWidth: 2)
        case .idle: SpotlightLook(dim: dim, ring: NSColor.white.withAlphaComponent(0.55), ringWidth: 1)
        case .paused: SpotlightLook(dim: dim, ring: NSColor.white.withAlphaComponent(0.35), ringWidth: 1)
        }
    }

    func show(around target: CGRect, look: Look, dims: Bool) {
        let opening = !shown
        shown = true
        for pane in panes {
            pane.view.dress(Self.look(look, dims: dims), over: opening ? 0 : OverlayMotion.fade)
            pane.light(target, corner: corner, slides: !opening)
            guard opening else { continue }
            present(pane.panel, false)
            pane.view.fadeIn()
        }
    }

    func hide() {
        shown = false
        for pane in panes { pane.panel.orderOut(nil) }
    }

    func fadeAway() {
        shown = false
        for pane in panes { pane.fadeAway() }
    }
}
