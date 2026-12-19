import AppKit

enum DockAction {
    case tool(InkTool?)
    case undo, redo, pause, finish, cancel, viewer, newScreenshot, voice, clear
}

struct DockState {
    var video = false
    var videoSeconds = 0
    var voiceAvailable = false
    var voice = false
    var level: Float = 0
    var notice: Notice?
    var busy = false
}

final class CaptureStackButton: DockButton {
    var thumbnails: [NSImage] = [] {
        didSet {
            guard thumbnails.count != oldValue.count || zip(thumbnails, oldValue).contains(where: { $0 !== $1 }) else { return }
            needsDisplay = true
        }
    }
    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            if count > oldValue { ticks += 1 }
            setAccessibilityValue(count)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var videoTime: String? {
        didSet {
            guard videoTime != oldValue else { return }
            if videoTime?.count != oldValue?.count { invalidateIntrinsicContentSize() }
            needsDisplay = true
        }
    }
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
        return NSSize(width: 10 + timeWidth + 40 + 8 + digits + 8, height: 37)
    }

    var slot: CGRect { CGRect(x: 10 + timeWidth, y: 6, width: 40, height: 25) }

    var slotOnScreen: CGRect? { window?.convertToScreen(convert(slot, to: nil)) }

    override func draw(_ dirtyRect: NSRect) {
        let x: CGFloat = 10
        if let videoTime {
            CGRect(x: x, y: bounds.midY - 4, width: 8, height: 8).fill(Theme.badge, radius: 4)
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.timeFont, .foregroundColor: Theme.ink]
            let size = videoTime.size(withAttributes: attributes)
            videoTime.draw(at: CGPoint(x: x + 14, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        }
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

final class VoiceButton: ToolbarButton {
    private(set) var bars = VoiceButton.bars(0)
    var level: Float = 0 {
        didSet {
            let next = Self.bars(level)
            guard next != bars else { return }
            bars = next
            if selected { needsDisplay = true }
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 62, height: 37) }

    static func bars(_ level: Float) -> [CGFloat] {
        let loud = CGFloat(min(1, max(0, (20 * log10(max(level, 0.000_01)) + 50) / 44)))
        return [0.45, 0.8, 1, 0.7, 0.5].map { max(0.18, (loud * $0 * 16).rounded() / 16) }
    }

    override func drawContent(_ ink: NSColor) {
        (selected ? Glyph.mic : .micOff).draw(in: CGRect(x: 9, y: (bounds.height - 18) / 2, width: 18, height: 18), color: ink)
        for (index, height) in (selected ? bars : Self.bars(0)).enumerated() {
            let bar = CGRect(x: 31 + CGFloat(index) * 5, y: bounds.midY - 8 * height, width: 3, height: 16 * height)
            bar.fill(selected ? ink : ink.faded(0.4), radius: 1.5)
        }
    }
}

@MainActor
final class RecordingDock {
    let view: NSView
    let captures: CaptureStackButton
    let voice: VoiceButton
    var resized: (() -> Void)?
    private let add: ToolbarButton
    private let pointer: ToolbarButton
    private let shapes: [ToolbarButton]
    private let eraser: ToolbarButton
    private let undo: ToolbarButton
    private let redo: ToolbarButton
    private let pause: ToolbarButton
    private let cancel: ToolbarButton
    private let finish: ToolbarButton
    private let notice = NoticePill()
    private let clear: DockButton
    private let clearRow = NSView()
    private let clearFader: Fader

    init(video: Bool, action: @escaping (DockAction) -> Void) {
        captures = CaptureStackButton { action(.viewer) }
        add = ToolbarButton("New screenshot", glyph: .plus) { action(.newScreenshot) }
        pointer = ToolbarButton("Use the app", glyph: .pointer) { action(.tool(nil)) }
        let tools = InkTool.shapes + (video ? [.laser] : [])
        shapes = tools.map { tool in ToolbarButton(tool.name, glyph: tool.glyph) { action(.tool(tool)) } }
        eraser = ToolbarButton("Eraser", glyph: .eraser) { action(.tool(.eraser)) }
        undo = ToolbarButton("Undo", glyph: .undo) { action(.undo) }
        redo = ToolbarButton("Redo", glyph: .redo) { action(.redo) }
        voice = VoiceButton("Voice") { action(.voice) }
        pause = ToolbarButton("Pause", glyph: .pause) { action(.pause) }
        cancel = ToolbarButton("Cancel", glyph: .cross) { action(.cancel) }
        finish = ToolbarButton("Finish", glyph: .check, go: true) { action(.finish) }
        clear = DockButton("Clear marks on this screen", icon: .trash) { action(.clear) }
        let buttons = horizontal([captures, add, toolbarDivider(), pointer, toolbarDivider()] + shapes
                                 + [toolbarDivider(), eraser, toolbarDivider(), undo, redo, toolbarDivider(), voice, pause,
                                    toolbarDivider(), cancel, finish])
        let toolbar = Frost(buttons, radius: Theme.toolbarRadius, insets: NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6))
        clear.compact = true
        let clearFrost = Frost(clear, radius: Theme.controlRadius, insets: NSEdgeInsets())
        clearFader = Fader(clearRow)
        clearRow.translatesAutoresizingMaskIntoConstraints = false
        clearRow.addSubview(clearFrost)
        let stack = NSStackView(views: [notice, clearRow, toolbar])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.distribution = .fill
        stack.spacing = 10
        stack.setCustomSpacing(6, after: clearRow)
        NSLayoutConstraint.activate([
            notice.widthAnchor.constraint(lessThanOrEqualToConstant: 840),
            clearRow.widthAnchor.constraint(equalTo: toolbar.widthAnchor),
            clearFrost.topAnchor.constraint(equalTo: clearRow.topAnchor),
            clearFrost.bottomAnchor.constraint(equalTo: clearRow.bottomAnchor),
            clearFrost.centerXAnchor.constraint(equalTo: eraser.centerXAnchor),
        ])
        view = stack
        notice.left = { [weak self] in self?.resized?() }
        clearFader.left = { [weak self] in self?.resized?() }
    }

    var noticeText: String? { notice.text }
    var noticeKind: NoticePill.Kind { notice.kind }
    var noticeActions: [String] { notice.actionTitles }
    var shownNotice: Notice? { notice.shown }
    var noticeCountdown: String? { notice.countdown.shown }
    var offersClear: Bool { clearFader.shown }

    func setShortcuts(_ shortcuts: Shortcuts) {
        func tip(_ command: Command, _ name: String? = nil) -> String {
            let name = name ?? command.name
            return shortcuts.combo(command).map { "\(name) · \($0.label)" } ?? name
        }
        pointer.toolTip = shortcuts.combo(.pointer).map { "Use the app · \($0.label), or hold Space" }
            ?? "Use the app · hold Space"
        for button in shapes + [eraser] {
            if let command = Command.allCases.first(where: { $0.tool?.name == button.label }) { button.toolTip = tip(command) }
        }
        add.toolTip = tip(.newScreenshot)
        undo.toolTip = tip(.undo)
        redo.toolTip = tip(.redo)
        voiceTips = (tip(.voice, "Turn voice on"), tip(.voice, "Turn voice off"))
        voice.toolTip = voice.selected ? voiceTips.off : voiceTips.on
        pause.toolTip = tip(.pause)
        cancel.toolTip = tip(.disarm)
        finish.toolTip = tip(.copy, "Finish")
    }

    var offersVoice = false
    private var shownRevision: Int?
    private var voiceTips = (on: "Turn voice on", off: "Turn voice off")

    func update(_ session: CaptureSession, state: DockState) {
        notice.show(state.notice)
        let recording = session.phase == .recording
        let free = recording && !state.busy
        pointer.selected = session.tool == nil || session.borrowing
        pointer.isEnabled = free
        for button in shapes + [eraser] {
            button.selected = !session.borrowing && session.tool?.name == button.label
            button.isEnabled = free
        }
        clearFader.set(free && session.tool == .eraser && !session.borrowing && session.marksOnScreen > 0)
        add.isEnabled = !state.busy && session.canEndScreenshot
        undo.isEnabled = free && (session.marks.canUndo || session.savingMark)
        redo.isEnabled = free && session.marks.canRedo
        if shownRevision != session.stackRevision {
            shownRevision = session.stackRevision
            captures.count = session.screenshotCount
            captures.thumbnails = session.recentThumbnails(2, height: 25)
        }
        captures.videoTime = state.video ? Self.clock(state.videoSeconds) : nil
        voice.isHidden = !state.voiceAvailable
        voice.selected = state.voice
        voice.toolTip = state.voice ? voiceTips.off : voiceTips.on
        voice.isEnabled = !state.busy
        voice.level = recording ? state.level : 0
        finish.isEnabled = !state.busy
        pause.glyph = recording ? .pause : .play
        pause.selected = !recording
        pause.setAccessibilityLabel(recording ? "Pause" : "Resume recording")
        pause.isEnabled = !state.busy
    }

    func setLevel(_ level: Float) { voice.level = level }

    static func clock(_ seconds: Int) -> String { "\(seconds / 60):" + String(format: "%02d", seconds % 60) }
}
