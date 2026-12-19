import AppKit

struct DropdownOption: Equatable {
    let value: String
    let label: String
}

struct DropdownGroup: Equatable {
    var title: String?
    var options: [DropdownOption]
}

class Dropdown: HoverControl {
    var groups: [DropdownGroup] = [] {
        didSet { if groups != oldValue { refresh() } }
    }
    var selection: String? {
        didSet { if selection != oldValue { refresh() } }
    }
    var placeholder = ""
    var picked: ((String) -> Void)?
    let height: CGFloat
    private let fixedWidth: CGFloat?
    private let checks: Bool
    private(set) var panel: NSPanel?
    private var list: DropdownList?
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var typed = ""
    private var typedAt = Date.distantPast

    init(_ label: String, width: CGFloat? = nil, height: CGFloat = Theme.controlHeight, checks: Bool = true) {
        fixedWidth = width
        self.height = height
        self.checks = checks
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(label)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(label)
        onPress = { [weak self] in self?.toggle() }
        heightAnchor.constraint(equalToConstant: height).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    override var opensOnPress: Bool { true }

    var options: [DropdownOption] { groups.flatMap(\.options) }
    var isOpen: Bool { panel != nil }
    var shownLabel: String { options.first { $0.value == selection }?.label ?? placeholder }

    private var labelFont: NSFont { Theme.font(Theme.textSize, .semibold) }

    override var intrinsicContentSize: NSSize {
        if let fixedWidth { return NSSize(width: fixedWidth, height: height) }
        let width = shownLabel.size(withAttributes: [.font: labelFont]).width + 12 + 10 + 14 + 10
        return NSSize(width: min(280, max(200, ceil(width))), height: height)
    }

    func refresh() {
        isEnabled = !options.isEmpty
        setAccessibilityValue(shownLabel)
        invalidateIntrinsicContentSize()
        needsDisplay = true
        list?.update(groups: groups, selection: selection)
    }

    override func draw(_ dirtyRect: NSRect) {
        let opacity: CGFloat = isEnabled ? 1 : 0.42
        if isOpen {
            let glow = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: Theme.controlRadius,
                                    yRadius: Theme.controlRadius)
            glow.lineWidth = 3
            Theme.glow.setStroke()
            glow.stroke()
        }
        bounds.fill((isEnabled && (hovering || isOpen) ? Theme.tileHover : Theme.tile).faded(opacity),
                    radius: Theme.controlRadius)
        let current = options.first { $0.value == selection }
        let color = (current == nil ? Theme.inkFaint : Theme.ink).faded(opacity)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: color, .paragraphStyle: style]
        let height = shownLabel.size(withAttributes: attributes).height
        shownLabel.draw(in: CGRect(x: 12, y: (bounds.height - height) / 2, width: bounds.width - 12 - 10 - 14 - 10,
                                   height: height), withAttributes: attributes)
        Glyph.chevrons.draw(in: CGRect(x: bounds.maxX - 10 - 14, y: (bounds.height - 14) / 2, width: 14, height: 14),
                            color: Theme.ink.faded(0.6 * opacity))
    }

    func toggle() {
        if isOpen { close() } else { open() }
    }

    func open() {
        guard isEnabled, !isOpen, let window else { return }
        let list = DropdownList(groups: groups, selection: selection, checks: checks, minimumWidth: bounds.width) { [weak self] value in
            self?.choose(value)
        }
        let content = window.contentLayoutRect
        let box = convert(bounds, to: nil)
        let top = content.maxY - 10
        let bottom = content.minY + 10
        let below = box.minY - 6 - bottom
        let above = top - box.maxY - 6
        let full = list.fittingSize
        let up = full.height > below && above > below
        let height = min(full.height, up ? above : below)
        let width = min(full.width, content.width - 20)
        let x = max(content.minX + 10, min(box.minX, content.maxX - 10 - width))
        let y = up ? box.maxY + 6 : box.minY - 6 - height
        let frame = window.convertToScreen(CGRect(x: x, y: y, width: width, height: height))
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                            defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.appearance = window.appearance
        panel.level = window.level
        panel.sharingType = window.sharingType
        panel.contentView = list.scrolled(height: height)
        self.panel = panel
        self.list = list
        window.addChildWindow(panel, ordered: .above)
        window.makeFirstResponder(self)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window !== self.panel else { return }
                if event.window === self.window, self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    return
                }
                self.close()
            }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        needsDisplay = true
        setAccessibilityExpanded(true)
    }

    func close() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        list = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        needsDisplay = true
        setAccessibilityExpanded(false)
    }

    func choose(_ value: String) {
        close()
        guard options.contains(where: { $0.value == value }) else { return }
        selection = value
        picked?(value)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { close() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard isEnabled, !options.isEmpty, modifiers.isEmpty else { return super.keyDown(with: event) }
        let letter = event.characters.flatMap { $0.count == 1 && !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } ? $0 : nil }
        guard let list else {
            if [125, 126, 36, 49].contains(event.keyCode) || letter != nil {
                open()
                if let letter, letter != " " { type(letter) }
            } else {
                super.keyDown(with: event)
            }
            return
        }
        switch event.keyCode {
        case 53: close()
        case 48: close(); super.keyDown(with: event)
        case 36, 76: list.pickHighlighted()
        case 49 where typed.isEmpty: list.pickHighlighted()
        case 125: list.move(by: 1)
        case 126: list.move(by: -1)
        case 115: list.highlight(0)
        case 119: list.highlight(list.count - 1)
        default:
            if let letter { type(letter) } else { super.keyDown(with: event) }
        }
    }

    private func type(_ letter: String) {
        guard let list else { return }
        if Date().timeIntervalSince(typedAt) > 0.7 { typed = "" }
        typedAt = Date()
        typed += letter.lowercased()
        let labels = options.map { $0.label.lowercased() }
        let from = typed.count == 1 ? list.highlighted + 1 : list.highlighted
        let order = labels.indices.map { (from + $0) % labels.count }
        if let hit = order.first(where: { labels[$0].hasPrefix(typed) })
            ?? order.first(where: { labels[$0].contains(" " + typed) }) {
            list.highlight(hit)
        }
    }
}

