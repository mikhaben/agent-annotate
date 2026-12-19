import AppKit

@MainActor
func text(_ string: String, size: CGFloat = Theme.textSize, weight: NSFont.Weight = .medium,
          color: NSColor = Theme.ink) -> NSTextField {
    let label = NSTextField(labelWithString: string)
    label.font = Theme.font(size, weight)
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
}

@MainActor
func stack(_ views: [NSView], axis: NSUserInterfaceLayoutOrientation = .horizontal, spacing: CGFloat,
           alignment: NSLayoutConstraint.Attribute? = nil) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = axis
    stack.spacing = spacing
    stack.alignment = alignment ?? (axis == .horizontal ? .centerY : .leading)
    stack.distribution = .fill
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
}

@MainActor
func spokenRow(_ chip: NSView, _ words: NSTextField) -> NSStackView {
    let lines = NSView()
    lines.translatesAutoresizingMaskIntoConstraints = false
    let lineHeight = words.font.map { $0.ascender - $0.descender + $0.leading } ?? 0
    let offset = ((chip.intrinsicContentSize.height - lineHeight) / 2).rounded()
    pin(words, inside: lines, insets: NSEdgeInsets(top: max(0, offset), left: 0, bottom: 0, right: 0))
    chip.widthAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
    return stack([chip, lines], spacing: 10, alignment: .top)
}

@MainActor
func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
    let column = stack(views, axis: .vertical, spacing: spacing)
    for view in views { view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
    return column
}

@MainActor
func pin(_ view: NSView, inside parent: NSView, insets: NSEdgeInsets = NSEdgeInsetsZero) {
    view.translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(view)
    NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets.left),
        view.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -insets.right),
        view.topAnchor.constraint(equalTo: parent.topAnchor, constant: insets.top),
        view.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -insets.bottom),
    ])
}

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class GlyphView: NSView {
    var glyph: Glyph { didSet { needsDisplay = true } }
    var color: NSColor { didSet { needsDisplay = true } }
    let side: CGFloat

    init(_ glyph: Glyph, side: CGFloat = 18, color: NSColor = Theme.inkSoft) {
        self.glyph = glyph
        self.side = side
        self.color = color
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) { glyph.draw(in: bounds, color: color) }
}

class Surface: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    var ring: NSColor? { didSet { needsDisplay = true } }
    var ringWidth: CGFloat = 1 { didSet { needsDisplay = true } }
    var radius: CGFloat { didSet { needsDisplay = true } }

    init(fill: NSColor, radius: CGFloat, ring: NSColor? = nil) {
        self.fill = fill
        self.radius = radius
        self.ring = ring
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        bounds.fill(fill, radius: radius, ring: ring, ringWidth: ringWidth)
    }
}

class HoverControl: NSControl {
    private(set) var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            needsDisplay = true
            Motion.crossfade(self)
            hoverChanged()
        }
    }
    private lazy var holding = Press(self)
    var onPress: (() -> Void)?
    var refusesFocus = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        focusRingType = .exterior
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { isEnabled && !refusesFocus }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius).fill()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                       owner: self))
        super.updateTrackingAreas()
        if hovering, !Pointer.isOver(self) { hovering = false }
    }

    override func viewDidHide() {
        super.viewDidHide()
        hovering = false
    }

    func hoverChanged() {}

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    var opensOnPress: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if opensOnPress { press() } else { holding.begin() }
    }

    override func mouseDragged(with event: NSEvent) { holding.move(event) }
    override func mouseUp(with event: NSEvent) { if holding.ends(event), isEnabled { press() } }

    override func keyDown(with event: NSEvent) {
        if isEnabled, event.keyCode == 49 || event.keyCode == 36 { press() } else { super.keyDown(with: event) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        press()
        return true
    }

    override func isAccessibilityElement() -> Bool { true }

    func press() { onPress?() }

    override var isEnabled: Bool { didSet { needsDisplay = true } }
}

final class TileButton: HoverControl {
    enum Style { case plain, primary, remove, icon, danger, ghost }

