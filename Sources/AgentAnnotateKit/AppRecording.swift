import AppKit

extension AnnotateApp {
    func begin(target: CaptureTarget, frame: CGRect, video: SilentVideo?) {
        dim = handOverSelection(to: target)
        picker = nil
        pickerNotice = nil
        opening = false
        self.video = video
        if let display = display(at: CGPoint(x: frame.midX, y: frame.midY)) { anchor = display }
        let session = CaptureSession(target: target, frame: frame) { [weak self] bounds in
            guard let self, let session = self.session else { throw CaptureIssue.targetLost }
            return try await capture.capture(session.target, expected: bounds)
        }
        self.session = session
        overlay = DrawingOverlay(session: session, validateStart: { [weak self] in
            self?.validateGesture() == true
        })
        let draw = overlay?.canvas.start
        overlay?.canvas.start = { [weak self] point in
            guard self?.isSecondClick(at: CGPoint(x: point.x + frame.minX, y: point.y + frame.minY)) != true else { return }
            draw?(point)
        }
        overlay?.canvas.end = { [weak self, weak session] point in
            guard let self, self.validateGesture() else { return }
            session?.end(at: point)
        }
        overlay?.panel.sharingType = video == nil ? .none : .readOnly
        overlay.map { presentDock($0.panel, false) }
        let recording = makeRecordingDock()
        self.recording = recording
        session.changed = { [weak self] in self?.updateSession() }
        session.transformed = { [weak self] notes in self?.transformedNotes(notes) }
        startVoice()
        stretchStart = .now
        updateSession()
        place(recording.view, key: true)
        startVideo()
        followWindow()
        startTicker()
    }

    func makeRecordingDock() -> RecordingDock {
        let dock = RecordingDock(video: video != nil) { [weak self] action in
            guard let self else { return }
            if self.dock.isVisible, !self.dock.isKeyWindow { self.dock.makeKey() }
            handle(action)
        }
        dock.offersVoice = voiceAvailable
        dock.setShortcuts(shortcuts)
        dock.resized = { [weak self, weak dock] in
            guard let self, let dock, self.dock.contentView === dock.view else { return }
            place(dock.view)
        }
        return dock
    }

    func updateSession() {
        guard let session else { return }
        if let cleared, cleared.revision != session.marks.revision { forgetCleared() }
        voice?.set(voiceMode)
        session.spoken = voice?.spoken ?? []
        overlay?.update(session)
        updateDim()
        if let recording {
            recording.update(session, state: dockState)
            if dock.contentView === recording.view { place(recording.view) }
        }
        if session.phase == .review {
            review?.update()
            if let review { showNotes(in: review) }
            if let review, dock.contentView === review.view { place(review.view) }
        } else if let message = session.message, message != reportedIssue {
            reportedIssue = message
            alert(message)
        } else if session.message == nil {
            reportedIssue = nil
        }
        updateStatusItem()
    }

    func updateDim() {
        guard let session, let dim else { return }
        guard !askingQuit, !steppedAside else {
            dim.hide()
            return
        }
        switch session.phase {
        case .recording:
            dim.show(around: session.frame, look: session.capturesPointer ? .armed : .idle, dims: dimsOutside)
        case .paused:
            dim.show(around: session.frame, look: .paused, dims: dimsOutside)
        case .review, .closed:
            dim.hide()
        }
    }

    var dockState: DockState {
        DockState(video: video != nil, videoSeconds: videoSeconds, voiceAvailable: recording?.offersVoice == true,
                  voice: voiceOn, level: voice?.level ?? 0, notice: dockNotice,
                  busy: pendingCopy != nil || landingJob != nil || keepingForQuit)
    }

    var videoSeconds: Int {
        let running = stretchStart.map { ContinuousClock.now - $0 } ?? .zero
        return Int((recordedSeconds + running).components.seconds)
    }

    var hasWork: Bool {
        guard let session else { return false }
        return session.screenshotCount > 0 || video?.hasUnsavedRecording == true || !(voice?.takes.isEmpty ?? true)
            || !session.text.isEmpty
    }

