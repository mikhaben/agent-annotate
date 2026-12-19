import AppKit

final class TranscribeButton: Dropdown {
    enum Style { case ghost, primary }

    static let label = "Transcribe again"
    static let plain = "Transcribe"
    static let transforming = "Transcribe and transform"

    var offersTransform = false {
        didSet {
            guard offersTransform != oldValue else { return }
            close()
            groups = offersTransform
                ? [DropdownGroup(options: [Self.plain, Self.transforming].map { DropdownOption(value: $0, label: $0) })] : []
            setAccessibilityRole(offersTransform ? .menuButton : .button)
        }
    }
    var chosen: ((_ transforming: Bool) -> Void)?
    private let style: Style

    init(_ style: Style = .ghost) {
        self.style = style
        super.init(Self.label, height: 30, checks: false)
        setAccessibilityRole(.button)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        onPress = { [weak self] in
            guard let self else { return }
            if offersTransform { toggle() } else { chosen?(false) }
        }
    }

    required init?(coder: NSCoder) { nil }

    override var opensOnPress: Bool { offersTransform }

    private var titleFont: NSFont { Theme.font(Theme.textSize, .bold) }
    private var lead: CGFloat { style == .ghost ? 16 + 8 : 0 }
    private var tail: CGFloat { offersTransform ? 6 + 14 : 0 }

    override var intrinsicContentSize: NSSize {
        let width = Self.label.size(withAttributes: [.font: titleFont]).width
        return NSSize(width: ceil(width + lead + tail + height * 0.76), height: height)
    }

    override func refresh() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func choose(_ value: String) {
        close()
        chosen?(value == Self.transforming)
    }

    override func draw(_ dirtyRect: NSRect) {
        let live = isEnabled && (hovering || isOpen)
        let opacity: CGFloat = isEnabled ? 1 : 0.4
        let fill = style == .primary ? (live ? Theme.accentHover : Theme.accent) : (live ? Theme.tile : .clear)
        let ink = (style == .primary ? Theme.onAccent : Theme.ink).faded(opacity)
        bounds.fill(fill.faded(opacity), radius: Theme.controlRadius)
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: ink]
        let size = Self.label.size(withAttributes: attributes)
        var x = (bounds.width - size.width - lead - tail) / 2
        if style == .ghost {
            Glyph.rotate.draw(in: CGRect(x: x, y: (bounds.height - 16) / 2, width: 16, height: 16), color: ink)
            x += lead
        }
        Self.label.draw(at: CGPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        guard offersTransform else { return }
        Glyph.chevrons.draw(in: CGRect(x: x + size.width + 6, y: (bounds.height - 14) / 2, width: 14, height: 14),
                            color: ink.faded(0.6))
    }
}
