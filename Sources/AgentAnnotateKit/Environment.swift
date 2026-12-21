import AppKit
import ApplicationServices
import AVFoundation
import Carbon.HIToolbox

@MainActor
enum WindowFront {
    static func prepare(_ window: NSWindow) {
        if !window.collectionBehavior.contains(.canJoinAllSpaces) { window.collectionBehavior.insert(.moveToActiveSpace) }
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        guard let panel = window as? NSPanel else { return }
        panel.hidesOnDeactivate = false
        panel.styleMask.insert(.nonactivatingPanel)
    }

    static func bring(_ window: NSWindow) {
        prepare(window)
        NSApp.activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        window.makeKey()
    }

    static func showInDock(_ shows: Bool) {
        NSApp.setActivationPolicy(shows ? .regular : .accessory)
        guard shows else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !NSApp.isActive, NSApp.activationPolicy() == .regular else { return }
            let opening = NSWorkspace.OpenConfiguration()
            opening.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: opening)
        }
    }
}

@MainActor
struct AppEnvironment {
    var keys: any KeyStore
    var verify: (Provider, String) async -> KeyCheck
    var sendText: TextTransport
    var services: VoiceServices
    var defaults: UserDefaults
    var presentWindow: (NSWindow) -> Void
    var showInDock: (Bool) -> Void
    var windows: () -> [WindowChoice]
    var targetFrame: (CaptureTarget) throws -> CGRect
    var screenAccess: () -> Bool
    var requestScreenAccess: () -> Bool
    var spaceIsDown: () -> Bool
    var microphoneDenied: () -> Bool
    var openURL: (URL) -> Void
    var accessibilityTrusted: () -> Bool
    var frontmostApp: () -> PasteTarget?
    var pasteBack: (PasteTarget) async -> PasteOutcome
    var askQuit: (String, String) -> QuitChoice
    var hotKeys: any HotKeys
    var archive: any SessionArchive
    var reveal: ([URL]) -> Void
    var clicksElsewhere: (@escaping @MainActor () -> Void) -> @MainActor () -> Void
    var typingInFrontApp: () -> Bool

    static var live: AppEnvironment {
        AppEnvironment(
            keys: KeychainKeyStore(),
            verify: { provider, key in await provider.verify(key) },
            sendText: { request in
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForResource = request.timeoutInterval
                configuration.waitsForConnectivity = false
                let session = URLSession(configuration: configuration)
                defer { session.finishTasksAndInvalidate() }
                return try await session.data(for: request)
            },
            services: .live,
            defaults: .standard,
            presentWindow: { WindowFront.bring($0) },
            showInDock: { WindowFront.showInDock($0) },
            windows: { NativeCapture().windowChoices() },
            targetFrame: { try NativeCapture().currentFrame($0) },
            screenAccess: { CGPreflightScreenCaptureAccess() },
            requestScreenAccess: { CGRequestScreenCaptureAccess() },
            spaceIsDown: { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Space)) },
            microphoneDenied: { [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) },
            openURL: { NSWorkspace.shared.open($0) },
            accessibilityTrusted: { AXIsProcessTrusted() },
            frontmostApp: { LivePaste.frontmost() },
            pasteBack: { await LivePaste.paste(into: $0) },
            askQuit: { LivePaste.askQuit($0, $1) },
            hotKeys: CarbonHotKeys(),
            archive: SessionStore.live(),
            reveal: { NSWorkspace.shared.activateFileViewerSelecting($0) },
            clicksElsewhere: { clicked in
                let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp, .otherMouseUp]) { _ in
                    MainActor.assumeIsolated { clicked() }
                }
                return { monitor.map(NSEvent.removeMonitor) }
            },
            typingInFrontApp: { FocusedInput.isText() })
    }
}
