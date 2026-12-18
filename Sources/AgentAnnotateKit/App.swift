import AppKit
import Carbon
import UniformTypeIdentifiers

@MainActor
public final class AnnotateApp: NSObject, NSApplicationDelegate {
    let pasteboard: () -> NSPasteboard
    let presentDock: (OverlayPanel, Bool) -> Void
    let capture = NativeCapture()
    let dock = OverlayPanel()
    var selection: OverlayPanel?
    var picker: PickerDock?
    var recording: RecordingDock?
    var review: ReviewDock?
    var session: CaptureSession?
    var overlay: DrawingOverlay?
    var statusItem: NSStatusItem?
    var statusMenu: NSMenu?
    var statusMenuWait: (moves: any NSObjectProtocol, limit: Task<Void, Never>, open: () -> Void)?
    var openItem: NSMenuItem?
    var hotKeyRegistered = false
    var hotKeyFailed = false
    var hotKeyPaused = false
    var opening = false
    var pickerBusy = false
    var pickerNeedsSelection = false
    var pickMode = PickMode.screen
    var chosen: CaptureTarget?
    var anchor: DisplayArea?
    var wantsVideo: Bool
    var video: SilentVideo?
    var prepare: Task<Void, Never>?
    var videoJob: Task<Void, Never>?
    var watchWindow: Task<Void, Never>?
    var videoExport: Task<Void, Never>?
    var videoExportMessage: String?
    var copyConfirmation: Task<Void, Never>?
    var termination: DispatchSourceSignal?
    var permissionRequested = false
    var reportedIssue: String?
    let environment: AppEnvironment
    var wantsVoice: Bool
    var voice: VoiceRecorder?
    var voiceNotice: String?
    var pendingVoice = false
    lazy var keys = makeKeys()
    lazy var transformer = makeTransformer()
    lazy var shortcuts = Shortcuts(defaults: environment.defaults)
    var settings: SettingsWindow?
    var pendingCopy: Task<Void, Never>?
    var voiceHeld = false
    var copyNotice: String?
    var showViewer: (_ screenshots: [Data], _ index: Int) -> Void = { _, _ in }
    var showHistory: () -> Void = {}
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
        super.init()
        dock.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        dock.hasShadow = true
        dock.shortcut = { [weak self] in self?.key($0) == true }
    }

    public override convenience init() {
        self.init(pasteboard: { .general })
    }

    static let voiceDefaultsKey = "voiceEnabled"
    static let videoDefaultsKey = "videoEnabled"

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
            openPicker()
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        teardown()
        history?.stop()
        environment.hotKeys.unregister()
    }

    @objc func openPicker() {
        dismissCopyConfirmation()
        guard !opening, session == nil, !dock.isVisible else { return }
        guard let display = display(at: NSEvent.mouseLocation) else {
            alert(CaptureIssue.targetLost)
            teardown()
            return
        }
        anchor = display
        opening = true
        let picker = PickerDock(select: { [weak self] in self?.select($0) },
                                toggleVideo: { [weak self] in
                                    guard let self else { return }
                                    setVideo(!wantsVideo)
                                }, toggleVoice: { [weak self] in self?.toggleVoice() }, begin: { [weak self] in self?.startCapture() },
                                cancel: { [weak self] in self?.teardown() })
        self.picker = picker
        select(.screen)
        place(picker.view, key: true)
    }

    @objc func quit() { NSApp.terminate(self) }

    func select(_ mode: PickMode) {
        resetPickerSelection()
        pickerNeedsSelection = false
        pickMode = mode
        switch mode {
        case .screen:
            chosen = anchor.map { .display($0.id, region: nil) }
        case .region:
            chosen = nil
            chooseOnScreen(windows: [])
        case .window:
            chosen = nil
            guard requestPermission() else { updatePicker(); return }
            pickerBusy = true
            prepare = Task { [weak self] in
                guard let self else { return }
                do {
                    let windows = try await capture.windowChoices()
                    try Task.checkCancellation()
                    if windows.isEmpty {
                        alert(CaptureIssue.targetLost)
                    } else {
                        chooseOnScreen(windows: windows)
                    }
                } catch is CancellationError {
                } catch { if !Task.isCancelled { alert(error) } }
                guard !Task.isCancelled else { return }
                pickerBusy = false
                updatePicker()
            }
        }
        updatePicker()
    }

    func resetPickerSelection() {
        prepare?.cancel()
        prepare = nil
        pickerBusy = false
        chosen = nil
        selection?.orderOut(nil)
        selection = nil
    }

    func chooseOnScreen(windows: [WindowChoice]) {
        let displays = DisplayArea.available
        let frame = displays.reduce(CGRect.null) { $0.union($1.frame) }
        guard !frame.isNull else { return }
        let panel = OverlayPanel(frame: frame)
        panel.allowsKey = false
        panel.level = .popUpMenu
        panel.acceptsMouseMovedEvents = true
        let content = SelectionView(mode: pickMode, displays: displays, windows: windows, globalFrame: frame,
                                    report: { [weak self, weak panel] target in
                                        guard let self, let panel, self.selection === panel else { return }
                                        self.chosen = target
                                        self.updatePicker()
                                    }, confirmWindow: { [weak self, weak panel] in
                                        guard let self, let panel, self.selection === panel else { return }
                                        self.startCapture()
                                    })
        panel.contentView = content
        selection = panel
        panel.orderFrontRegardless()
        if pickMode == .window { content.highlightWindow(at: NSEvent.mouseLocation) }
    }

    func updatePicker() {
        guard let picker else { return }
        picker.update(mode: pickMode, hasTarget: chosen != nil, recordsVideo: wantsVideo, recordsVoice: wantsVoice,
                      busy: pickerBusy, needsSelection: pickerNeedsSelection)
        if dock.isVisible, dock.contentView === picker.view { place(picker.view) }
    }

    func startCapture() {
        guard let chosen, !pickerBusy, requestPermission() else { return }
        pickerBusy = true
        updatePicker()
        prepare = Task { [weak self] in
            guard let self else { return }
            do {
                let frame = try await capture.bounds(chosen)
                try Task.checkCancellation()
                let video = wantsVideo ? try SilentVideo() : nil
                begin(target: chosen, frame: frame, video: video)
            } catch is CancellationError {
            } catch { if !Task.isCancelled { alert(error) } }
            guard !Task.isCancelled else { return }
            pickerBusy = false
            updatePicker()
        }
    }

    func requestPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if !permissionRequested {
            permissionRequested = true
            if CGRequestScreenCaptureAccess() { return true }
        }
        alert(CaptureIssue.permission)
        return false
    }

    func begin(target: CaptureTarget, frame: CGRect, video: SilentVideo?) {
        selection?.orderOut(nil)
        selection = nil
        picker = nil
        opening = false
        self.video = video
        if let display = display(at: CGPoint(x: frame.midX, y: frame.midY)) { anchor = display }
        let session = CaptureSession(target: target, frame: frame) { [capture] bounds in
            try await capture.capture(target, expected: bounds)
        }
        self.session = session
        overlay = DrawingOverlay(session: session, validateStart: { [weak self] in
            self?.validateGesture() == true
        })
        overlay?.canvas.end = { [weak self, weak session] point in
            guard let self, self.validateGesture() else { return }
            session?.end(at: point)
        }
        overlay?.panel.orderFrontRegardless()
        let recording = makeRecordingDock()
        self.recording = recording
        session.changed = { [weak self] in self?.updateSession() }
        session.transformed = { [weak self] notes in self?.transformedNotes(notes) }
        startVoice()
        updateSession()
        place(recording.view, key: true)
        startVideo()
        followWindow()
    }

    func makeRecordingDock() -> RecordingDock {
        let dock = RecordingDock { [weak self] action in self?.handle(action) }
        dock.setShortcuts(shortcuts)
        return dock
    }

    func updateSession() {
        guard let session else { return }
        voice?.set(voiceMode)
        session.spoken = voice?.spoken ?? []
        overlay?.update(session)
        if let recording {
            recording.update(session, savingVideo: videoExport != nil, notice: dockNotice, kind: dockNoticeKind,
                             voice: voice?.isPending == true || !session.spoken.isEmpty || voice?.failure != nil)
            if dock.contentView === recording.view { place(recording.view) }
        }
        if session.phase == .review {
            review?.update()
            if let review { showNotes(in: review) }
            if let review { place(review.view) }
        } else if let message = session.message, message != reportedIssue {
            reportedIssue = message
            alert(message)
        } else if session.message == nil {
            reportedIssue = nil
        }
    }

    func handle(_ action: DockAction) {
        guard let session else { return }
        copyNotice = nil
        switch action {
        case let .tool(tool):
            do { session.arm(tool, at: try drawingFrame(session)) } catch { alert(error) }
        case .undo:
            session.undo()
        case .redo:
            session.redo()
        case .clear:
            session.clear()
        case .pause:
            session.togglePause()
            if session.phase == .paused { pauseVideo() } else { startVideo() }
        case .review:
            showReview()
        case .finish:
            copyCapture()
        case .cancel:
            guard video?.hasUnsavedRecording == true || voice?.failure != nil else {
                teardown()
                return
            }
            pendingCopy?.cancel()
            pendingCopy = nil
            showReview()
        }
    }

    func showReview(copiedImages: [Data]? = nil) {
        guard let session, session.phase == .recording || session.phase == .paused, pendingCopy == nil else { return }
        holdVoice()
        if let pendingMark = session.pendingMark {
            Task { [weak self, weak session] in
                await pendingMark.value
                guard let self, let session, self.session === session else { return }
                self.voiceHeld = false
                self.showReview(copiedImages: copiedImages)
                if !self.voiceHeld { self.updateSession() }
            }
            return
        }
        do {
            try session.review(images: copiedImages)
            pauseVideo()
            overlay?.panel.orderOut(nil)
            guard session.phase == .review else {
                releaseVoice()
                return
            }
            voiceHeld = false
            let review = ReviewDock(session: session, video: video?.clipsAvailable == true,
                                    resume: { [weak self] in self?.resume() },
                                    discard: { [weak self] in self?.teardown() },
                                    captureClean: { [weak self] in self?.captureClean() },
                                    saveVideo: { [weak self] in self?.saveVideo() },
                                    copyCapture: { [weak self] in self?.copyReview() },
                                    retryVoice: { [weak self] in self?.retryNotes() })
            review.setVideoExporting(videoExport != nil)
            showNotes(in: review)
            if copiedImages != nil {
                review.showMessage("Copied")
            } else if videoExport == nil, let videoExportMessage {
                review.showMessage(videoExportMessage)
            }
            self.review = review
            place(review.view, key: true)
        } catch {
            releaseVoice()
            alert(error)
        }
    }

    func holdVoice() {
        voiceHeld = true
        voice?.set(voiceMode)
    }

    func releaseVoice() {
        voiceHeld = false
        updateSession()
    }

    func captureClean() {
        guard let session, !session.takingCleanShot else { return }
        prepare?.cancel()
        prepare = Task { [weak self, weak session] in
            guard let self, let session else { return }
            do {
                let frame = try await capture.bounds(session.target)
                try Task.checkCancellation()
                session.captureClean(at: frame)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    review?.showMessage(error.localizedDescription)
                    if let review { place(review.view) }
                }
            }
        }
    }

    func resume() {
        guard let session, let recording, pendingCopy == nil else { return }
        prepare?.cancel()
        review = nil
        voiceHeld = false
        session.resume()
        overlay?.panel.orderFrontRegardless()
        place(recording.view, key: true)
        startVideo()
    }

    func copyCapture() {
        guard let session, session.phase == .recording || session.phase == .paused,
              videoExport == nil, dock.attachedSheet == nil, pendingCopy == nil else { return }
        copyNotice = nil
        holdVoice()
        if session.afterCurrentGesture({ [weak self, weak session] committed in
            guard let self, let session, self.session === session else { return }
            self.voiceHeld = false
            if committed { self.copyCapture() }
            if !self.voiceHeld { self.updateSession() }
        }) {
            return
        }
        if let voice, voice.isPending {
            pendingCopy = Task { [weak self, weak session, weak voice] in
                await voice?.settled()
                guard !Task.isCancelled, let self, let session, self.session === session else { return }
                self.pendingCopy = nil
                self.copyCapture()
            }
            voiceHeld = false
            updateSession()
            return
        }
        if transformNotes() {
            pendingCopy = Task { [weak self, weak session] in
                await self?.transformer.settled()
                guard !Task.isCancelled, let self, let session, self.session === session else { return }
                self.pendingCopy = nil
                self.copyCapture()
            }
            voiceHeld = false
            updateSession()
            return
        }
        if transformFailure != nil {
            showReview()
            return
        }
        do {
            let result = try session.markedExport()
            let keepsOpen = video?.hasUnsavedRecording == true || voice?.failure != nil
            if keepsOpen, result.isEmpty {
                showReview()
                return
            }
            guard !result.isEmpty else {
                if voice != nil { copyNotice = "No speech heard" }
                releaseVoice()
                return
            }
            guard result.copy(to: pasteboard()) else {
                releaseVoice()
                alert("Could not copy the capture.")
                return
            }
            if keepsOpen {
                showReview(copiedImages: result.images)
            } else {
                teardown()
                showCopyConfirmation()
            }
        } catch {
            releaseVoice()
            alert(error)
        }
    }

    func copyReview() {
        guard let session, session.phase == .review, let review, pendingCopy == nil else { return }
        if let voice, voice.isPending {
            review.showMessage("Transcribing…")
            place(review.view)
            pendingCopy = Task { [weak self, weak session, weak voice] in
                await voice?.settled()
                guard !Task.isCancelled, let self, let session, self.session === session else { return }
                self.pendingCopy = nil
                self.copyReview()
            }
            return
        }
        if transformNotes() {
            review.showMessage("Transforming…")
            place(review.view)
            pendingCopy = Task { [weak self, weak session] in
                await self?.transformer.settled()
                guard !Task.isCancelled, let self, let session, self.session === session else { return }
                self.pendingCopy = nil
                if self.transformFailure == nil {
                    self.copyReview()
                } else {
                    self.review?.showMessage(nil)
                    self.updateSession()
                }
            }
            return
        }
        let copied = session.export.copy(to: pasteboard())
        review.showMessage(copied ? "Copied" : "Could not copy the capture.")
        place(review.view)
    }

    var voiceMode: VoiceRecorder.Mode {
        guard let session, pendingCopy == nil else { return .stopped }
        switch session.phase {
        case .recording: return voiceHeld ? .paused : .recording
        case .paused: return .paused
        case .review, .closed: return .stopped
        }
    }

    var dockNotice: String? {
        if pendingCopy != nil { return notesOutcome == .running ? "Transforming…" : "Transcribing…" }
        return voiceNotice ?? voice?.failure ?? copyNotice ?? voice?.notice
    }

    var dockNoticeKind: NoticePill.Kind {
        if pendingCopy != nil { return .busy }
        if voiceNotice != nil || voice?.failure != nil { return .alert }
        if copyNotice != nil { return .info }
        return voice?.disabled == true ? .alert : .info
    }

    func showCopyConfirmation() {
        let confirmation = NoticePill()
        confirmation.show("Copied", kind: .done)
        dock.allowsKey = false
        dock.ignoresMouseEvents = true
        place(confirmation)
        presentDock(dock, false)
        copyConfirmation = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.dismissCopyConfirmation()
        }
    }

    func dismissCopyConfirmation() {
        guard let copyConfirmation else { return }
        copyConfirmation.cancel()
        self.copyConfirmation = nil
        dock.orderOut(nil)
        dock.contentView = nil
        dock.ignoresMouseEvents = false
        dock.allowsKey = true
    }

    func startVideo() {
        guard let video, let session, session.phase == .recording else { return }
        videoJob?.cancel()
        videoJob = Task { [weak self, weak session] in
            guard let self, let session else { return }
            do {
                try Task.checkCancellation()
                let request = try await capture.resolve(session.target)
                try Task.checkCancellation()
                guard session.phase == .recording else { return }
                try await video.start(request)
                updateSession()
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { alert(error) }
            }
        }
    }

    func pauseVideo() {
        videoJob?.cancel()
        videoJob = nil
        video?.pause()
    }

    func saveVideo() {
        guard let video, video.clipsAvailable, let session, videoExport == nil,
              dock.attachedSheet == nil else { return }
        if session.phase == .recording {
            session.togglePause()
            pauseVideo()
        }
        let save = NSSavePanel()
        save.allowedContentTypes = [.quickTimeMovie]
        save.nameFieldStringValue = "Annotation.mov"
        save.beginSheetModal(for: dock) { [weak self, weak session] response in
            guard response == .OK, let self, let session, self.session === session,
                  let destination = save.url else { return }
            exportVideo { try await video.save(to: destination) }
        }
    }

    func exportVideo(save: @escaping () async throws -> Void) {
        guard let session, videoExport == nil else { return }
        if let review {
            review.setVideoExporting(true)
            place(review.view)
        }
        videoExport = Task { [weak self, weak session] in
            let message: String
            let failed: Bool
            do {
                try await save()
                message = "Video saved"
                failed = false
            } catch is CancellationError {
                message = "Video save cancelled."
                failed = true
            } catch {
                message = error.localizedDescription
                failed = true
            }
            guard !Task.isCancelled, let self, let session, self.session === session else { return }
            videoExport = nil
            videoExportMessage = message
            updateSession()
            if let review = self.review {
                review.setVideoExporting(false)
                review.showMessage(message)
                place(review.view)
            } else if failed, dock.isVisible {
                alert(message)
            }
        }
        updateSession()
    }

    func drawingFrame(_ session: CaptureSession) throws -> CGRect {
        if case .window = session.target { return try capture.currentFrame(session.target) }
        return session.frame
    }

    func validateGesture() -> Bool {
        guard let session else { return false }
        do {
            guard try drawingFrame(session) == session.frame else { throw CaptureIssue.targetMoved }
            return true
        } catch {
            session.releasePointer()
            alert(error)
            return false
        }
    }

    func followWindow() {
        guard let session, case .window = session.target else { return }
        watchWindow = Task { [weak self, weak session] in
            while !Task.isCancelled {
                guard let self, let session else { return }
                if session.phase == .recording || session.phase == .paused {
                    do {
                        let frame = try capture.currentFrame(session.target)
                        if frame != session.frame {
                            let interrupted = session.capturesPointer || session.savingMark
                            session.releasePointer()
                            session.updateFrame(frame)
                            overlay?.update(session)
                            if interrupted { alert(CaptureIssue.targetMoved) }
                        }
                        if overlay?.panel.isVisible == false { overlay?.panel.orderFrontRegardless() }
                    } catch {
                        let wasVisible = overlay?.panel.isVisible == true
                        overlay?.panel.orderOut(nil)
                        if wasVisible {
                            if session.phase == .recording { session.togglePause() }
                            pauseVideo()
                            alert(error)
                        }
                    }
                }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
    }

    @objc func screensChanged() {
        if dock.isVisible {
            let available = DisplayArea.available
            anchor = available.first { $0.id == anchor?.id } ?? available.first
        }
        if let session, session.phase == .recording {
            session.togglePause()
            pauseVideo()
        }
        if picker != nil {
            resetPickerSelection()
            pickerNeedsSelection = true
            updatePicker()
        }
    }

    func place(_ content: NSView, key: Bool = false) {
        guard let anchor else { return }
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == anchor.id
        }
        let frame = screen?.visibleFrame ?? anchor.frame
        let size = content.fittingSize
        let rect = CGRect(x: (frame.midX - size.width / 2).rounded(), y: frame.minY + 26,
                          width: size.width, height: size.height)
        if dock.contentView !== content { dock.contentView = content }
        if dock.frame != rect { dock.setFrame(rect, display: true) }
        if key { presentDock(dock, true) }
    }

    func display(at point: CGPoint) -> DisplayArea? {
        let displays = DisplayArea.available
        return displays.first(where: { $0.frame.contains(point) }) ?? displays.first
    }

    func key(_ event: NSEvent) -> Bool {
        let bare = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        if picker != nil, session == nil {
            if event.keyCode == UInt16(kVK_Escape) {
                if !event.isARepeat { teardown() }
                return true
            }
            if bare, KeyCombo.code(event) == UInt16(kVK_Return) {
                if !event.isARepeat { startCapture() }
                return true
            }
        }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "q" {
            quit()
            return true
        }
        guard let session, let command = shortcuts.command(for: event) else { return false }
        if command == .disarm {
            if let editor = dock.firstResponder as? NSTextView, editor.isEditable { return false }
            if event.isARepeat { return true }
            if session.capturesPointer {
                session.releasePointer()
            } else if session.phase == .review {
                resume()
            } else {
                showReview()
            }
            return true
        }
        guard session.phase != .review else { return false }
        switch command {
        case .copy:
            if !event.isARepeat { copyCapture() }
            return true
        case .undo, .redo:
            guard !session.savingMark else { return false }
            handle(command == .undo ? .undo : .redo)
            return true
        default:
            guard let tool = command.tool else { return false }
            handle(.tool(tool))
            return true
        }
    }

    func alert(_ error: any Error) { alert(error.localizedDescription) }

    func alert(_ details: String) {
        let alert = NSAlert()
        alert.messageText = details
        if dock.isVisible { alert.beginSheetModal(for: dock) } else { alert.runModal() }
    }

    func teardown() {
        dismissCopyConfirmation()
        prepare?.cancel()
        pendingCopy?.cancel()
        pendingCopy = nil
        voice?.changed = nil
        voice?.close()
        voice = nil
        transformer.cancel()
        voiceNotice = nil
        voiceHeld = false
        copyNotice = nil
        watchWindow?.cancel()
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
        selection?.orderOut(nil)
        selection = nil
        overlay?.panel.orderOut(nil)
        overlay = nil
        dock.orderOut(nil)
        dock.contentView = nil
        picker = nil
        recording = nil
        review = nil
        opening = false
        pickerBusy = false
        pickerNeedsSelection = false
        reportedIssue = nil
    }

    func monitorTermination() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        source.resume()
        termination = source
    }
}
