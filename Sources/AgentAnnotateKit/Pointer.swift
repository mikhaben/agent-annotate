import AppKit
import os

enum Pointer {
    static let options: NSTrackingArea.Options = [.inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways]

    @MainActor static func isOver(_ view: NSView) -> Bool {
        guard let window = view.window, !view.isHiddenOrHasHiddenAncestor else { return false }
        return view.visibleRect.contains(view.convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    static func followInBackground() {
        typealias Connection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let log = Logger(subsystem: "com.mikeben.agent-annotate", category: "pointer")
        let process = dlopen(nil, RTLD_NOW)
        guard let connection = dlsym(process, "CGSMainConnectionID"), let set = dlsym(process, "CGSSetConnectionProperty") else {
            log.error("This macOS has no background pointer setting, so the pointer can stay an arrow while drawing")
            return
        }
        let id = unsafeBitCast(connection, to: Connection.self)()
        let status = unsafeBitCast(set, to: SetProperty.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        if status != 0 { log.error("macOS refused the background pointer setting with status \(status)") }
    }
}

@MainActor
final class Press {
    private unowned let view: NSView
    private var holds = false
    private var rest: CGFloat = 1
    private(set) var down = false {
        didSet {
            guard down != oldValue else { return }
            if down { rest = view.alphaValue }
            view.alphaValue = down ? rest * 0.7 : rest
        }
    }

    init(_ view: NSView) { self.view = view }

    func begin() {
        holds = true
        down = true
    }

    func move(_ event: NSEvent) { if holds { down = isInside(event) } }

    func ends(_ event: NSEvent) -> Bool {
        defer {
            holds = false
            down = false
        }
        return holds && isInside(event)
    }

    private func isInside(_ event: NSEvent) -> Bool { view.bounds.contains(view.convert(event.locationInWindow, from: nil)) }
}
