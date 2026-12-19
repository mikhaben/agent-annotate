import AppKit
import Carbon
import UniformTypeIdentifiers

@MainActor
public final class AnnotateApp: NSObject, NSApplicationDelegate {
    let pasteboard: () -> NSPasteboard
    let presentDock: (OverlayPanel, Bool) -> Void
    let capture = NativeCapture()
    let dock = OverlayPanel()
    let rail = OverlayPanel()
    var selection: SelectionOverlay?
    var picker: PickerDock?
    var recording: RecordingDock?
    var review: ReviewDock?
    var session: CaptureSession?
    var overlay: DrawingOverlay?
    var dim: DimPanel?
    var statusItem: NSStatusItem?
    var statusMenu: NSMenu?
    var captureItems: [Command: NSMenuItem] = [:]
    var liveHotKeys: Set<Command> = []
    var failedHotKeys: Set<Command> = []
    var hotKeyPaused = false
    var opening = false
    var pickMode: PickMode
    var lostTarget: String?
    var startingClick: (point: CGPoint, time: ContinuousClock.Instant)?
    var anchor: DisplayArea?
    var wantsVideo: Bool
    var video: SilentVideo?
    var prepare: Task<Void, Never>?
    var videoJob: Task<Void, Never>?
    var videoFollow: Task<Void, Never>?
    var finishClock: UInt64?
    var watchWindow: Task<Void, Never>?
    var videoExport: Task<Void, Never>?
    var videoExportMessage: String?
    var termination: DispatchSourceSignal?
    var permissionRequested = false
    var reportedIssue: String?
    let environment: AppEnvironment
    var wantsVoice: Bool
    var voice: VoiceRecorder?
    var voiceNotice: Notice?
    var closedVoiceFailure: String?
    var microphoneAsk: Task<Void, Never>?
    var steppedAside = false
    var pendingVoice = false
    lazy var keys = makeKeys()
    lazy var transformer = makeTransformer()
    lazy var shortcuts = Shortcuts(defaults: environment.defaults)
    var settings: SettingsWindow?
    var pendingCopy: Task<Void, Never>?
    var openingCaptures: Task<Void, Never>?
    var voiceHeld = false
    var copyNotice: String?
    var pickerNotice: Notice?
    var openedByLink = false
    var pasteTarget: PasteTarget?
    var askingDiscard = false
    var sessionEvent: Notice?
    var finishFailed = false
    var landing: Landing?
    var landingJob: Task<Void, Never>?
    var resultTimer: Task<Void, Never>?
    var recordedSeconds: Duration = .zero
    var stretchStart: ContinuousClock.Instant?
    var ticker: Task<Void, Never>?
    var spaceHeld = false
    var spaceWatch: Task<Void, Never>?
    var quitReply: ((Bool) -> Void)?
    var askingQuit = false
    var keepingForQuit = false
    var showViewer: (_ screenshots: [Data], _ index: Int) -> Void = { _, _ in }
    var showHistory: () -> Void = {}
    lazy var showAlert: (NSAlert) -> Void = { [dock] alert in
        if dock.isVisible { alert.beginSheetModal(for: dock) } else { alert.runModal() }
    }
    lazy var history = makeHistory()
    var viewer: SessionViewer?

