import AppKit

enum Accent: String, CaseIterable {
    case green, blue, purple, pink, yellow

    static let defaultsKey = "accentColor"

    var name: String { rawValue.capitalized }

    var color: NSColor {
        switch self {
        case .green: Theme.srgb(0x3EF0B1)
        case .blue: Theme.srgb(0x4ABDFE)
        case .purple: Theme.srgb(0xBC9CFF)
        case .pink: Theme.srgb(0xFD81C0)
        case .yellow: Theme.srgb(0xF4C929)
        }
    }
}

@MainActor
extension Theme {
    private(set) static var accent = Accent.green.color
    private(set) static var accentHover = hover(accent)
    private(set) static var glow = accent.withAlphaComponent(0.3)
    private(set) static var dockOn = accent.withAlphaComponent(0.16)

    static func use(_ choice: Accent) {
        accent = choice.color
        accentHover = hover(accent)
        glow = accent.withAlphaComponent(0.3)
        dockOn = accent.withAlphaComponent(0.16)
    }

    private static func hover(_ color: NSColor) -> NSColor { color.blended(withFraction: 0.15, of: .white) ?? color }
}

extension AnnotateApp {
    var accent: Accent { environment.defaults.string(forKey: Accent.defaultsKey).flatMap(Accent.init) ?? .green }

    func chooseAccent(_ accent: Accent) {
        environment.defaults.set(accent.rawValue, forKey: Accent.defaultsKey)
        Theme.use(accent)
        settings?.refresh()
        for view in [settings?.window.contentView, dock.contentView] { view.map(Self.redraw) }
    }

    private static func redraw(_ view: NSView) {
        view.needsDisplay = true
        view.subviews.forEach(redraw)
    }
}

final class AccentSwatch: HoverControl {
    let accent: Accent
    var selected = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(selected ? 1 : 0)
        }
    }

    init(_ accent: Accent, choose: @escaping (Accent) -> Void) {
        self.accent = accent
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("Accent \(accent.name)")
        toolTip = accent.name
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(accent.name)
        setAccessibilityValue(0)
        onPress = { choose(accent) }
        widthAnchor.constraint(equalToConstant: 28).isActive = true
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }

    override func draw(_ dirtyRect: NSRect) {
        let ring = selected ? accent.color : hovering ? Theme.inkFaint : nil
        bounds.insetBy(dx: 1, dy: 1).fill(.clear, radius: 13, ring: ring, ringWidth: 2)
        bounds.insetBy(dx: 5, dy: 5).fill(accent.color, radius: 9)
    }
}

final class AccentPicker: NSView {
    let swatches: [AccentSwatch]

    init(choose: @escaping (Accent) -> Void) {
        swatches = Accent.allCases.map { AccentSwatch($0, choose: choose) }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        pin(stack(swatches, spacing: 6), inside: self)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Accent color")
    }

    required init?(coder: NSCoder) { nil }

    func show(_ accent: Accent) {
        for swatch in swatches { swatch.selected = swatch.accent == accent }
    }
}
