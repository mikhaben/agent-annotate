import AppKit

enum DockTheme {
    static let background = NSColor(srgbRed: 0.106, green: 0.106, blue: 0.118, alpha: 0.97)
    static let white = NSColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1)
    static let outline = NSColor.white.withAlphaComponent(0.10)
}

class DockButton: NSButton {
    let label: String
    var symbol: String? { didSet { needsDisplay = true } }
    var caption: String? { didSet { needsDisplay = true } }
    var badge: Int = 0 { didSet { needsDisplay = true } }
    var selected = false {
        didSet {
            setAccessibilityValue(selected ? 1 : 0)
            needsDisplay = true
        }
    }

    private let prominent: Bool
    private let actionBlock: () -> Void
    private var hover = false

    init(_ label: String, symbol: String? = nil, caption: String? = nil, prominent: Bool = false,
         action: @escaping () -> Void) {
        self.label = label
        self.symbol = symbol
        self.caption = caption
        self.prominent = prominent
        self.actionBlock = action
        super.init(frame: .zero)
        isBordered = false
        identifier = NSUserInterfaceItemIdentifier(label)
        setAccessibilityLabel(label)
        toolTip = label
        target = self
        self.action = #selector(invoke)
        focusRingType = .default
    }

    required init?(coder: NSCoder) { nil }

    private var captionFont: NSFont { .systemFont(ofSize: 13, weight: .medium) }

    override var intrinsicContentSize: NSSize {
        let size = (caption ?? "").size(withAttributes: [.font: captionFont])
        return NSSize(width: caption == nil ? 37 : ceil(size.width) + 26 + (symbol == nil ? 0 : 25),
                      height: 37)
    }

    override func updateTrackingAreas() {
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited,
                                                              .activeAlways], owner: self))
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let tint = prominent ? Theme.onAccent : selected ? Theme.accent : DockTheme.white
        let background = prominent ? Theme.accent : selected ? Theme.dockOn
            : hover && isEnabled ? DockTheme.outline : .clear
        background.withAlphaComponent(isEnabled ? background.alphaComponent : background.alphaComponent * 0.35).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()

        let color = tint.withAlphaComponent(isEnabled ? 1 : 0.32)
        let attributes: [NSAttributedString.Key: Any] = [.font: captionFont, .foregroundColor: color]
        let textSize = (caption ?? "").size(withAttributes: attributes)
        let iconWidth: CGFloat = symbol == nil ? 0 : 20
        let gap: CGFloat = symbol == nil || caption == nil ? 0 : 6
        let x = (bounds.width - iconWidth - gap - textSize.width) / 2
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium).applying(.init(paletteColors: [color]))) {
            image.draw(in: CGRect(x: x, y: (bounds.height - 20) / 2, width: 20, height: 20),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if let caption {
            caption.draw(at: CGPoint(x: x + iconWidth + gap, y: (bounds.height - textSize.height) / 2),
                         withAttributes: attributes)
        }
        if badge > 0 {
            let text = String(badge)
            let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold)
            let badgeAttributes: [NSAttributedString.Key: Any] = [.font: badgeFont, .foregroundColor: NSColor.white]
            let size = text.size(withAttributes: badgeAttributes)
            let width = max(15, size.width + 5)
            let rect = CGRect(x: bounds.maxX - width - 1, y: bounds.maxY - 15, width: width, height: 14)
            NSColor(srgbRed: 0.93, green: 0.17, blue: 0.24, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                      withAttributes: badgeAttributes)
        }
    }

    @objc private func invoke() { actionBlock() }
}

final class DockSurface: NSView {
    init(_ content: NSView, padding: CGFloat = 6) {
        super.init(frame: .zero)
        let edge = NSStackView(views: [content])
        edge.distribution = .fill
        edge.edgeInsets = NSEdgeInsets(top: padding, left: padding, bottom: padding, right: padding)
        edge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(edge)
        NSLayoutConstraint.activate([
            edge.leadingAnchor.constraint(equalTo: leadingAnchor),
            edge.trailingAnchor.constraint(equalTo: trailingAnchor),
            edge.topAnchor.constraint(equalTo: topAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 16, yRadius: 16)
        DockTheme.background.setFill()
        path.fill()
        DockTheme.outline.setStroke()
        path.stroke()
    }
}

@MainActor
func horizontal(_ views: [NSView], spacing: CGFloat = 3) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.distribution = .fill
    stack.spacing = spacing
    stack.alignment = .centerY
    return stack
}

@MainActor
func divider() -> NSView {
    let spacer = NSView()
    spacer.translatesAutoresizingMaskIntoConstraints = false
    spacer.widthAnchor.constraint(equalToConstant: 9).isActive = true
    spacer.heightAnchor.constraint(equalToConstant: 20).isActive = true
    let line = NSView(frame: CGRect(x: 4, y: 0, width: 1, height: 20))
    line.wantsLayer = true
    line.layer?.backgroundColor = DockTheme.outline.cgColor
    spacer.addSubview(line)
    return spacer
}

enum DockAction {
    case tool(InkTool)
    case undo, redo, clear, review, pause, finish, cancel
}

@MainActor
final class RecordingDock {
    let view: NSView
    private let tools: [ToolbarButton]
    private let undo: ToolbarButton
    private let redo: ToolbarButton
    private let clear: ToolbarButton
    private let review: ToolbarButton
    private let pause: ToolbarButton
    private let finish: ToolbarButton
    private let badge = BadgeView()
    private let notice = NoticePill()

