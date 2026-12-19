import AppKit
import QuartzCore

extension Theme {
    static let dockLine = srgb(0xFFFFFF, 0.13)
    static let badge = srgb(0xFF6B4A)
    static let toolbarRed = srgb(0xFF4040)
    static let stoppedFill = srgb(0xFF4040, 0.18)
    static let toolbarRadius: CGFloat = 17
    static let noticeRadius: CGFloat = 14
}

class ToolbarButton: DockButton {
    var glyph: Glyph? { didSet { if glyph != oldValue { needsDisplay = true } } }
    var stopped = false { didSet { if stopped != oldValue { needsDisplay = true } } }
    var waiting = false {
        didSet {
            guard waiting != oldValue else { return }
            spinner.isHidden = !waiting
            needsDisplay = true
        }
    }
    let go: Bool
    let heading: String?
    private var over = false
    private lazy var spinner: SpinnerView = {
        let spinner = SpinnerView(color: Theme.onAccent)
        addSubview(spinner)
        spinner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12.5).isActive = true
        spinner.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        return spinner
    }()

    init(_ label: String, glyph: Glyph? = nil, go: Bool = false, title: String? = nil, action: @escaping () -> Void) {
        self.glyph = glyph
        self.go = go
        self.heading = title
        super.init(label, prominent: go, action: action)
    }

    required init?(coder: NSCoder) { nil }

    private var titleAttributes: [NSAttributedString.Key: Any] { [.font: Theme.font(14, .semibold)] }

    private var titleWidth: CGFloat { heading.map { ceil($0.size(withAttributes: titleAttributes).width) } ?? 0 }
    private var glyphWidth: CGFloat { glyph == nil ? 0 : heading == nil ? 19 : 26 }

    var tinted: Bool { selected }

    override var intrinsicContentSize: NSSize { NSSize(width: go ? 45 + glyphWidth + titleWidth : 37, height: 37) }

    override func mouseEntered(with event: NSEvent) {
        over = true
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        over = false
        super.mouseExited(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let opacity: CGFloat = isEnabled || waiting ? 1 : 0.32
        let live = over && isEnabled
        let fill: NSColor = go ? (live ? Theme.accentHover : Theme.accent)
            : stopped ? Theme.stoppedFill : tinted ? Theme.dockOn : live ? Theme.tileHover : .clear
        bounds.fill(fill.faded(opacity), radius: Theme.controlRadius)
        let ink = go ? Theme.onAccent : stopped ? Theme.toolbarRed : selected ? Theme.accent : Theme.ink
        guard go else {
            drawContent(ink.faded(opacity))
            return
        }
        let x: CGFloat = 11
        if !waiting {
            glyph?.draw(in: CGRect(x: x, y: (bounds.height - 19) / 2, width: 19, height: 19), color: ink.faded(opacity))
        }
        if let heading {
            var attributes = titleAttributes
            attributes[.foregroundColor] = ink.faded(opacity)
            let size = heading.size(withAttributes: attributes)
            heading.draw(at: CGPoint(x: x + glyphWidth, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        }
        let chip = CGRect(x: bounds.width - 30, y: (bounds.height - 20) / 2, width: 20, height: 20)
        chip.fill(Theme.onAccent.withAlphaComponent(0.12 * opacity), radius: 6)
        Glyph.enter.draw(in: chip.insetBy(dx: 4, dy: 4), color: ink.faded(opacity))
    }

    func drawContent(_ ink: NSColor) {
        glyph?.draw(in: CGRect(x: (bounds.width - 19) / 2, y: (bounds.height - 19) / 2, width: 19, height: 19), color: ink)
    }
}

final class BadgeView: NSView {
    var count = 0 { didSet { isHidden = count == 0; invalidateIntrinsicContentSize(); needsDisplay = true } }
    private static let font = NSFont.systemFont(ofSize: 11, weight: .bold)

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let width = String(count).size(withAttributes: [.font: Self.font]).width
        return NSSize(width: max(17, ceil(width) + 8), height: 17)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        bounds.fill(Theme.toolbarRed, radius: bounds.height / 2)
        let text = String(count)
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.white]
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
        addTrackingArea(NSTrackingArea(rect: .zero, options: Pointer.options, owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.arrow.set() }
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

struct NoticeAction {
    enum Style { case plain, primary, danger }

    let title: String
    var style = Style.plain
    let run: () -> Void
}

struct Notice {
    enum Kind { case alert, info, done }

    var text: String
    var detail: String?
    var kind = Kind.info
    var actions: [NoticeAction] = []
    var close: (() -> Void)?

    var signature: String {
        ([text, detail ?? "", "\(kind)", close == nil ? "" : "x"] + actions.map { "\($0.title)|\($0.style)" })
            .joined(separator: "\u{1F}")
    }
}

final class NoticePill: NSView {
    typealias Kind = Notice.Kind

    let label = NSTextField(wrappingLabelWithString: "")
    private(set) var kind = Kind.info
    private(set) var shown: Notice?
    private let icon = GlyphView(.alert, side: 16, color: Theme.attentionInk)
    private let buttons = NSStackView()
    private let row: NSStackView
    private lazy var fader = Fader(self)
    var left: (() -> Void)? {
        get { fader.left }
        set { fader.left = newValue }
    }

    init() {
        row = stack([icon, label, buttons], spacing: 9)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.font = Theme.font(Theme.textSize - 1, .semibold)
        label.textColor = Theme.ink
        label.preferredMaxLayoutWidth = 520
        label.setAccessibilityIdentifier("Voice status")
        buttons.spacing = 6
        buttons.isHidden = true
        pin(Frost(row, radius: Theme.noticeRadius, insets: NSEdgeInsets(top: 7, left: 16, bottom: 7, right: 8)), inside: self)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        row.setHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        row.wantsLayer = true
        _ = fader
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { shown == nil ? nil : super.hitTest(point) }

    var text: String? { shown.map { [$0.text, $0.detail].compactMap { $0 }.joined(separator: " ") } }
    var actionTitles: [String] { shown?.actions.map(\.title) ?? [] }

    func show(_ text: String?, kind: Kind = .info) {
        show(text.map { Notice(text: $0, kind: kind) })
    }

    func show(_ notice: Notice?) {
        guard notice?.signature != shown?.signature else {
            shown = notice
            return
        }
        let swaps = shown != nil && notice != nil
        shown = notice
        kind = notice?.kind ?? .info
        fader.set(notice != nil)
        guard let notice else { return }
        if swaps { Motion.appear(row) }
        let main: [NSAttributedString.Key: Any] = [
            .font: Theme.font(Theme.textSize - 1, .semibold),
            .foregroundColor: notice.kind == .alert ? Theme.attentionInk : Theme.ink,
        ]
        let soft: [NSAttributedString.Key: Any] = [.font: Theme.font(Theme.textSize - 1), .foregroundColor: Theme.inkSoft]
        let rich = NSMutableAttributedString(string: notice.text, attributes: main)
        if let detail = notice.detail { rich.append(NSAttributedString(string: " " + detail, attributes: soft)) }
        label.attributedStringValue = rich
        icon.isHidden = notice.kind == .info
        icon.glyph = notice.kind == .done ? .check : .alert
        icon.color = notice.kind == .done ? Theme.accent : Theme.attentionInk
        for view in buttons.arrangedSubviews { view.removeFromSuperview() }
        for action in notice.actions {
            let button = DockButton(action.title, caption: action.title, prominent: action.style == .primary,
                                    action: action.run)
            button.danger = action.style == .danger
            button.compact = true
            buttons.addArrangedSubview(button)
        }
        if let close = notice.close {
            buttons.addArrangedSubview(TileButton("Close", glyph: .cross, style: .icon, action: close))
        }
        buttons.isHidden = buttons.arrangedSubviews.isEmpty
        row.edgeInsets.right = buttons.isHidden ? 8 : 0
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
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
