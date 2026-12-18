import AppKit

enum DockAction {
    case tool(InkTool?)
    case undo, redo, pause, finish, cancel, viewer
}

struct DockState {
    var video = false
    var videoSeconds = 0
    var voice = false
    var level: Float = 0
    var notice: Notice?
    var busy = false
}

final class CaptureStackButton: DockButton {
    var thumbnails: [NSImage] = [] { didSet { needsDisplay = true } }
    var count = 0 {
        didSet {
            if count > oldValue { ticks += 1 }
            setAccessibilityValue(count)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var videoTime: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private(set) var ticks = 0

    private static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .bold)
    private static let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)

    init(action: @escaping () -> Void) {
        super.init("Captures", action: action)
        toolTip = "Captures · click to view"
    }

    required init?(coder: NSCoder) { nil }

    private var timeWidth: CGFloat {
        videoTime.map { ceil($0.size(withAttributes: [.font: Self.timeFont]).width) + 22 } ?? 0
    }

    override var intrinsicContentSize: NSSize {
        let digits = ceil(String(count).size(withAttributes: [.font: Self.countFont]).width)
        return NSSize(width: 12 + timeWidth + 44 + 8 + digits + 10, height: 37)
    }

    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 10
        if let videoTime {
            CGRect(x: x, y: bounds.midY - 4, width: 8, height: 8).fill(Theme.badge, radius: 4)
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.timeFont, .foregroundColor: Theme.ink]
            let size = videoTime.size(withAttributes: attributes)
            videoTime.draw(at: CGPoint(x: x + 14, y: (bounds.height - size.height) / 2), withAttributes: attributes)
            x += timeWidth
        }
        let slot = CGRect(x: x, y: 6, width: 40, height: 25)
        if thumbnails.isEmpty {
            Glyph.captures.draw(in: CGRect(x: slot.midX - 9, y: slot.midY - 9, width: 18, height: 18),
                                color: Theme.inkFaint)
        }
        for (index, image) in thumbnails.prefix(2).enumerated().reversed() {
            let offset = CGFloat(index) * 4
            let frame = CGRect(x: slot.minX + offset, y: slot.minY + offset, width: slot.width - 4, height: slot.height - 4)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4).addClip()
            image.draw(in: frame)
            NSGraphicsContext.restoreGraphicsState()
            frame.fill(.clear, radius: 4, ring: NSColor.white.withAlphaComponent(0.35))
        }
        let text = String(count)
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.countFont, .foregroundColor: Theme.ink]
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: slot.maxX + 8, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

final class LevelMeter: NSView {
    var level: Float = 0 { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 52).isActive = true
        heightAnchor.constraint(equalToConstant: 37).isActive = true
        toolTip = "Microphone level"
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel("Microphone level")
    }

    required init?(coder: NSCoder) { nil }

    static func bars(_ level: Float) -> [CGFloat] {
        let loud = CGFloat(min(1, max(0, (20 * log10(max(level, 0.000_01)) + 50) / 44)))
        return [0.45, 0.8, 1, 0.7, 0.5].map { max(0.18, loud * $0) }
    }

    override func draw(_ dirtyRect: NSRect) {
        Glyph.mic.draw(in: CGRect(x: 2, y: (bounds.height - 16) / 2, width: 16, height: 16), color: Theme.accent)
        for (index, height) in Self.bars(level).enumerated() {
            let bar = CGRect(x: 23 + CGFloat(index) * 5.5, y: bounds.midY - 8 * height, width: 3, height: 16 * height)
            bar.fill(Theme.accent, radius: 1.5)
        }
    }
}

@MainActor
final class RecordingDock {
    let view: NSView
    let captures: CaptureStackButton
    let meter = LevelMeter()
    private let pointer: ToolbarButton
    private let shapes: [ToolbarButton]
    private let eraser: ToolbarButton
    private let undo: ToolbarButton
    private let redo: ToolbarButton
    private let pause: ToolbarButton
    private let cancel: ToolbarButton
    private let finish: ToolbarButton
    private let notice = NoticePill()