    init(action: @escaping (DockAction) -> Void) {
        tools = InkTool.allCases.map { tool in
            ToolbarButton(tool.name, glyph: tool.glyph) { action(.tool(tool)) }
        }
        undo = ToolbarButton("Undo", glyph: .undo) { action(.undo) }
        redo = ToolbarButton("Redo", glyph: .redo) { action(.redo) }
        clear = ToolbarButton("Clear marks", glyph: .trash) { action(.clear) }
        review = ToolbarButton("Review captures", glyph: .captures) { action(.review) }
        pause = ToolbarButton("Pause", glyph: .pause) { action(.pause) }
        finish = ToolbarButton("Copy capture", glyph: .check, go: true) { action(.finish) }
        let cancel = ToolbarButton("Cancel", glyph: .cross) { action(.cancel) }
        let buttons = horizontal(tools + [toolbarDivider(), undo, redo, clear, toolbarDivider(), review]
                                 + [toolbarDivider(), pause, cancel, finish])
        let toolbar = Frost(buttons, radius: Theme.toolbarRadius, insets: NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6))
        toolbar.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: review.topAnchor, constant: -5),
            badge.trailingAnchor.constraint(equalTo: review.trailingAnchor, constant: 5),
        ])
        let stack = NSStackView(views: [notice, toolbar])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.distribution = .fill
        stack.spacing = 10
        notice.widthAnchor.constraint(lessThanOrEqualTo: toolbar.widthAnchor).isActive = true
        view = stack
    }

    var noticeText: String? { notice.text }
    var noticeKind: NoticePill.Kind { notice.kind }

    func setShortcuts(_ shortcuts: Shortcuts) {
        func tip(_ command: Command) -> String {
            shortcuts.combo(command).map { "\(command.name) (\($0.label))" } ?? command.name
        }
        for (tool, button) in zip(InkTool.allCases, tools) {
            if let command = Command.allCases.first(where: { $0.tool == tool }) { button.toolTip = tip(command) }
        }
        undo.toolTip = tip(.undo)
        redo.toolTip = tip(.redo)
        finish.toolTip = tip(.copy)
    }

    func update(_ session: CaptureSession, savingVideo: Bool = false, notice: String? = nil,
                kind: NoticePill.Kind = .info, voice: Bool = false) {
        self.notice.show(notice, kind: kind)
        let recording = session.phase == .recording
        for (index, button) in tools.enumerated() {
            button.selected = session.tool?.rawValue == index
            button.isEnabled = recording && !session.savingMark
            button.needsDisplay = true
        }
        undo.isEnabled = session.marks.canUndo && !session.savingMark
        redo.isEnabled = session.marks.canRedo && !session.savingMark
        clear.isEnabled = session.marks.count > 0 && !session.savingMark
        badge.count = session.marks.count
        review.isEnabled = !session.savingMark
        review.needsDisplay = true
        finish.isEnabled = !savingVideo && (session.marks.count > 0 || session.savingMark || !session.text.isEmpty || voice)
        pause.glyph = recording ? .pause : .play
        pause.selected = !recording
        pause.setAccessibilityLabel(recording ? "Pause" : "Resume recording")
        pause.toolTip = recording ? "Pause" : "Resume recording"
        for button in [undo, redo, clear, finish] { button.needsDisplay = true }
    }
}

final class OverlayPanel: NSPanel {
    var shortcut: ((NSEvent) -> Bool)?
    var allowsKey = true

    init(frame: CGRect = .zero) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                   defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, shortcut?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        shortcut?(event) == true || super.performKeyEquivalent(with: event)
    }
}

final class InkView: NSView {
    var marks: [InkMark] = []
    var start: ((CGPoint) -> Void)?
    var move: ((CGPoint) -> Void)?
    var end: ((CGPoint) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        if let context = NSGraphicsContext.current?.cgContext { InkDrawing.draw(marks, in: context) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) { start?(convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { move?(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) { end?(convert(event.locationInWindow, from: nil)) }
}

@MainActor
final class DrawingOverlay {
    let panel: OverlayPanel
    let canvas: InkView

    init(session: CaptureSession, validateStart: @escaping () -> Bool) {
        panel = OverlayPanel(frame: session.frame)
        panel.allowsKey = false
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        canvas = InkView(frame: CGRect(origin: .zero, size: session.frame.size))
        canvas.autoresizingMask = [.width, .height]
        canvas.start = { [weak session] point in
            if validateStart() { session?.begin(at: point) }
        }
        canvas.move = { [weak session] point in session?.drag(to: point) }
        canvas.end = { [weak session] point in session?.end(at: point) }
        panel.contentView = canvas
    }

    func update(_ session: CaptureSession) {
        panel.ignoresMouseEvents = !session.capturesPointer
        panel.backgroundColor = session.capturesPointer ? NSColor.black.withAlphaComponent(0.02) : .clear
        if panel.frame != session.frame { panel.setFrame(session.frame, display: true) }
        canvas.marks = session.visibleMarks
        canvas.needsDisplay = true
    }
}
