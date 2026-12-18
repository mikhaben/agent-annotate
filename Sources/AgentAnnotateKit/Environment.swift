import AppKit
import AVFoundation

@MainActor
struct AppEnvironment {
    var keys: any KeyStore
    var verify: (Provider, String) async -> KeyCheck
    var sendText: TextTransport
    var services: VoiceServices
    var defaults: UserDefaults
    var presentWindow: (NSWindow) -> Void
    var screenAccess: () -> Bool
    var microphoneDenied: () -> Bool
    var openURL: (URL) -> Void
    var hotKeys: any HotKeys
    var archive: any SessionArchive
    var reveal: ([URL]) -> Void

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
            presentWindow: { window in
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
            },
            screenAccess: { CGPreflightScreenCaptureAccess() },
            microphoneDenied: { [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) },
            openURL: { NSWorkspace.shared.open($0) },
            hotKeys: CarbonHotKeys(),
            archive: SessionStore.live(),
            reveal: { NSWorkspace.shared.activateFileViewerSelecting($0) })
    }
}