    var discardQuestion: String {
        let shots = session?.screenshotCount ?? 0
        let hasVideo = video?.hasUnsavedRecording == true || video?.clipsAvailable == true
        let hasVoice = !(voice?.takes.isEmpty ?? true)
        var parts: [String] = []
        if shots > 0 { parts.append(shots == 1 ? "1 screenshot" : "\(shots) screenshots") }
        if hasVideo { parts.append("the video") }
        if hasVoice { parts.append(voice?.takes.count == 1 ? "the voice take" : "the voice takes") }
        if parts.isEmpty { return "Discard the instructions?" }
        let list = parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + (parts.last ?? "") : parts[0]
        return "Discard \(list)?"
    }

    var dockNotice: Notice? {
        if askingDiscard {
            return Notice(text: discardQuestion, actions: [
                NoticeAction(title: "Keep") { [weak self] in self?.keepSession() },
                NoticeAction(title: "Discard", style: .danger) { [weak self] in self?.teardown() },
            ])
        }
        if landingJob != nil || keepingForQuit { return Notice(text: "Finishing…", kind: .busy) }
        if pendingCopy != nil { return Notice(text: notesOutcome == .running ? "Transforming…" : "Transcribing…", kind: .busy) }
        if finishFailed, let failure = voice?.takeFailure { return voiceFailureNotice(failure) }
        if let sessionEvent { return sessionEvent }
        if let cleared {
            return Notice(text: cleared.count == 1 ? "Cleared 1 mark" : "Cleared \(cleared.count) marks", actions: [
                NoticeAction(title: "Undo") { [weak self] in self?.undoClear() },
            ], countdown: cleared.countdown)
        }
        if let copyNotice { return Notice(text: copyNotice, kind: .info) }
        if let notice = voiceTrouble { return notice }
        if session?.phase == .paused { return Notice(text: "Paused", kind: .paused) }
        return nil
    }

    func voiceFailureNotice(_ failure: String, finishing: Bool = true) -> Notice {
        let problem = voice?.problem
        let primary = problem?.opensProviders == true
            ? NoticeAction(title: "Open Providers", style: .primary) { [weak self] in self?.showSettings(.providers) }
            : NoticeAction(title: "Transcribe again", style: .primary) { [weak self] in
                if finishing { self?.transcribeAgain() } else { self?.voice?.retry() }
            }
        let text = problem.map { "Transcription failed. \($0.message)" } ?? failure
        let kept = voice?.canRetry == true ? "The audio is kept." : nil
        var actions: [NoticeAction] = []
        if finishing { actions.append(NoticeAction(title: "Copy without voice") { [weak self] in self?.finish(voiceless: true) }) }
        if voice?.canRetry == true || problem?.opensProviders == true { actions.insert(primary, at: 0) }
        return Notice(text: text, detail: kept, kind: .alert, actions: actions)
    }

    func transcribeAgain() {
        finishFailed = false
        voice?.retry()
        finish()
    }

    func handle(_ action: DockAction) {
        guard let session else { return }
        copyNotice = nil
        switch action {
        case .tool, .undo, .redo, .pause, .newScreenshot, .voice, .clear:
            if finishFailed {
                finishFailed = false
                finishClock = nil
                updateSession()
            }
        case .viewer, .finish, .cancel: break
        }
        if closePreview(), case .viewer = action { return }
        switch action {
        case .undo, .redo, .viewer, .clear:
            if let saving = session.pendingMark {
                Task { [weak self, weak session] in
                    await saving.value
                    guard let self, let session, self.session === session else { return }
                    handle(action)
                }
                return
            }
        default: break
        }
        switch action {
        case let .tool(tool):
            guard tool != .laser || video != nil else { return }
            do { session.select(tool, at: try drawingFrame(session)) } catch { alert(error) }
        case .undo:
            session.undo()
        case .redo:
            session.redo()
        case .pause:
            togglePause()
        case .newScreenshot:
            session.newScreenshot()
        case .voice:
            switchVoice()
        case .clear:
            clearScreen()
        case .viewer:
            guard session.phase != .review else { return }
            openCaptures(session)
        case .finish:
            if askingDiscard {
                keepSession()
            } else {
                finish()
            }
        case .cancel:
            cancelRequested()
        }
    }

