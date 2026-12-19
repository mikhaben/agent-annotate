import AppKit

final class NotesSwitch: Surface {
    let original: Segment
    let transformed: Segment

    init(showsOriginal: Bool, chosen: @escaping (_ original: Bool) -> Void) {
        original = Segment("Original")
        transformed = Segment("Transformed")
        super.init(fill: Theme.field, radius: Theme.controlRadius, ring: Theme.selectionRing)
        pin(stack([original, transformed], spacing: 2), inside: self,
            insets: NSEdgeInsets(top: 3, left: 3, bottom: 3, right: 3))
        setContentHuggingPriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Version of the notes")
        select(original: showsOriginal)
        original.onPress = { [weak self] in
            self?.select(original: true)
            chosen(true)
        }
        transformed.onPress = { [weak self] in
            self?.select(original: false)
            chosen(false)
        }
    }

    required init?(coder: NSCoder) { nil }

    private func select(original shown: Bool) {
        original.selected = shown
        transformed.selected = !shown
    }
}

final class Segment: HoverControl {
    let title: String
    var selected = false { didSet { needsDisplay = true; setAccessibilityValue(selected ? 1 : 0) } }

    init(_ title: String) {
        self.title = title
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(title)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    private static let font = Theme.font(13, .semibold)
    private static let radius = Theme.controlRadius - 3

    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).fill() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(title.size(withAttributes: [.font: Self.font]).width) + 22, height: 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected { bounds.fill(Theme.tileHover, radius: Self.radius) }
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: selected || hovering ? Theme.ink : Theme.inkSoft]
        let size = title.size(withAttributes: attributes)
        title.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}
