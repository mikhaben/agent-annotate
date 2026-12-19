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
    var waiting: String?

    var busy: Bool { waiting != nil }
}

final class CaptureStackButton: ToolbarButton {
    var thumbnails: [NSImage] = [] {
        didSet {
            guard thumbnails.count != oldValue.count || zip(thumbnails, oldValue).contains(where: { $0 !== $1 }) else { return }
            needsDisplay = true
        }
    }
    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            number.count = count
            setAccessibilityValue(count)
        }
    }
    var videoTime: String? {
        didSet {
            guard videoTime != oldValue else { return }
            if videoTime?.count != oldValue?.count { invalidateIntrinsicContentSize() }
            needsDisplay = true
        }
    }

    private static let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    private let number = BadgeView()

    init(action: @escaping () -> Void) {
        super.init("Captures", action: action)
        toolTip = "Captures · click to view"
        addSubview(number)
        NSLayoutConstraint.activate([
            number.topAnchor.constraint(equalTo: topAnchor),
            number.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private var timeWidth: CGFloat {
        videoTime.map { ceil($0.size(withAttributes: [.font: Self.timeFont]).width) + 22 } ?? 0
    }

    override var intrinsicContentSize: NSSize { NSSize(width: timeWidth + 52, height: 37) }

    var slot: CGRect { CGRect(x: timeWidth + 9, y: 7, width: 32, height: 23) }

    var slotOnScreen: CGRect? { window?.convertToScreen(convert(slot, to: nil)) }

    override func drawContent(_ ink: NSColor) {
        if let videoTime {
            CGRect(x: 10, y: bounds.midY - 4, width: 8, height: 8).fill(Theme.badge, radius: 4)
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.timeFont, .foregroundColor: ink]
            let size = videoTime.size(withAttributes: attributes)
            videoTime.draw(at: CGPoint(x: 24, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        }
        guard !thumbnails.isEmpty else {
            Glyph.captures.draw(in: CGRect(x: slot.midX - 9.5, y: slot.midY - 9.5, width: 19, height: 19), color: ink)
            return
        }
        let shown = thumbnails.prefix(2)
        for (index, image) in shown.enumerated().reversed() {
            let older = index == 1 || shown.count == 1
            drawCard(image, in: older ? slot : slot.offsetBy(dx: 1, dy: 1), turned: older ? -4 : 4)
        }
    }

    private func drawCard(_ image: NSImage, in frame: CGRect, turned degrees: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let turn = NSAffineTransform()
        turn.translateX(by: frame.midX, yBy: frame.midY)
        turn.rotate(byDegrees: degrees)
        turn.translateX(by: -frame.midX, yBy: -frame.midY)
        turn.concat()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4).addClip()
        let fit = max(frame.width / image.size.width, frame.height / image.size.height)
        let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        image.draw(in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                              width: size.width, height: size.height))
        NSGraphicsContext.restoreGraphicsState()
        frame.fill(.clear, radius: 4, ring: NSColor.white.withAlphaComponent(0.45))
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
    var listening = true { didSet { if listening != oldValue { needsDisplay = true } } }

    override var tinted: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: 44, height: 37) }

    static func bars(_ level: Float) -> [CGFloat] {
        let loud = CGFloat(min(1, max(0, (20 * log10(max(level, 0.000_01)) + 50) / 44)))
        return [0.45, 0.8, 1, 0.7, 0.5].map { max(0.2, (loud * $0 * 16).rounded() / 16) }
    }

    override func drawContent(_ ink: NSColor) {
        guard selected else {
            Glyph.micOff.draw(in: CGRect(x: bounds.midX - 9.5, y: bounds.midY - 9.5, width: 19, height: 19), color: ink)
            return
        }
        for (index, height) in bars.enumerated() {
            let bar = CGRect(x: bounds.midX - 12.5 + CGFloat(index) * 5.5, y: bounds.midY - 9 * height, width: 3, height: 18 * height)
            bar.fill(listening ? ink : Theme.inkFaint, radius: 1.5)
        }
    }
}

@MainActor
final class RecordingDock {
    let view: NSView
    let tools: NSView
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
    private let clear: ToolbarButton

    init(video: Bool, action: @escaping (DockAction) -> Void) {
        captures = CaptureStackButton { action(.viewer) }
        add = ToolbarButton("New screenshot", glyph: .plus) { action(.newScreenshot) }
        pointer = ToolbarButton("Use the app", glyph: .pointer) { action(.tool(nil)) }
        let drawing = InkTool.shapes + (video ? [.laser] : [])
        shapes = drawing.map { tool in ToolbarButton(tool.name, glyph: tool.glyph) { action(.tool(tool)) } }
        eraser = ToolbarButton("Eraser", glyph: .eraser) { action(.tool(.eraser)) }
        undo = ToolbarButton("Undo", glyph: .undo) { action(.undo) }
        redo = ToolbarButton("Redo", glyph: .redo) { action(.redo) }
        voice = VoiceButton("Voice") { action(.voice) }
        pause = ToolbarButton("Pause", glyph: .pause) { action(.pause) }
        cancel = ToolbarButton("Cancel", glyph: .cross) { action(.cancel) }
        finish = ToolbarButton("Finish", glyph: .check, go: true) { action(.finish) }
        clear = ToolbarButton("Clear marks on this screen", glyph: .trash) { action(.clear) }
        let insets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        let palette = stack([pointer, toolbarDivider(.horizontal)] + shapes
                            + [eraser, toolbarDivider(.horizontal), undo, redo, clear],
                            axis: .vertical, spacing: 3, alignment: .centerX)
        tools = Frost(palette, radius: Theme.toolbarRadius, insets: insets)
        let buttons = horizontal([captures, add, toolbarDivider(), voice, pause, toolbarDivider(), cancel, finish])
        let bar = stack([notice, Frost(buttons, radius: Theme.toolbarRadius, insets: insets)],
                        axis: .vertical, spacing: 10, alignment: .centerX)
        notice.widthAnchor.constraint(lessThanOrEqualToConstant: 840).isActive = true
        view = bar
        notice.left = { [weak self] in self?.resized?() }
    }

    var noticeText: String? { notice.text }
    var noticeKind: NoticePill.Kind { notice.kind }
    var noticeActions: [String] { notice.actionTitles }
    var shownNotice: Notice? { notice.shown }
    var waiting: String? { finish.waiting ? finish.toolTip : nil }
    var offersClear: Bool { clear.isEnabled }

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
        finishTip = tip(.copy, "Finish")
        finish.toolTip = finishTip
    }

    var offersVoice = false
    private var shownRevision: Int?
    private var finishTip = "Finish"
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
        clear.isEnabled = free && session.marksOnScreen > 0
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
        voice.stopped = !state.voice
        voice.toolTip = state.voice ? voiceTips.off : voiceTips.on
        voice.isEnabled = !state.busy
        voice.level = recording ? state.level : 0
        voice.listening = recording
        finish.isEnabled = !state.busy
        finish.waiting = state.busy
        finish.toolTip = state.waiting ?? finishTip
        finish.setAccessibilityLabel(state.waiting ?? "Finish")
        pause.glyph = recording ? .pause : .play
        pause.stopped = !recording
        pause.setAccessibilityLabel(recording ? "Pause" : "Resume recording")
        pause.isEnabled = !state.busy
    }

    func setLevel(_ level: Float) { voice.level = level }

    static func clock(_ seconds: Int) -> String { "\(seconds / 60):" + String(format: "%02d", seconds % 60) }
}