    var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true; setAccessibilityLabel(title) } }
    var glyph: Glyph? { didSet { needsDisplay = true } }
    let style: Style
    let height: CGFloat
    private var ticking: Task<Void, Never>?

    init(_ title: String, glyph: Glyph? = nil, style: Style = .plain, height: CGFloat = Theme.controlHeight,
         action: @escaping () -> Void) {
        self.title = title
        self.glyph = glyph
        self.style = style
        self.height = height
        super.init(frame: .zero)
        onPress = action
        identifier = NSUserInterfaceItemIdentifier(title)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        if style == .icon || style == .danger { toolTip = title }
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    func showCopied() {
        glyph = .check
        ticking?.cancel()
        ticking = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
            self?.glyph = .copy
        }
    }

    private var labelFont: NSFont { Theme.font(Theme.textSize, .bold) }
    private var iconOnly: Bool { style == .icon || style == .danger }

    override var intrinsicContentSize: NSSize {
        if iconOnly { return NSSize(width: 30, height: 30) }
        let width = title.size(withAttributes: [.font: labelFont]).width
        let icon: CGFloat = glyph == nil ? 0 : 16 + 8
        return NSSize(width: ceil(width + icon + height * 0.76), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let live = isEnabled && hovering
        let fill: NSColor
        var ink = Theme.ink
        switch style {
        case .plain: fill = live ? Theme.tileHover : Theme.tile
        case .primary:
            fill = live ? Theme.accentHover : Theme.accent
            ink = Theme.onAccent
        case .remove:
            fill = live ? Theme.attention : Theme.tile
            ink = live ? .white : Theme.ink
        case .icon:
            fill = live ? Theme.tile : .clear
            ink = live ? Theme.ink : Theme.inkSoft
        case .danger:
            fill = live ? Theme.tile : .clear
            ink = live ? Theme.attention : Theme.inkSoft
        case .ghost:
            fill = live ? Theme.tile : .clear
        }
        let opacity: CGFloat = isEnabled ? 1 : (iconOnly ? 0.3 : 0.4)
        bounds.fill(fill.faded(opacity), radius: Theme.controlRadius)
        let color = ink.faded(opacity)
        if iconOnly, let glyph {
            glyph.draw(in: CGRect(x: (bounds.width - 16) / 2, y: (bounds.height - 16) / 2, width: 16, height: 16),
                       color: color)
            return
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: color]
        let size = title.size(withAttributes: attributes)
        let icon: CGFloat = glyph == nil ? 0 : 16 + 8
        var x = (bounds.width - size.width - icon) / 2
        if let glyph {
            glyph.draw(in: CGRect(x: x, y: (bounds.height - 16) / 2, width: 16, height: 16), color: color)
            x += icon
        }
        title.draw(at: CGPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

final class SwitchControl: HoverControl {
    var isOn: Bool { didSet { needsDisplay = true; setAccessibilityValue(isOn ? 1 : 0) } }

    init(_ label: String, isOn: Bool, toggled: @escaping (Bool) -> Void) {
        self.isOn = isOn
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(label)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        setAccessibilityLabel(label)
        setAccessibilityValue(isOn ? 1 : 0)
        onPress = { [weak self] in
            guard let self else { return }
            toggled(!self.isOn)
        }
        widthAnchor.constraint(equalToConstant: 42).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill() }

    override func draw(_ dirtyRect: NSRect) {
        bounds.fill(isOn ? Theme.accent : Theme.tileHover, radius: bounds.height / 2)
        let knob = CGRect(x: isOn ? bounds.maxX - 20 : 2, y: (bounds.height - 18) / 2, width: 18, height: 18)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        knob.fill(Theme.ink, radius: 9)
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class StatusView: NSView {
    private let dot = Surface(fill: Theme.accent, radius: 4.5)
    let label = text("", weight: .semibold, color: Theme.inkSoft)

    init(_ value: String, good: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 9).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 9).isActive = true
        pin(stack([dot, label], spacing: 8), inside: self)
        set(value, good: good)
    }

    required init?(coder: NSCoder) { nil }

    func set(_ value: String, good: Bool) {
        label.stringValue = value
        dot.fill = good ? Theme.accent : Theme.attention
    }
}

final class KeyTiles: NSView {
    init(_ keys: [String]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let tiles = keys.map { key -> NSView in
            let tile = Surface(fill: Theme.tile, radius: Theme.controlRadius, ring: Theme.selectionRing)
            let label = text(key, size: 14, color: Theme.ink)
            label.font = Theme.mono(14)
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            tile.addSubview(label)
            NSLayoutConstraint.activate([
                tile.heightAnchor.constraint(equalToConstant: 28),
                tile.widthAnchor.constraint(greaterThanOrEqualToConstant: 28),
                label.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
                label.leadingAnchor.constraint(greaterThanOrEqualTo: tile.leadingAnchor, constant: 6),
            ])
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            return tile
        }
        pin(stack(tiles, spacing: 5), inside: self)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(keys.joined(separator: " "))
    }

    required init?(coder: NSCoder) { nil }
}

final class SettingsRow: Surface {
    let content: NSStackView
    let titleLabel: NSTextField
    let detailLabel: NSTextField?

    init(glyph: Glyph? = nil, title: String, detail: String? = nil, trailing: [NSView] = [],
         padding: NSEdgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)) {
        let heading = text(title, weight: .semibold)
        titleLabel = heading
        detailLabel = detail.map { text($0, size: 12.5, color: Theme.inkFaint) }
        var label: NSView = heading
        if let detailLabel { label = stack([heading, detailLabel], axis: .vertical, spacing: 2) }
        let leading = stack((glyph.map { [GlyphView($0)] } ?? []) + [label], spacing: 12)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        content = stack([leading, spacer] + trailing, spacing: 14)
        super.init(fill: Theme.card, radius: Theme.cardRadius, ring: Theme.cardRing)
        pin(content, inside: self, insets: padding)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 58).isActive = true
        setAccessibilityElement(false)
        identifier = NSUserInterfaceItemIdentifier("row " + title)
    }

    required init?(coder: NSCoder) { nil }
}

final class NoticeBox: Surface {
    let label: NSTextField

    init(_ message: String, glyph: Glyph = .alert, trailing: [NSView] = []) {
        label = NSTextField(wrappingLabelWithString: message)
        label.font = Theme.font(Theme.textSize - 1.5)
        label.textColor = Theme.attentionInk
        label.setAccessibilityRole(.staticText)
        super.init(fill: Theme.attentionFill, radius: Theme.controlRadius)
        let icon = GlyphView(glyph, color: Theme.attentionInk)
        let row = stack([icon, label] + trailing, spacing: 10, alignment: trailing.isEmpty ? .top : .centerY)
        pin(row, inside: self, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
    }

    required init?(coder: NSCoder) { nil }
}

@MainActor
func caption(_ string: String) -> NSView {
    let label = text(string, size: 13, weight: .semibold, color: Theme.inkFaint)
    let holder = NSView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    pin(label, inside: holder, insets: NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8))
    return holder
}

@MainActor
func group(_ title: String?, _ rows: [NSView]) -> NSStackView {
    column((title.map { [caption($0)] } ?? []) + [column(rows, spacing: 8)], spacing: 9)
}

@MainActor
func heading(_ string: String) -> NSTextField {
    let label = NSTextField(labelWithAttributedString: NSAttributedString(string: string, attributes: [
        .font: Theme.font(32, .medium), .foregroundColor: Theme.ink, .kern: -1.12,
    ]))
    label.setAccessibilityRole(.staticText)
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
}

@MainActor
func page(_ title: String, trailing: NSView? = nil, _ groups: [NSView]) -> NSStackView {
    let top: NSView
    if let trailing {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        top = stack([heading(title), spacer, trailing], spacing: 16)
    } else {
        top = heading(title)
    }
    let page = column([top, column(groups, spacing: 28)], spacing: 28)
    page.identifier = NSUserInterfaceItemIdentifier("page " + title)
    return page
}

final class Toast: Surface {
    static let brief = Duration.seconds(2)

    private let message = text("", weight: .semibold)
    private let icon = GlyphView(.alert, color: Theme.attentionInk)
    private var perform: (() -> Void)?
    private var timer: Task<Void, Never>?
    private let button = TileButton("Undo", height: 30) {}
    let undo = TileButton("Undo", height: 30) {}
    private let close = TileButton("Dismiss", glyph: .cross, style: .icon) {}
    private let digits = CountdownLabel()
    private var countdown: Countdown?
    private var hover: HoverWatch?
    private lazy var fader = Fader(self)

    init() {
        super.init(fill: Theme.dockBackground.withAlphaComponent(0.96), radius: Theme.controlRadius + 6, ring: Theme.selectionRing)
        message.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        message.widthAnchor.constraint(lessThanOrEqualToConstant: 340).isActive = true
        message.lineBreakMode = .byWordWrapping
        message.maximumNumberOfLines = 3
        button.onPress = { [weak self] in self?.runUndo() }
        close.onPress = { [weak self] in self?.dismiss() }
        icon.isHidden = true
        undo.isHidden = true
        pin(stack([icon, message, stack([button, undo], spacing: 8), digits, close], spacing: 14), inside: self,
            insets: NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 12))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Undo")
        hover = HoverWatch(self) { [weak self] in self?.digits.hold($0) }
        _ = fader
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { fader.shown ? super.hitTest(point) : nil }

    var visibleText: String? { fader.shown ? message.stringValue : nil }

    var actionTitle: String? { !fader.shown || button.isHidden ? nil : button.title }

    var countdownText: String? { fader.shown ? digits.shown : nil }

    func show(_ text: String, undo: @escaping () -> Void) {
        show(text, action: "Undo", countdown: Countdown {}, perform: undo)
    }

    func show(_ text: String, action: String?, countdown: Countdown?, perform: (() -> Void)?) {
        show(text, action: action, lasts: nil, perform: perform)
        guard let countdown else { return }
        close.isHidden = true
        self.countdown = countdown
        digits.ended = { [weak self] in self?.dismiss() }
        digits.follow(countdown)
    }

    func show(_ text: String, action: String?, alert: Bool = false, lasts: Duration?, perform: (() -> Void)?,
              undo: (() -> Void)? = nil) {
        message.stringValue = text
        message.textColor = alert ? Theme.attentionInk : Theme.ink
        icon.isHidden = !alert
        button.title = action ?? ""
        button.identifier = NSUserInterfaceItemIdentifier(action ?? "")
        button.isHidden = action == nil
        close.isHidden = lasts != nil
        countdown = nil
        digits.follow(nil)
        setAccessibilityLabel(action ?? text)
        self.perform = perform
        self.undo.isHidden = undo == nil
        self.undo.onPress = { [weak self] in
            self?.dismiss()
            undo?()
        }
        fader.set(true)
        timer?.cancel()
        timer = nil
        guard let lasts else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: lasts) } catch { return }
            self?.dismiss()
        }
    }

    func reword(_ text: String) { message.stringValue = text }

    func dismiss() {
        timer?.cancel()
        timer = nil
        perform = nil
        countdown = nil
        digits.release()
        fader.set(false)
    }

    func runUndo() {
        let perform = perform
        dismiss()
        perform?()
    }
}