    func togglePause(keepsScreenshot: Bool = false) {
        guard let session else { return }
        session.togglePause(keepsScreenshot: keepsScreenshot)
        if session.phase == .paused {
            pauseVideo()
            stopStretch()
        } else {
            stretchStart = .now
            startVideo()
        }
        updateSession()
    }

    func stopStretch() {
        if let stretchStart { recordedSeconds += ContinuousClock.now - stretchStart }
        stretchStart = nil
    }

    func cancelRequested() {
        guard let session, pendingCopy == nil, landingJob == nil else { return }
        if session.drawing || session.savingMark {
            session.releasePointer()
            return
        }
        if askingDiscard {
            keepSession()
            return
        }
        guard hasWork else {
            teardown()
            return
        }
        finishFailed = false
        finishClock = nil
        askingDiscard = true
        updateSession()
    }

    func keepSession() {
        askingDiscard = false
        updateSession()
    }

    func clearScreen() {
        guard let session else { return }
        let count = session.clearScreen()
        guard count > 0 else { return }
        forgetCleared()
        cleared = (count, Countdown { [weak self] in
            self?.forgetCleared()
            self?.updateSession()
        }, session.marks.revision)
        updateSession()
    }

    func forgetCleared() {
        cleared?.countdown.stop()
        cleared = nil
    }

    func undoClear() {
        guard cleared != nil else { return }
        forgetCleared()
        session?.undo()
        updateSession()
    }

