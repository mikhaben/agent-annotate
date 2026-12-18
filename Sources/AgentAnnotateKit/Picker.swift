import AppKit
import QuartzCore

final class SegmentButton: DockButton {
    var glyph: Glyph? { didSet { if glyph != oldValue { crossfade() } } }

    override var selected: Bool {
        didSet { if selected != oldValue { crossfade() } }
    }

    init(_ label: String, glyph: Glyph?, action: @escaping () -> Void) {
        self.glyph = glyph
        super.init(label, caption: label, action: action)
    }

    required init?(coder: NSCoder) { nil }

    private func crossfade() {
        needsDisplay = true
        guard window?.isVisible == true else { return }
        let change = CATransition()
        change.type = .fade
        change.duration = OverlayMotion.barFade
        layer?.add(change, forKey: "selected")
    }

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
    private let voiceGroup: [NSView]
    private let notice = NoticePill()

    init(select: @escaping (PickMode) -> Void, setVideo: @escaping (Bool) -> Void, toggleVoice: @escaping () -> Void,
         cancel: @escaping () -> Void) {
        window = SegmentButton("Window", glyph: .appWindow) { select(.window) }
        region = SegmentButton("Region", glyph: .scan) { select(.region) }
        screen = SegmentButton("Screen", glyph: .display) { select(.screen) }
        screenshots = SegmentButton("Screenshots", glyph: .captures) { setVideo(false) }
        video = SegmentButton("Video", glyph: .video) { setVideo(true) }
        voice = SegmentButton("Voice", glyph: .micOff, action: toggleVoice)
        for button in [window, region, screen] { button.toolTip = "\(button.label) · Space switches" }
        let close = ToolbarButton("Cancel", glyph: .cross, action: cancel)
        close.toolTip = "Cancel · Esc"
        let voiceDivider = toolbarDivider()
        voiceGroup = [voice, voiceDivider]
        let row = horizontal([window, region, screen, toolbarDivider(), screenshots, video, toolbarDivider(), voice,
                              voiceDivider, close])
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

    func update(mode: PickMode, recordsVideo: Bool, recordsVoice: Bool, voiceAvailable: Bool, notice: Notice?) {
        window.selected = mode == .window
        region.selected = mode == .region
        screen.selected = mode == .screen
        screenshots.selected = !recordsVideo
        video.selected = recordsVideo
        for view in voiceGroup { view.isHidden = !voiceAvailable }
        voice.selected = recordsVoice
        voice.setAccessibilityValue(recordsVoice ? 1 : 0)
        voice.glyph = recordsVoice ? .mic : .micOff
        self.notice.show(notice)
    }
}
