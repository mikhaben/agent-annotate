import AppKit
import ApplicationServices
import Carbon

struct PasteTarget: Equatable {
    let pid: pid_t
    let name: String
}

enum PasteOutcome: Equatable {
    case pasted
    case notAllowed
    case gone
}

enum QuitChoice {
    case finish, keep, cancel
}

enum FinishDestination: String, CaseIterable {
    case copy
    case paste

    static let defaultsKey = "whenFinished"

    var label: String {
        switch self {
        case .copy: "Copy to clipboard"
        case .paste: "Copy and paste into the app you were in"
        }
    }
}

@MainActor
enum LivePaste {
    static func frontmost() -> PasteTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        return PasteTarget(pid: app.processIdentifier, name: app.localizedName ?? "the app you were in")
    }

    static func paste(into target: PasteTarget) async -> PasteOutcome {
        guard AXIsProcessTrusted() else { return .notAllowed }
        guard let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated else { return .gone }
        app.activate()
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return .gone }
        guard !app.isTerminated else { return .gone }
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
            event?.flags = .maskCommand
            event?.postToPid(target.pid)
        }
        return .pasted
    }

    static func askQuit(_ message: String, _ detail: String) -> QuitChoice {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: "Finish and Copy")
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        let window = alert.window
        WindowFront.prepare(window)
        RunLoop.main.perform(inModes: [.modalPanel]) { MainActor.assumeIsolated { WindowFront.bring(window) } }
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .finish
        case .alertSecondButtonReturn: return .keep
        default: return .cancel
        }
    }
}
