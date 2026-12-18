import AppKit

enum PickMode: String { case screen, window, region }

final class SegmentButton: DockButton {
    var glyph: Glyph? { didSet { needsDisplay = true } }

    init(_ label: String, glyph: Glyph?, action: @escaping () -> Void) {
        self.glyph = glyph
        super.init(label, caption: label, action: action)
    }

    required init?(coder: NSCoder) { nil }

    private static let font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)

    override var intrinsicContentSize: NSSize {
        let width = ceil(label.size(withAttributes: [.font: Self.font]).width)
        return NSSize(width: width + (glyph == nil ? 24 : 50), height: 37)
    }

    override func draw(_ dirtyRect: NSRect) {
        let opacity: CGFloat = isEnabled ? 1 : 0.35
        if selected { bounds.fill(Theme.dockOn.faded(opacity), radius: Theme.controlRadius) }
        let ink = (selected ? Theme.accent : Theme.inkSoft).faded(opacity)
        var x: CGFloat = 12
        if let glyph {
            glyph.draw(in: CGRect(x: x, y: (bounds.height - 18) / 2, width: 18, height: 18), color: ink)
            x += 26
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: ink]
        let size = label.size(withAttributes: attributes)
        label.draw(at: CGPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

@MainActor
final class PickerDock {
    let view: NSView
    let screen: SegmentButton
    let window: SegmentButton
    let region: SegmentButton
    let screenshots: SegmentButton
    let video: SegmentButton
    let voice: SegmentButton
    let start: ToolbarButton
    private let voiceGroup: [NSView]
    private let notice = NoticePill()

    init(select: @escaping (PickMode) -> Void, setVideo: @escaping (Bool) -> Void, toggleVoice: @escaping () -> Void,
         begin: @escaping () -> Void, cancel: @escaping () -> Void) {
        window = SegmentButton("Window", glyph: .appWindow) { select(.window) }
        region = SegmentButton("Region", glyph: .scan) { select(.region) }
        screen = SegmentButton("Screen", glyph: .display) { select(.screen) }
        screenshots = SegmentButton("Screenshots", glyph: .captures) { setVideo(false) }
        video = SegmentButton("Video", glyph: .video) { setVideo(true) }
        voice = SegmentButton("Voice", glyph: .micOff, action: toggleVoice)
        start = ToolbarButton("Start", go: true, title: "Start", action: begin)
        start.toolTip = "Start · Return"
        let close = ToolbarButton("Cancel", glyph: .cross, action: cancel)
        close.toolTip = "Cancel · Esc"
        let voiceDivider = toolbarDivider()
        voiceGroup = [voice, voiceDivider]
        let row = horizontal([window, region, screen, toolbarDivider(), screenshots, video, toolbarDivider(), voice,
                              voiceDivider, start, close])
        let bar = Frost(row, radius: Theme.toolbarRadius, insets: NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6))
        let stack = NSStackView(views: [notice, bar])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.distribution = .fill
        stack.spacing = 10
        view = stack
    }

    var noticeText: String? { notice.text }
    var noticeActions: [String] { notice.actionTitles }

    func update(mode: PickMode, hasTarget: Bool, recordsVideo: Bool, recordsVoice: Bool, voiceAvailable: Bool,
                busy: Bool, notice: Notice?) {
        window.selected = mode == .window
        region.selected = mode == .region
        screen.selected = mode == .screen
        screenshots.selected = !recordsVideo
        video.selected = recordsVideo
        for view in voiceGroup { view.isHidden = !voiceAvailable }
        voice.selected = recordsVoice
        voice.setAccessibilityValue(recordsVoice ? 1 : 0)
        voice.glyph = recordsVoice ? .mic : .micOff
        start.isEnabled = !busy && hasTarget
        self.notice.show(notice)
        for button in [window, region, screen, screenshots, video, voice] { button.needsDisplay = true }
        start.needsDisplay = true
    }
}

final class SelectionView: NSView {
    private(set) var mode: PickMode
    var windows: [WindowChoice] { didSet { needsDisplay = true } }
    var dims = true { didSet { needsDisplay = true } }
    private let displays: [DisplayArea]
    private let report: (CaptureTarget?, PickMode, String?) -> Void
    private let globalFrame: CGRect
    private(set) var highlight: CGRect?
    private(set) var label: String?
    private var hover: CGRect?
    private var dragStart: (point: CGPoint, display: DisplayArea)?
    private var dragged = false

    init(mode: PickMode, displays: [DisplayArea], windows: [WindowChoice], globalFrame: CGRect,
         report: @escaping (CaptureTarget?, PickMode, String?) -> Void) {
        self.mode = mode
        self.displays = displays
        self.windows = windows
        self.report = report
        self.globalFrame = globalFrame
        super.init(frame: CGRect(origin: .zero, size: globalFrame.size))
        setAccessibilityLabel("Select a window or drag a region")
    }

    required init?(coder: NSCoder) { nil }

    func show(_ rect: CGRect?, mode: PickMode, label: String?) {
        self.mode = mode
        highlight = rect
        self.label = label
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved, .activeAlways],
                                       owner: self))
        super.updateTrackingAreas()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseMoved(with event: NSEvent) {
        let next = windows.first { $0.frame.contains(position(event)) }?.frame
        if next != hover {
            hover = next
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = position(event)
        dragged = false
        guard let display = displays.first(where: { $0.frame.contains(point) }) else { return }
        dragStart = (point, display)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        let point = position(event)
        if !dragged, hypot(point.x - dragStart.point.x, point.y - dragStart.point.y) < 4 { return }
        dragged = true
        updateRegion(to: point)
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        let point = position(event)
        if dragged {
            updateRegion(to: point)
            return
        }
        pick(at: point)
    }

    func pick(at point: CGPoint) {
        if let window = windows.first(where: { $0.frame.contains(point) }) {
            choose(.window(window.id, owner: window.owner), rect: window.frame, mode: .window, label: window.app)
        } else if let display = displays.first(where: { $0.frame.contains(point) }) {
            choose(.display(display.id, region: nil), rect: display.frame, mode: .screen, label: display.name)
        }
    }

    func drag(from start: CGPoint, to end: CGPoint) {
        guard let display = displays.first(where: { $0.frame.contains(start) }) else { return }
        dragStart = (start, display)
        dragged = true
        updateRegion(to: end)
        dragStart = nil
    }

    private func choose(_ target: CaptureTarget?, rect: CGRect?, mode: PickMode, label: String?) {
        show(rect, mode: mode, label: label)
        report(target, mode, label)
    }

    private func position(_ event: NSEvent) -> CGPoint {
        CGPoint(x: event.locationInWindow.x + globalFrame.minX, y: event.locationInWindow.y + globalFrame.minY)
    }

    private func updateRegion(to point: CGPoint) {
        guard let dragStart else { return }
        let start = dragStart.point
        let rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(start.x - point.x),
                          height: abs(start.y - point.y)).intersection(dragStart.display.frame)
        choose(rect.isEmpty ? nil : .display(dragStart.display.id, region: rect), rect: rect.isEmpty ? nil : rect,
               mode: .region, label: rect.isEmpty ? nil : "Region")
    }

    override func draw(_ dirtyRect: NSRect) {
        let frame = highlight?.offsetBy(dx: -globalFrame.minX, dy: -globalFrame.minY)
        if dims {
            let dim = NSBezierPath(rect: bounds)
            if let frame {
                dim.appendRect(frame)
                dim.windingRule = .evenOdd
            }
            NSColor.black.withAlphaComponent(0.45).setFill()
            dim.fill()
        }
        if let hover, hover != highlight {
            let path = NSBezierPath(rect: hover.offsetBy(dx: -globalFrame.minX, dy: -globalFrame.minY).insetBy(dx: 1, dy: 1))
            path.lineWidth = 1
            NSColor.white.withAlphaComponent(0.5).setStroke()
            path.stroke()
        }
        guard let frame else { return }
        let ring = NSBezierPath(rect: frame.insetBy(dx: -1, dy: -1))
        ring.lineWidth = 2
        NSColor.white.setStroke()
        ring.stroke()
        if let label { drawLabel(label, above: frame) }
    }

    private func drawLabel(_ name: String, above frame: CGRect) {
        let strong: [NSAttributedString.Key: Any] = [.font: Theme.font(12.5, .semibold), .foregroundColor: Theme.ink]
        let soft: [NSAttributedString.Key: Any] = [.font: Theme.font(12.5), .foregroundColor: Theme.inkSoft]
        let tail = lastUsed ? "Last used" : ""
        let nameSize = name.size(withAttributes: strong)
        let tailSize = tail.size(withAttributes: soft)
        let width = nameSize.width + (tail.isEmpty ? 0 : tailSize.width + 17) + 20
        let y = min(frame.maxY + 6, bounds.height - 30)
        let pill = CGRect(x: max(4, frame.minX), y: y, width: width, height: 24)
        pill.fill(Theme.popover, radius: 7, ring: Theme.popoverRing)
        name.draw(at: CGPoint(x: pill.minX + 10, y: pill.midY - nameSize.height / 2), withAttributes: strong)
        guard !tail.isEmpty else { return }
        let bar = CGRect(x: pill.minX + 10 + nameSize.width + 8, y: pill.minY + 6, width: 1, height: 12)
        bar.fill(Theme.dockLine, radius: 0)
        tail.draw(at: CGPoint(x: bar.maxX + 8, y: pill.midY - tailSize.height / 2), withAttributes: soft)
    }

    var lastUsed = false { didSet { needsDisplay = true } }
}