    init(video: Bool, action: @escaping (DockAction) -> Void) {
        captures = CaptureStackButton { action(.viewer) }
        pointer = ToolbarButton("Use the app", glyph: .pointer) { action(.tool(nil)) }
        let tools = InkTool.shapes + (video ? [.laser] : [])
        shapes = tools.map { tool in ToolbarButton(tool.name, glyph: tool.glyph) { action(.tool(tool)) } }
        eraser = ToolbarButton("Eraser", glyph: .eraser) { action(.tool(.eraser)) }
        undo = ToolbarButton("Undo", glyph: .undo) { action(.undo) }
        redo = ToolbarButton("Redo", glyph: .redo) { action(.redo) }
        pause = ToolbarButton("Pause", glyph: .pause) { action(.pause) }
        cancel = ToolbarButton("Cancel", glyph: .cross) { action(.cancel) }
        finish = ToolbarButton("Finish", glyph: .check, go: true) { action(.finish) }
        let buttons = horizontal([captures, toolbarDivider(), pointer, toolbarDivider()] + shapes
                                 + [toolbarDivider(), eraser, toolbarDivider(), undo, redo, toolbarDivider(), meter, pause,
                                    toolbarDivider(), cancel, finish])
        let toolbar = Frost(buttons, radius: Theme.toolbarRadius, insets: NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6))
        let stack = NSStackView(views: [notice, toolbar])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.distribution = .fill
        stack.spacing = 10
        notice.widthAnchor.constraint(lessThanOrEqualToConstant: 760).isActive = true
        view = stack
    }

    var noticeText: String? { notice.text }
    var noticeKind: NoticePill.Kind { notice.kind }
    var noticeActions: [String] { notice.actionTitles }
    var shownNotice: Notice? { notice.isHidden ? nil : notice.shown }

    func setShortcuts(_ shortcuts: Shortcuts) {
        func tip(_ command: Command) -> String {
            shortcuts.combo(command).map { "\(command.name) · \($0.label)" } ?? command.name
        }
        pointer.toolTip = shortcuts.combo(.pointer).map { "Use the app · \($0.label), or hold Space" }
            ?? "Use the app · hold Space"
        for button in shapes + [eraser] {
            if let command = Command.allCases.first(where: { $0.tool?.name == button.label }) { button.toolTip = tip(command) }
        }
        undo.toolTip = tip(.undo)
        redo.toolTip = tip(.redo)
        pause.toolTip = tip(.pause)
        cancel.toolTip = tip(.disarm)
        finish.toolTip = shortcuts.combo(.copy).map { "Finish · \($0.label)" } ?? "Finish"
    }

    func update(_ session: CaptureSession, state: DockState) {
        notice.show(state.notice)
        let recording = session.phase == .recording
        let free = recording && !session.savingMark && !state.busy
        pointer.selected = session.tool == nil || session.borrowing
        pointer.isEnabled = free
        for button in shapes + [eraser] {
            button.selected = !session.borrowing && session.tool?.name == button.label
            button.isEnabled = free
        }
        undo.isEnabled = free && session.marks.canUndo
        redo.isEnabled = free && session.marks.canRedo
        captures.count = session.screenshotCount
        captures.thumbnails = session.recentThumbnails(2, height: 25)
        captures.videoTime = state.video ? Self.clock(state.videoSeconds) : nil
        captures.isEnabled = !session.savingMark
        meter.isHidden = !state.voice
        meter.level = recording ? state.level : 0
        finish.isEnabled = !state.busy
        cancel.isEnabled = true
        pause.glyph = recording ? .pause : .play
        pause.selected = !recording
        pause.setAccessibilityLabel(recording ? "Pause" : "Resume recording")
        pause.isEnabled = !state.busy
        for button in [pointer, eraser, undo, redo, pause, finish, cancel] + shapes { button.needsDisplay = true }
    }

    func setLevel(_ level: Float) { meter.level = level }

    static func clock(_ seconds: Int) -> String { "\(seconds / 60):" + String(format: "%02d", seconds % 60) }
}
