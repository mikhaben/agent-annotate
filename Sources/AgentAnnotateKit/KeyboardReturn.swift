import AppKit
import ApplicationServices

@MainActor
enum FocusedInput {
    static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]

    static func isText() -> Bool {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication else { return false }
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                            kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXRoleAttribute as CFString, &role) == .success
        else { return false }
        return (role as? String).map(textRoles.contains) ?? false
    }
}

extension AnnotateApp {
    static let clickSettles = Duration.milliseconds(150)

    func followPassedClicks() {
        stopFollowingClicks?()
        stopFollowingClicks = environment.clicksElsewhere { [weak self] in self?.passedClick() }
    }

    private var ownsRecordingKeys: Bool {
        guard let session, session.phase == .recording, let recording, dock.contentView === recording.view else { return false }
        return !finishingAside && !askingQuit && !steppedAside && dock.attachedSheet == nil
    }

    private var passesClicks: Bool {
        guard ownsRecordingKeys, let session else { return false }
        return session.tool == nil || session.borrowing
    }

    func passedClick() {
        guard passesClicks else { return }
        keyboardReturn?.cancel()
        keyboardReturn = Task { [weak self] in
            do { try await Task.sleep(for: Self.clickSettles) } catch { return }
            guard let self, ownsRecordingKeys,
                  !environment.typingInFrontApp() else { return }
            keyboardReturn = nil
            presentDock(dock, true)
        }
    }
}
