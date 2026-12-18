import AppKit
import QuartzCore

extension Theme {
    static let dockOn = srgb(0x3EF0B1, 0.16)
    static let dockLine = srgb(0xFFFFFF, 0.13)
    static let badge = srgb(0xFF6B4A)
    static let badgeInk = srgb(0x0A0A0B)
    static let toolbarRadius: CGFloat = 17
    static let noticeRadius: CGFloat = 14
}

final class ToolbarButton: DockButton {
    var glyph: Glyph { didSet { needsDisplay = true } }
    let go: Bool
    private var over = false

    init(_ label: String, glyph: Glyph, go: Bool = false, action: @escaping () -> Void) {
        self.glyph = glyph
        self.go = go
        super.init(label, prominent: go, action: action)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: go ? 46 : 37, height: 37) }

    override func mouseEntered(with event: NSEvent) {
        over = true
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        over = false
        super.mouseExited(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let opacity: CGFloat = isEnabled ? 1 : 0.32
        let live = over && isEnabled
        let fill: NSColor = go ? (live ? Theme.accentHover : Theme.accent)
            : selected ? Theme.dockOn : live ? Theme.tileHover : .clear
        bounds.fill(fill.faded(opacity), radius: Theme.controlRadius)
        let ink = go ? Theme.onAccent : selected ? Theme.accent : Theme.ink
        glyph.draw(in: CGRect(x: (bounds.width - 19) / 2, y: (bounds.height - 19) / 2, width: 19, height: 19),
                   color: ink.faded(opacity))
    }
}

final class BadgeView: NSView {
    var count = 0 { didSet { isHidden = count == 0; invalidateIntrinsicContentSize(); needsDisplay = true } }
    private static let font = NSFont.systemFont(ofSize: 11, weight: .heavy)

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let width = String(count).size(withAttributes: [.font: Self.font]).width
        return NSSize(width: max(19, ceil(width) + 10), height: 19)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        bounds.fill(Theme.badge, radius: bounds.height / 2)
        let text = String(count)
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: Theme.badgeInk]
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                  withAttributes: attributes)
    }
}

final class Frost: NSView {
    init(_ content: NSView, radius: CGFloat, insets: NSEdgeInsets) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.maskImage = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        blur.maskImage?.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        blur.maskImage?.resizingMode = .stretch
        pin(blur, inside: self)
        pin(Surface(fill: Theme.dockBackground, radius: radius, ring: Theme.selectionRing), inside: self)
        pin(content, inside: self, insets: insets)
    }

    required init?(coder: NSCoder) { nil }
}

final class SpinnerView: NSView {
    private let spinning = CALayer()

    init(color: NSColor) {
        super.init(frame: CGRect(x: 0, y: 0, width: 16, height: 16))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 16).isActive = true
        heightAnchor.constraint(equalToConstant: 16).isActive = true
        wantsLayer = true
        spinning.contents = Glyph.spinner.image(color)
        spinning.contentsGravity = .resizeAspect
        spinning.frame = bounds
        layer?.addSublayer(spinning)
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -Double.pi * 2
        turn.duration = 0.9
        turn.repeatCount = .infinity
        spinning.add(turn, forKey: "spin")
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        spinning.frame = bounds
    }
}

final class NoticePill: NSView {
    enum Kind { case busy, alert, info, done }

    let label = NSTextField(wrappingLabelWithString: "")
    private(set) var kind = Kind.info
    private let spinner = SpinnerView(color: Theme.ink)
    private let icon = GlyphView(.alert, side: 16, color: Theme.attentionInk)

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.font = Theme.font(Theme.textSize - 1, .semibold)
        label.textColor = Theme.ink
        label.preferredMaxLayoutWidth = 460
        label.setAccessibilityIdentifier("Voice status")
        let row = stack([spinner, icon, label], spacing: 9)
        pin(Frost(row, radius: Theme.noticeRadius, insets: NSEdgeInsets(top: 9, left: 16, bottom: 9, right: 16)), inside: self)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    var text: String? { isHidden ? nil : label.stringValue }

    func show(_ text: String?, kind: Kind = .info) {
        self.kind = kind
        label.stringValue = text ?? ""
        isHidden = text == nil
        spinner.isHidden = kind != .busy
        icon.isHidden = kind == .busy || kind == .info
        icon.glyph = kind == .done ? .check : .alert
        icon.color = kind == .done ? Theme.accent : Theme.attentionInk
        label.textColor = kind == .alert ? Theme.attentionInk : Theme.ink
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }
}

@MainActor
func toolbarDivider() -> NSView {
    let holder = NSView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    let line = Surface(fill: Theme.dockLine, radius: 0)
    holder.addSubview(line)
    NSLayoutConstraint.activate([
        holder.widthAnchor.constraint(equalToConstant: 9),
        holder.heightAnchor.constraint(equalToConstant: 20),
        line.widthAnchor.constraint(equalToConstant: 1),
        line.heightAnchor.constraint(equalToConstant: 20),
        line.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
        line.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
    ])
    return holder
}
