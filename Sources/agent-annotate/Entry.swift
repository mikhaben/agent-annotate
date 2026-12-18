import AgentAnnotateKit
import AppKit

@main
struct AgentAnnotateMain {
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = AnnotateApp()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