    init(pasteboard: @escaping () -> NSPasteboard = { .general },
         presentDock: @escaping (OverlayPanel, Bool) -> Void = { panel, key in
             if key { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
         },
         environment: AppEnvironment = .live) {
        self.pasteboard = pasteboard
        self.presentDock = presentDock
        self.environment = environment
        wantsVoice = environment.defaults.bool(forKey: Self.voiceDefaultsKey)
        wantsVideo = environment.defaults.bool(forKey: Self.videoDefaultsKey)
        pickMode = Self.rememberedMode(environment.defaults)
        super.init()
        dock.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        dock.hasShadow = true
        dock.shortcut = { [weak self] in self?.key($0) == true }
        dock.keyUp = { [weak self] in self?.keyUp($0) == true }
        dock.becameKey = { [weak self] in self?.endBorrowedPointer() }
        rail.level = dock.level
        rail.hasShadow = true
        rail.allowsKey = false
        rail.contentView = nil
        rail.pressed = { [dock] in
            if dock.isVisible, dock.attachedSheet == nil, !dock.isKeyWindow { dock.makeKey() }
        }
        dock.companion = rail
    }

    public override convenience init() {
        self.init(pasteboard: { .general })
    }

    static let voiceDefaultsKey = "voiceEnabled"
    static let videoDefaultsKey = "videoEnabled"
    static let dimDefaultsKey = "dimOutsideCapture"

    var dimsOutside: Bool { environment.defaults.object(forKey: Self.dimDefaultsKey) as? Bool ?? true }

    var finishDestination: FinishDestination {
        environment.defaults.string(forKey: FinishDestination.defaultsKey).flatMap(FinishDestination.init) ?? .copy
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        monitorTermination()
        NSApp.mainMenu = Self.makeMainMenu()
        installStatusMenu()
        installHistory()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification,
                                               object: nil)
    }