    func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let session, session.phase == .recording || session.phase == .paused else { continue }
                if video != nil, let recording { recording.update(session, state: dockState) }
                updateStatusItem()
            }
        }
    }

    var statusLabel: String? {
        guard let session, landing == nil else { return nil }
        switch session.phase {
        case .paused: return "Paused"
        case .recording: return video != nil ? RecordingDock.clock(videoSeconds) : nil
        case .review, .closed: return nil
        }
    }

    var statusTitle: NSAttributedString? {
        guard let label = statusLabel, label != "Paused" else { return nil }
        let title = NSMutableAttributedString(string: " ●", attributes: [
            .font: NSFont.systemFont(ofSize: 9), .foregroundColor: Theme.recording, .baselineOffset: 1.5,
        ])
        title.append(NSAttributedString(string: " " + label, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
        ]))
        return title
    }

    func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let label = statusLabel
        button.image = label == "Paused" ? Glyph.pause.image(.black) : MenuBarIcon.image()
        button.image?.isTemplate = true
        button.attributedTitle = statusTitle ?? NSAttributedString()
        button.imagePosition = .imageLeading
        statusItem?.length = label == nil || label == "Paused" ? NSStatusItem.squareLength : NSStatusItem.variableLength
    }

    func startVideo() {
        guard let video, let session, session.phase == .recording else { return }
        videoJob?.cancel()
        finishClock = nil
        let opened = environment.services.captureClock()
        let frame = session.frame
        let overlayWindow = overlay.map { CGWindowID($0.panel.windowNumber) }
        videoJob = Task { [weak self, weak session] in
            guard let self, let session else { return }
            do {
                try Task.checkCancellation()
                let request = try await capture.resolve(session.target, including: overlayWindow)
                try Task.checkCancellation()
                guard session.phase == .recording else { return }
                try await video.start(request, at: opened)
                if session.frame != frame { followVideo() }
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
        video?.pause(at: finishClock ?? environment.services.captureClock())
    }

    func followVideo() {
        guard let video, let session, session.phase == .recording, videoFollow == nil else { return }
        let overlayWindow = overlay.map { CGWindowID($0.panel.windowNumber) }
        let frame = session.frame
        videoFollow = Task { [weak self, weak session] in
            guard let self, let session else { return }
            do {
                try await video.follow(capture.resolve(session.target, including: overlayWindow))
            } catch {
                if !Task.isCancelled, session.phase == .recording, finishClock == nil {
                    pauseVideo()
                    startVideo()
                }
            }
            guard !Task.isCancelled else { return }
            videoFollow = nil
            if session.frame != frame { followVideo() }
        }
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
            if case CaptureIssue.targetLost = error { targetLost() } else { alert(error) }
            return false
        }
    }

    func followWindow() {
        guard let session, case .window = session.target else { return }
        watchWindow?.cancel()
        watchWindow = Task { [weak self, weak session] in
            while !Task.isCancelled {
                guard let self, let session, case .window = session.target else { return }
                if session.phase == .recording || session.phase == .paused, sessionEvent == nil {
                    do {
                        let frame = try capture.currentFrame(session.target)
                        if frame != session.frame {
                            let interrupted = session.drawing || session.savingMark
                            session.releasePointer()
                            session.updateFrame(frame)
                            overlay?.update(session)
                            updateDim()
                            followVideo()
                            if interrupted { alert(CaptureIssue.targetMoved) }
                        }
                    } catch {
                        targetLost()
                    }
                }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
    }

    func targetName(_ target: CaptureTarget) -> String {
        switch target {
        case let .window(_, owner): NSRunningApplication(processIdentifier: owner)?.localizedName ?? "The window"
        case let .display(id, region):
            region == nil ? DisplayArea.available.first { $0.id == id }?.name ?? "Screen" : "Region"
        }
    }

    func targetLost() {
        guard let session, sessionEvent == nil else { return }
        let name = targetName(session.target)
        if session.phase == .recording { togglePause() }
        let shots = session.screenshotCount
        sessionEvent = Notice(text: "\(name) closed.",
                              detail: shots == 0 ? "Nothing was captured yet." :
                                "The \(shots == 1 ? "screenshot" : "\(shots) screenshots") so far \(shots == 1 ? "is" : "are") kept.",
                              kind: .alert, actions: [
                                  NoticeAction(title: "Capture the screen", style: .primary) { [weak self] in self?.captureScreenInstead() },
                                  NoticeAction(title: "Finish") { [weak self] in
                                      self?.sessionEvent = nil
                                      self?.finish()
                                  },
                              ])
        overlay?.hide()
        updateSession()
    }

    func captureScreenInstead() {
        guard let session else { return }
        let center = CGPoint(x: session.frame.midX, y: session.frame.midY)
        guard let display = DisplayArea.available.first(where: { $0.frame.contains(center) }) ?? DisplayArea.fallback
        else { return }
        sessionEvent = nil
        moveSession(to: display)
        if session.phase == .paused { togglePause() }
    }

    func moveSession(to display: DisplayArea) {
        guard let session else { return }
        watchWindow?.cancel()
        let wasRecording = session.phase == .recording
        if wasRecording { pauseVideo() }
        session.retarget(.display(display.id, region: nil), frame: display.frame)
        anchor = display
        overlay.map { presentDock($0.panel, false) }
        if wasRecording { startVideo() }
        updateSession()
        if let recording, dock.contentView === recording.view { place(recording.view) }
    }

    @objc func screensChanged() {
        let available = DisplayArea.available
        if dock.isVisible {
            anchor = available.first { $0.id == anchor?.id } ?? available.first
        }
        if session?.phase == .recording { togglePause() }
        if dim != nil {
            dim?.hide()
            dim = DimPanel(corner: session?.target.corner ?? 0, present: presentDock)
            updateDim()
        }
        if let session, session.phase != .closed, case let .display(id, _) = session.target,
           !available.contains(where: { $0.id == id }), let fallback = DisplayArea.fallback {
            moveSession(to: fallback)
            sessionEvent = Notice(text: "The display was disconnected.", detail: "Capture moved to \(fallback.name).",
                                  kind: .alert, actions: [
                                      NoticeAction(title: "OK") { [weak self] in
                                          self?.sessionEvent = nil
                                          self?.updateSession()
                                      },
                                  ])
            updateSession()
        }
        if picker != nil {
            reopenSelection()
        }
    }
}
