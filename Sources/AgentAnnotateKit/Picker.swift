import AppKit

enum PickMode { case screen, window, region }

@MainActor
final class PickerDock {
    let view: DockSurface
    private let screen: DockButton
    private let window: DockButton
    private let region: DockButton
    private let video: DockButton
    private let voice: DockButton
    private let start: DockButton
    private let notice = NSTextField(labelWithString: "Displays changed. Select a target again.")

    init(select: @escaping (PickMode) -> Void, toggleVideo: @escaping () -> Void, toggleVoice: @escaping () -> Void,
         begin: @escaping () -> Void, cancel: @escaping () -> Void) {
        screen = DockButton("Entire screen", symbol: "display", caption: "Entire screen") { select(.screen) }
        window = DockButton("Window", symbol: "macwindow", caption: "Window") { select(.window) }
        region = DockButton("Region", symbol: "viewfinder", caption: "Region") { select(.region) }
        video = DockButton("Video", symbol: "video", caption: "Video off", action: toggleVideo)
        voice = DockButton("Voice", symbol: "mic", caption: "Voice off", action: toggleVoice)
        start = DockButton("Start", caption: "Start", prominent: true, action: begin)
        let close = DockButton("Cancel", symbol: "xmark", action: cancel)
        notice.textColor = DockTheme.white
        notice.font = .systemFont(ofSize: 13)
        notice.isHidden = true
        let stack = NSStackView(views: [
            notice, horizontal([screen, window, region, divider(), video, voice, divider(), start, close]),
        ])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.distribution = .fill
        stack.spacing = 6
        view = DockSurface(stack)
    }

    func update(mode: PickMode, hasTarget: Bool, recordsVideo: Bool, recordsVoice: Bool, busy: Bool,
                needsSelection: Bool) {
        screen.selected = mode == .screen
        window.selected = mode == .window
        region.selected = mode == .region
        video.selected = recordsVideo
        video.caption = recordsVideo ? "Video on" : "Video off"
        video.setAccessibilityLabel(video.caption)
        video.invalidateIntrinsicContentSize()
        voice.selected = recordsVoice
        voice.caption = recordsVoice ? "Voice on" : "Voice off"
        voice.setAccessibilityLabel(voice.caption)
        voice.invalidateIntrinsicContentSize()
        start.isEnabled = !busy && hasTarget
        start.needsDisplay = true
        notice.isHidden = !needsSelection
    }
}

final class SelectionView: NSView {
    private let mode: PickMode
    private let displays: [DisplayArea]
    private let windows: [WindowChoice]
    private let report: (CaptureTarget?) -> Void
    private let confirmWindow: () -> Void
    private let globalFrame: CGRect
    private var highlight: CGRect?
    private var dragStart: (point: CGPoint, display: DisplayArea)?

    init(mode: PickMode, displays: [DisplayArea], windows: [WindowChoice], globalFrame: CGRect,
         report: @escaping (CaptureTarget?) -> Void, confirmWindow: @escaping () -> Void) {
        self.mode = mode
        self.displays = displays
        self.windows = windows
        self.report = report
        self.confirmWindow = confirmWindow
        self.globalFrame = globalFrame
        super.init(frame: CGRect(origin: .zero, size: globalFrame.size))
        setAccessibilityLabel(mode == .window ? "Select a window" : "Drag to select a region")
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved, .activeAlways],
                                       owner: self))
        super.updateTrackingAreas()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: mode == .window ? .pointingHand : .crosshair) }

    override func mouseMoved(with event: NSEvent) {
        guard mode == .window else { return }
        highlightWindow(at: position(event))
    }

    override func mouseDown(with event: NSEvent) {
        let point = position(event)
        if mode == .window {
            highlightWindow(at: point)
            if highlight != nil { confirmWindow() }
            return
        }
        guard let display = displays.first(where: { $0.frame.contains(point) }) else { return }
        dragStart = (point, display)
        updateRegion(to: point)
    }

    override func mouseDragged(with event: NSEvent) {
        if mode == .region { updateRegion(to: position(event)) }
    }

    override func mouseUp(with event: NSEvent) {
        if mode == .region {
            updateRegion(to: position(event))
            dragStart = nil
        }
    }

    func highlightWindow(at point: CGPoint) {
        let window = windows.first { $0.frame.contains(point) }
        highlight = window?.frame
        report(window.map { .window($0.id, owner: $0.owner) })
        needsDisplay = true
    }

    private func position(_ event: NSEvent) -> CGPoint {
        CGPoint(x: event.locationInWindow.x + globalFrame.minX, y: event.locationInWindow.y + globalFrame.minY)
    }

    private func updateRegion(to point: CGPoint) {
        guard let dragStart else { return }
        let start = dragStart.point
        let rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(start.x - point.x),
                          height: abs(start.y - point.y)).intersection(dragStart.display.frame)
        highlight = rect.isEmpty ? nil : rect
        report(rect.isEmpty ? nil : .display(dragStart.display.id, region: rect))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        dim.windingRule = .evenOdd
        if let highlight {
            let frame = highlight.offsetBy(dx: -globalFrame.minX, dy: -globalFrame.minY)
            let path = NSBezierPath(roundedRect: frame.insetBy(dx: 1, dy: 1),
                                    xRadius: mode == .window ? 12 : 0, yRadius: mode == .window ? 12 : 0)
            dim.append(path)
            if mode == .window {
                Theme.accent.withAlphaComponent(0.10).setFill()
                path.fill()
                Theme.accent.setStroke()
            } else {
                NSColor.black.withAlphaComponent(0.02).setFill()
                path.fill()
                NSColor.white.setStroke()
            }
            path.lineWidth = 2
            path.stroke()
        }
        NSColor.black.withAlphaComponent(0.37).setFill()
        dim.fill()
    }
}