    public func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        openPicker()
        return true
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPicker()
        return true
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: { url in
            guard let route = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
            return route.scheme?.lowercased() == "agent-annotate" && route.host?.lowercased() == "capture"
                && route.percentEncodedPath.isEmpty && route.user == nil && route.password == nil
                && route.port == nil && route.fragment == nil
        }) {
            openPicker(byLink: true)
        }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        decideQuit { NSApp.reply(toApplicationShouldTerminate: $0) }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        teardown()
        history?.stop()
        environment.hotKeys.unregister()
    }

    @objc func quit() { NSApp.terminate(self) }

    func place(_ content: NSView, key: Bool = false) {
        guard let anchor else { return }
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == anchor.id
        }
        let frame = screen?.visibleFrame ?? anchor.frame
        let size = content.fittingSize
        let rect = CGRect(x: (frame.midX - size.width / 2).rounded(), y: frame.minY + 26,
                          width: size.width, height: size.height)
        let swaps = dock.contentView !== content
        if swaps {
            Motion.dissolve(dock)
            dock.contentView = content
        }
        if dock.frame != rect { dock.setFrame(rect, display: true) }
        if swaps { Motion.appear(content) }
        placeRail(recording.flatMap { $0.view === content ? $0.tools : nil }, in: frame)
        if key { presentDock(dock, true) }
    }

    private func placeRail(_ tools: NSView?, in area: CGRect) {
        guard let tools else {
            Motion.dissolve(rail)
            rail.orderOut(nil)
            return
        }
        let swaps = rail.contentView !== tools
        let size = swaps ? tools.fittingSize : rail.frame.size
        let rect = CGRect(origin: CGPoint(x: area.minX + 22, y: (area.midY - size.height / 2).rounded()), size: size)
        if swaps {
            Motion.dissolve(rail)
            rail.contentView = tools
        }
        if rail.frame != rect { rail.setFrame(rect, display: true) }
        guard swaps else { return }
        if dock.isVisible { dock.showCompanion() }
        Motion.appear(tools)
    }

    func leaveDock() {
        Motion.dissolve(dock)
        Motion.dissolve(rail)
        dock.orderOut(nil)
    }

    func display(at point: CGPoint) -> DisplayArea? {
        let displays = DisplayArea.available
        return displays.first(where: { $0.frame.contains(point) }) ?? displays.first
    }

    func key(_ event: NSEvent) -> Bool {
        let bare = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        let code = KeyCombo.code(event)
        if picker != nil, session == nil {
            if pickerKey(event, code: code, bare: bare) { return true }
        }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "q" {
            quit()
            return true
        }
        if keepingForQuit { return true }
        if landing != nil, review == nil {
            if bare, code == UInt16(kVK_Escape) {
                dismissLanding()
                return true
            }
            return false
        }
        guard let session else { return false }
        if session.phase == .review { return reviewKey(event, bare: bare) }
        if bare, event.keyCode == UInt16(kVK_Space), session.phase == .recording {
            if !event.isARepeat {
                borrowPointer()
            }
            return true
        }
        guard let command = shortcuts.command(for: event) else { return false }
        switch command {
        case .disarm:
            if !event.isARepeat { cancelRequested() }
        case .copy:
            if !event.isARepeat {
                if askingDiscard { askingDiscard = false; updateSession() } else { finish() }
            }
        case .pause:
            if !event.isARepeat { handle(.pause) }
        case .newScreenshot:
            if !event.isARepeat { handle(.newScreenshot) }
        case .voice:
            guard voiceAvailable else { return false }
            if !event.isARepeat { handle(.voice) }
        case .undo, .redo:
            handle(command == .undo ? .undo : .redo)
        case .pointer:
            handle(.tool(nil))
        default:
            guard let tool = command.tool, tool != .laser || video != nil else { return false }
            handle(.tool(tool))
        }
        return true
    }

    func keyUp(_ event: NSEvent) -> Bool {
        if event.keyCode == UInt16(kVK_Space), let selection {
            selection.holdToMove(false)
            return true
        }
        guard event.keyCode == UInt16(kVK_Space), spaceHeld else { return false }
        endBorrowedPointer()
        return true
    }

    func borrowPointer() {
        spaceHeld = true
        session?.borrow(true)
        spaceWatch?.cancel()
        spaceWatch = Task { [weak self] in
            repeat {
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            } while self?.environment.spaceIsDown() == true
            self?.endBorrowedPointer()
        }
    }

    func endBorrowedPointer() {
        guard spaceHeld else { return }
        spaceHeld = false
        spaceWatch?.cancel()
        spaceWatch = nil
        session?.borrow(false)
    }

    func reviewKey(_ event: NSEvent, bare: Bool) -> Bool {
        let editing = (dock.firstResponder as? NSTextView)?.isEditable == true
        if bare, event.keyCode == UInt16(kVK_Escape) {
            if editing { return false }
            if !event.isARepeat { closeReview() }
            return true
        }
        if bare, KeyCombo.code(event) == UInt16(kVK_Return), !editing {
            if !event.isARepeat { copyReview() }
            return true
        }
        return false
    }

    func alert(_ error: any Error) { alert(error.localizedDescription) }

    func alert(_ details: String) {
        let alert = NSAlert()
        alert.messageText = details
        showAlert(alert)
    }

    func teardown() {
        prepare?.cancel()
        pendingCopy?.cancel()
        pendingCopy = nil
        openingCaptures?.cancel()
        openingCaptures = nil
        landingJob?.cancel()
        landingJob = nil
        resultTimer?.cancel()
        resultTimer = nil
        landing = nil
        voice?.changed = nil
        voice?.levelChanged = nil
        voice?.close()
        voice = nil
        transformer.cancel()
        voiceNotice = nil
        closedVoiceFailure = nil
        microphoneAsk?.cancel()
        microphoneAsk = nil
        steppedAside = false
        voiceHeld = false
        copyNotice = nil
        pickerNotice = nil
        askingDiscard = false
        closePreview()
        sessionEvent = nil
        finishFailed = false
        finishClock = nil
        keepingForQuit = false
        spaceHeld = false
        spaceWatch?.cancel()
        spaceWatch = nil
        ticker?.cancel()
        ticker = nil
        recordedSeconds = .zero
        stretchStart = nil
        watchWindow?.cancel()
        videoFollow?.cancel()
        videoFollow = nil
        pauseVideo()
        videoExport?.cancel()
        videoExport = nil
        videoExportMessage = nil
        video?.discard()
        video?.removeTemporaryFiles()
        video = nil
        session?.changed = nil
        session?.discard()
        session = nil
        closeSelection()
        overlay?.hide()
        overlay = nil
        dim?.fadeAway()
        dim = nil
        leaveDock()
        dock.ignoresMouseEvents = false
        dock.allowsKey = true
        picker = nil
        recording = nil
        review = nil
        opening = false
        lostTarget = nil
        reportedIssue = nil
        openedByLink = false
        updateStatusItem()
        answerQuit(true)
    }

    func monitorTermination() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        source.resume()
        termination = source
    }
}