final class DropdownList: FlippedView {
    private var groups: [DropdownGroup]
    private var selection: String?
    private let minimumWidth: CGFloat
    private let textInset: CGFloat
    private let pick: (String) -> Void
    private(set) var highlighted = 0
    private var rows: [(rect: CGRect, option: DropdownOption?, title: String?)] = []
    private let padding: CGFloat = 6
    private let optionHeight: CGFloat = 34

    init(groups: [DropdownGroup], selection: String?, checks: Bool, minimumWidth: CGFloat, pick: @escaping (String) -> Void) {
        self.groups = groups
        self.selection = selection
        self.minimumWidth = minimumWidth
        textInset = checks ? 10 + 14 + 8 : 12
        self.pick = pick
        super.init(frame: .zero)
        layoutRows()
        highlighted = max(0, options.firstIndex { $0.value == selection } ?? 0)
        setAccessibilityRole(.list)
    }

    required init?(coder: NSCoder) { nil }

    var options: [DropdownOption] { groups.flatMap(\.options) }
    var count: Int { options.count }

    private var optionFont: NSFont { Theme.font(Theme.textSize, .medium) }
    private var chosenFont: NSFont { Theme.font(Theme.textSize, .bold) }
    private var groupFont: NSFont { Theme.font(12, .semibold) }

    func update(groups: [DropdownGroup], selection: String?) {
        self.groups = groups
        self.selection = selection
        highlighted = min(highlighted, max(0, count - 1))
        layoutRows()
        needsDisplay = true
    }

    private func layoutRows() {
        rows = []
        var y = padding
        var width = minimumWidth
        for (index, group) in groups.enumerated() {
            if index > 0 { y += 4 }
            if let title = group.title {
                rows.append((CGRect(x: 0, y: y, width: 0, height: 9 + 15 + 5), nil, title))
                width = max(width, title.size(withAttributes: [.font: groupFont]).width + 32 + 14 + padding * 2)
                y += 9 + 15 + 5
            }
            for option in group.options {
                rows.append((CGRect(x: 0, y: y, width: 0, height: optionHeight), option, nil))
                width = max(width, option.label.size(withAttributes: [.font: chosenFont]).width + textInset + 16 + padding * 2)
                y += optionHeight
            }
        }
        let size = CGSize(width: ceil(width), height: y + padding)
        rows = rows.map { (CGRect(x: padding, y: $0.rect.minY, width: size.width - padding * 2, height: $0.rect.height),
                           $0.option, $0.title) }
        setFrameSize(size)
    }

    override var fittingSize: NSSize { frame.size }
    override var intrinsicContentSize: NSSize { frame.size }

    func scrolled(height: CGFloat) -> NSView {
        let holder = Surface(fill: Theme.popover, radius: Theme.popoverRadius, ring: Theme.popoverRing)
        holder.translatesAutoresizingMaskIntoConstraints = true
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: frame.width, height: height))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = frame.height > height
        scroll.autoresizingMask = [.width, .height]
        scroll.documentView = self
        holder.frame = scroll.frame
        holder.addSubview(scroll)
        scrollToVisible(rows.first { $0.option?.value == selection }?.rect ?? .zero)
        return holder
    }

    func move(by step: Int) { highlight(highlighted + step) }

    func highlight(_ index: Int) {
        guard count > 0 else { return }
        highlighted = min(count - 1, max(0, index))
        if let rect = rows.filter({ $0.option != nil })[safe: highlighted]?.rect { scrollToVisible(rect.insetBy(dx: 0, dy: -6)) }
        needsDisplay = true
    }

    func pickHighlighted() {
        guard let option = options[safe: highlighted] else { return }
        pick(option.value)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved, .activeAlways], owner: self))
        super.updateTrackingAreas()
    }

    private func optionIndex(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        let options = rows.filter { $0.option != nil }
        return options.firstIndex { $0.rect.contains(point) }
    }

    override func mouseMoved(with event: NSEvent) {
        if let index = optionIndex(at: event), index != highlighted { highlight(index) }
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if let index = optionIndex(at: event) { highlighted = index; pickHighlighted() }
    }

    override func draw(_ dirtyRect: NSRect) {
        var index = 0
        for row in rows {
            if let title = row.title {
                title.draw(at: CGPoint(x: row.rect.minX + 32 - padding, y: row.rect.minY + 9),
                           withAttributes: [.font: groupFont, .foregroundColor: Theme.inkFaint])
                continue
            }
            guard let option = row.option else { continue }
            let on = index == highlighted
            if on { row.rect.fill(Theme.tileHover, radius: Theme.controlRadius) }
            let chosen = option.value == selection
            if chosen {
                Glyph.check.draw(in: CGRect(x: row.rect.minX + 10, y: row.rect.midY - 7, width: 14, height: 14),
                                 color: on ? Theme.ink : Theme.accent, stroke: 2.6)
            }
            let attributes: [NSAttributedString.Key: Any] = [.font: chosen ? chosenFont : optionFont,
                                                             .foregroundColor: Theme.ink]
            let size = option.label.size(withAttributes: attributes)
            option.label.draw(at: CGPoint(x: row.rect.minX + textInset, y: row.rect.midY - size.height / 2),
                              withAttributes: attributes)
            index += 1
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
