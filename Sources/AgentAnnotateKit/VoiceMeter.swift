import AppKit
import QuartzCore

struct VoiceRange {
    private static let quietest = -60.0
    private static let noisiest = -38.0
    private static let margin = 8.0
    private static let loudest = -10.0
    private static let curve = 0.7
    private static let fall = 0.35
    private static let rise = 0.17

    private var room = -50.0

    mutating func energy(_ rms: Float) -> Double {
        guard rms.isFinite, rms > 0 else { return 0 }
        let heard = 20 * log10(Double(rms))
        let next = heard < room ? room + (max(heard, Self.quietest) - room) * Self.fall : min(heard, room + Self.rise)
        room = min(Self.noisiest, max(Self.quietest, next))
        let floor = room + Self.margin
        return pow(min(1, max(0, (heard - floor) / (Self.loudest - floor))), Self.curve)
    }
}

struct VoiceBars {
    static let reach = [0.5, 0.8, 1, 0.72, 0.46]
    private static let lag = [2.4, 1.5, 1, 1.6, 2.6]
    private static let attack = 0.045
    private static let release = 0.16
    private static let still = 0.004
    private static let patience = 0.25

    private(set) var values = reach.map { _ in 0.0 }
    private var energy = 0.0
    private var unheard = 0.0

    var moving: Bool { energy > 0 || values.contains { $0 > 0 } }

    mutating func hear(_ energy: Double) {
        self.energy = energy
        unheard = 0
    }

    mutating func step(_ elapsed: Double) {
        unheard += elapsed
        if unheard > Self.patience { energy = 0 }
        for index in values.indices {
            let target = energy * Self.reach[index]
            let time = target > values[index] ? Self.attack * Self.lag[index] : Self.release * Self.lag[index].squareRoot()
            values[index] += (target - values[index]) * (1 - exp(-elapsed / time))
            if energy == 0, values[index] < Self.still { values[index] = 0 }
        }
    }

    mutating func settle() { values = Self.reach.map { $0 * energy } }
}

final class VoiceMeter: NSView {
    static let size = CGSize(width: 25, height: 20)
    private static let width: CGFloat = 3
    private static let pitch: CGFloat = 5.5
    private static let rest: CGFloat = 4
    private static let dimmest = 0.35

    private(set) var bars = VoiceBars()
    private var range = VoiceRange()
    private let layers = VoiceBars.reach.map { _ in CALayer() }
    private var link: CADisplayLink?
    private var shownAt: CFTimeInterval?

    init() {
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: Self.size.height).isActive = true
        wantsLayer = true
        for bar in layers {
            bar.cornerRadius = Self.width / 2
            layer?.addSublayer(bar)
        }
        show()
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    var running: Bool { link?.isPaused == false }
    var heights: [CGFloat] { layers.map(\.bounds.height) }
    var opacities: [Float] { layers.map(\.opacity) }
    var color: CGColor? { layers.first?.backgroundColor }

    override func updateLayer() {
        Motion.still { for bar in layers { bar.backgroundColor = Theme.accent.cgColor } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else { return }
        link?.invalidate()
        link = nil
    }

    func hear(_ level: Float) {
        bars.hear(range.energy(level))
        guard !isHidden, Motion.animates(self) else {
            bars.settle()
            show()
            rest()
            return
        }
        guard bars.moving, !running else { return }
        let link = link ?? displayLink(target: self, selector: #selector(tick))
        if self.link == nil { link.add(to: .main, forMode: .common) }
        self.link = link
        link.isPaused = false
    }

    func reset() {
        bars = VoiceBars()
        show()
        rest()
    }

    @objc private func tick(_ link: CADisplayLink) {
        let next = link.targetTimestamp
        let elapsed = next - (shownAt ?? link.timestamp)
        shownAt = next
        advance(elapsed)
    }

    func advance(_ elapsed: Double) {
        bars.step(elapsed)
        show()
        if !bars.moving { rest() }
    }

    private func rest() {
        link?.isPaused = true
        shownAt = nil
    }

    private func show() {
        let reduced = Motion.reduced()
        Motion.still {
            for (index, bar) in layers.enumerated() {
                let reach = VoiceBars.reach[index]
                let value = bars.values[index]
                let height = Self.rest + (Self.size.height - Self.rest) * (reduced ? reach * 0.6 : value)
                bar.bounds = CGRect(x: 0, y: 0, width: Self.width, height: height)
                bar.position = CGPoint(x: Self.width / 2 + CGFloat(index) * Self.pitch, y: Self.size.height / 2)
                bar.opacity = reduced ? Float(Self.dimmest + (1 - Self.dimmest) * value / reach) : 1
            }
        }
    }
}

final class VoiceButton: ToolbarButton {
    let meter = VoiceMeter()
    var listening = false {
        didSet {
            guard listening != oldValue else { return }
            if !listening { level = 0 }
        }
    }
    var level: Float = 0 {
        didSet {
            guard level != oldValue else { return }
            meter.isHidden = !hearing
            if hearing { meter.hear(level) } else { meter.reset() }
            guard hearing != (oldValue > 0) else { return }
            if hearing { Motion.appear(meter) }
            needsDisplay = true
        }
    }
    var hearing: Bool { level > 0 }

    init(action: @escaping () -> Void) {
        super.init("Voice", action: action)
        meter.isHidden = true
        addSubview(meter)
        NSLayoutConstraint.activate([
            meter.centerXAnchor.constraint(equalTo: centerXAnchor),
            meter.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var tinted: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: 44, height: 37) }

    override func drawContent(_ ink: NSColor) {
        guard !hearing else { return }
        let glyph = selected ? Glyph.mic : .micOff
        let color = selected ? Theme.inkSoft.faded(isEnabled ? 1 : 0.32) : ink
        glyph.draw(in: CGRect(x: bounds.midX - 9.5, y: bounds.midY - 9.5, width: 19, height: 19), color: color)
    }
}
