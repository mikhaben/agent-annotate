import AppKit
import os

enum Pointer {
    static let options: NSTrackingArea.Options = [.inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways]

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
