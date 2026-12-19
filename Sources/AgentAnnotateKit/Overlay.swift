import AppKit

@MainActor
final class DrawingOverlay {
    let panel: OverlayPanel
    let canvas: InkView
    let effects = InkEffects()

    init(session: CaptureSession, validateStart: @escaping () -> Bool) {
        panel = OverlayPanel(frame: session.frame)
        panel.allowsKey = false
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        let canvas = InkView(frame: CGRect(origin: .zero, size: session.frame.size))
        self.canvas = canvas
        canvas.autoresizingMask = [.width, .height]
        canvas.start = { [weak session, weak canvas] point in
            guard let session, validateStart() else { return }
            session.begin(at: point)
            if let tool = session.tool, !tool.leavesMark, session.drawing { canvas?.beginTrail(point, tool: tool) }
        }
        canvas.move = { [weak session, weak canvas] point in
            guard let session else { return }
            session.drag(to: point)
            if let tool = session.tool, !tool.leavesMark, session.drawing { canvas?.addTrail(point, tool: tool) }
        }
        canvas.end = { [weak session] point in session?.end(at: point) }
        panel.contentView = canvas
        session.drew = { [weak self, weak session] in
            guard let self, let session else { return }
            draw(session)
        }
        session.shutter = { [weak self] in
            guard let self else { return }
            effects.flash(over: panel)
        }
    }

    var recordsVideo: Bool { panel.sharingType != .none }

    func update(_ session: CaptureSession) {
        let takes = session.capturesPointer || session.drawing || session.savingMark
        if panel.ignoresMouseEvents == takes {
            panel.ignoresMouseEvents = !takes
            if !takes { canvas.setCursor(.arrow) }
            panel.backgroundColor = takes ? NSColor.black.withAlphaComponent(0.02) : .clear
        }
        let moved = panel.frame != session.frame
        if moved { panel.setFrame(session.frame, display: true) }
        let gone = draw(session)
        if !moved, session.phase != .review { effects.fadeAway(gone, over: panel) }
    }

    @discardableResult
    private func draw(_ session: CaptureSession) -> InkView.Leaving {
        canvas.show(session.settledMarks, live: session.liveMark, fades: !recordsVideo)
    }

    func hide() {
        if panel.isVisible { effects.fadeAway(canvas.show([]), over: panel) }
        panel.orderOut(nil)
    }
}
