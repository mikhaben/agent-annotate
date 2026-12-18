import AppKit

enum SystemSettings {
    static let screenRecording = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    static let microphone = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
}

@MainActor
final class GeneralPage: SettingsPage {
    let view: NSView
    let video: SwitchControl
    let screen = StatusView("Allowed", good: true)
    let openSettings: TileButton
    private unowned let app: AnnotateApp

    init(app: AnnotateApp) {
        self.app = app
        video = SwitchControl("Video for new captures", isOn: app.wantsVideo) { [weak app] on in app?.setVideo(on) }
        openSettings = TileButton("Open System Settings") { [weak app] in
            if let url = SystemSettings.screenRecording { app?.environment.openURL(url) }
        }
        view = page("General", [
            group("Capture", [SettingsRow(glyph: .video, title: "Video for new captures", detail: "Saved without sound",
                                          trailing: [video])]),
            group("Permissions", [SettingsRow(glyph: .display, title: "Screen Recording", trailing: [screen, openSettings])]),
        ])
    }

    func refresh() {
        video.isOn = app.wantsVideo
        let allowed = app.environment.screenAccess()
        screen.set(allowed ? "Allowed" : "Not allowed", good: allowed)
        openSettings.isHidden = allowed
    }
}

final class LinkButton: HoverControl {
    let link: String
    private(set) var copied = false
    private var reset: Task<Void, Never>?

    init(_ link: String, copy: @escaping (String) -> Void) {
        self.link = link
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("Copy " + link)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Copy " + link)
        onPress = { [weak self] in
            guard let self else { return }
            copy(link)
            copied = true
            needsDisplay = true
            reset?.cancel()
            reset = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
                self?.copied = false
                self?.needsDisplay = true
            }
        }
        widthAnchor.constraint(equalToConstant: 300).isActive = true
        heightAnchor.constraint(equalToConstant: Theme.controlHeight).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        bounds.fill(hovering ? Theme.tileHover : Theme.tile, radius: Theme.controlRadius)
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(13.5), .foregroundColor: Theme.ink]
        let size = link.size(withAttributes: attributes)
        link.draw(at: CGPoint(x: 14, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        let icon = CGRect(x: bounds.maxX - 12 - 18, y: (bounds.height - 18) / 2, width: 18, height: 18)
        (copied ? Glyph.check : Glyph.copy).draw(in: icon, color: copied ? Theme.accent : Theme.ink)
    }
}

@MainActor
final class LinksPage: SettingsPage {
    static let captureLink = "agent-annotate://capture"
    let view: NSView
    let copy: LinkButton
    private let detail: NSTextField
    private unowned let app: AnnotateApp

    init(app: AnnotateApp) {
        self.app = app
        copy = LinkButton(Self.captureLink) { [weak app] link in
            guard let board = app?.pasteboard() else { return }
            board.clearContents()
            board.setString(link, forType: .string)
        }
        let row = SettingsRow(glyph: .link, title: "Capture", detail: "Opens the picker", trailing: [copy])
        guard let detail = row.detailLabel else { preconditionFailure("The capture link row has a detail line") }
        self.detail = detail
        view = page("Links", [group(nil, [row])])
    }

    func refresh() {
        detail.stringValue = app.openShortcutLabel.map { "Opens the picker, same as \($0)" } ?? "Opens the picker"
    }
}
