import AppKit
import UniformTypeIdentifiers

struct Landing {
    var export: CaptureExport
    var finished: FinishedSession
    var copied = false
    var clipboardFailed = false
    var pasted: String?
    var pasteProblem: String?
    var needsAccessibility = false
    var archiveError: String?
    var movie: URL?
    var movieError: String?
    var silence = false
    var soundless = false
    var saving = false
    var slowSave = false
    var pasteLater: PasteTarget?

    var warns: Bool {
        clipboardFailed || pasteProblem != nil || needsAccessibility || archiveError != nil || movieError != nil || silence
    }
}

extension AnnotateApp {
    var voiceMode: VoiceRecorder.Mode {
        guard let session, pendingCopy == nil, !keepingForQuit, wantsVoice else { return .stopped }
        switch session.phase {
        case .recording: return voiceHeld || finishFailed || finishingAside ? .paused : .recording
        case .paused: return .paused
        case .review, .closed: return .stopped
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

    func finish(voiceless: Bool = false) {
        guard let session, session.phase == .recording || session.phase == .paused,
              dock.attachedSheet == nil, pendingCopy == nil, landingJob == nil, !keepingForQuit else { return }
        finishClock = finishClock ?? environment.services.captureClock()
        openingCaptures?.cancel()
        openingCaptures = nil
        copyNotice = nil
        askingDiscard = false
        closePreview()
        holdVoice()
        if session.afterCurrentGesture({ [weak self, weak session] committed in
            guard let self, let session, self.session === session else { return }
            self.voiceHeld = false
            if committed { self.finish(voiceless: voiceless) } else { self.declineFinish() }
            if !self.voiceHeld { self.updateSession() }
        }) {
            return
        }
        if !voiceless {
            if let voice, voice.isPending {
                waitThenFinish { await voice.settled() }
                return
            }
            if voice?.takeFailure != nil {
                finishFailed = true
                answerQuit(false)
                releaseVoice()
                return
            }
            if transformNotes() {
                waitThenFinish { [weak self] in await self?.transformer.settled() }
                return
            }
            if transformFailure != nil {
                answerQuit(false)
                showReview()
                return
            }
        }
        guard session.exportIsReady else {
            prepareThenFinish(session, voiceless: voiceless)
            return
        }
        do {
            let marked = try session.markedExport()
            let export = voiceless ? CaptureExport(text: session.text, images: marked.images) : marked
            guard !export.isEmpty || video?.clipsAvailable == true else {
                copyNotice = !listened ? "Nothing captured yet" : voice?.soundless == true ? "The microphone sent no sound" : "No speech heard"
                declineFinish()
                releaseVoice()
                return
            }
            finishFailed = false
            land(export, voiceless: voiceless)
        } catch {
            declineFinish()
            returnToCapture()
            releaseVoice()
            alert(error)
        }
    }

    private func waitThenFinish(_ wait: @escaping () async -> Void) {
        guard let session else { return }
        pendingCopy = Task { [weak self, weak session] in
            await wait()
            guard !Task.isCancelled, let self, let session, self.session === session else { return }
            self.pendingCopy = nil
            self.finish()
        }
        voiceHeld = false
        finishAside()
        updateSession()
    }

    private func prepareThenFinish(_ session: CaptureSession, voiceless: Bool) {
        landingJob = whenExportIsReady(session) { [weak self] failure in
            guard let self else { return }
            landingJob = nil
            guard failure == nil, dock.attachedSheet == nil else {
                declineFinish()
                returnToCapture()
                releaseVoice()
                if let failure { alert(failure) }
                return
            }
            finish(voiceless: voiceless)
            await landingJob?.value
        }
        updateSession()
    }

    func answerQuit(_ quits: Bool) {
        let reply = quitReply
        quitReply = nil
        reply?(quits)
    }

    private func declineFinish() {
        finishClock = nil
        answerQuit(false)
    }

    func land(_ export: CaptureExport, voiceless: Bool) {
        guard let session else { return }
        let aside = finishingAside
        finishingAside = false
        holdVoice()
        stopStretch()
        pauseVideo()
        resultTimer?.cancel()
        if session.phase != .review {
            do { try session.review(images: export.images) } catch {
                finishingAside = aside
                declineFinish()
                returnToCapture()
                releaseVoice()
                alert(error)
                return
            }
        }
        overlay?.hide()
        dim?.hide()
        let silence = listened && !voiceless && session.spokenNotes == nil
        let destination = openedByLink ? FinishDestination.copy : finishDestination
        let target = pasteTarget
        landingJob = Task { [weak self, weak session] in
            guard let self, let session else { return }
            var landing = Landing(export: export, finished: finishedSession(export), silence: silence,
                                  soundless: voice?.soundless == true)
            if !export.isEmpty {
                landing.copied = export.copy(to: pasteboard())
                landing.clipboardFailed = !landing.copied
                await Task.yield()
            }
            if landing.copied, destination == .paste {
                if let target, aside, environment.frontmostApp()?.pid != target.pid {
                    landing.pasteLater = target
                } else if let target {
                    leaveDock()
                    switch await environment.pasteBack(target) {
                    case .pasted: landing.pasted = target.name
                    case .notAllowed: landing.needsAccessibility = true
                    case .gone: landing.pasteProblem = "\(target.name) quit before the paste. The result is on the clipboard."
                    }
                } else {
                    landing.pasteProblem = "There was no app to paste into. The result is on the clipboard."
                }
            }
            guard !Task.isCancelled, self.session === session else { return }
            landing.saving = true
            self.landing = landing
            refreshLanding()
            if !askingQuit { presentDock(dock, landing.pasted == nil && !aside) }
            updateSession()
            await Task.yield()
            guard !Task.isCancelled else { return }
            await saveToHistory()
            landingJob = nil
            answerQuit(landingIsSafe)
        }
        updateSession()
    }

    static let slowSaveNotice = Duration.seconds(1)

    func saveToHistory() async {
        guard var landing else { return }
        landing.saving = true
        landing.archiveError = nil
        landing.movieError = nil
        self.landing = landing
        refreshLanding()
        let slow = Task { [weak self] in
            do { try await Task.sleep(for: Self.slowSaveNotice) } catch { return }
            guard let self, self.landing?.saving == true else { return }
            self.landing?.slowSave = true
            refreshLanding()
        }
        if landing.movie == nil, video?.clipsAvailable == true {
            do {
                landing.movie = try await composeMovie()
            } catch {
                landing.movieError = "The video could not be written: \(error.localizedDescription)"
            }
            self.landing?.movie = landing.movie
            self.landing?.movieError = landing.movieError
        }
        guard !Task.isCancelled else {
            slow.cancel()
            return
        }
        var finished = landing.finished
        finished.video = landing.movie
        var failure: String?
        do { try await environment.archive.save(finished) } catch { failure = error.localizedDescription }
        slow.cancel()
        guard var current = self.landing else { return }
        current.saving = false
        current.slowSave = false
        current.archiveError = failure
        if failure == nil {
            if let movie = current.movie { try? FileManager.default.removeItem(at: movie) }
            current.movie = nil
        }
        self.landing = current
        refreshLanding()
    }

    func refreshLanding() {
        guard let landing else { return }
        if let review {
            review.showMessage(landing.copied && !landing.warns ? "Copied" : landingText(landing))
            place(review.view)
        } else {
            showLanding()
        }
    }

    func composeMovie() async throws -> URL {
        guard let video else { throw CaptureIssue.noVideo }
        let destination = video.directory.appending(path: "Session.mov")
        try? FileManager.default.removeItem(at: destination)
        try await video.save(to: destination, voice: voice?.takes.flatMap(\.stretches) ?? [])
        return destination
    }

    func finishedSession(_ export: CaptureExport) -> FinishedSession {
        guard let session else { preconditionFailure("A finished session exists while landing") }
        let takes = voice?.takes ?? []
        return FinishedSession(
            startedAt: session.startedAt, finishedAt: Date(), target: targetName(session.target),
            copiedText: export.text, instructions: session.text, spokenNotes: session.shownNotes ?? "",
            originalNotes: session.originalNotes, screenshots: export.images, video: nil,
            voice: takes.map { take in
                FinishedSession.VoiceTake(samples: take.samples, sampleRate: VoiceAudio.sampleRate,
                                          transcript: take.transcript,
                                          screenshot: take.timing.firstSample.flatMap { session.screenshot(shownAt: $0) },
                                          timing: take.timing)
            },
            voiceProvider: voice == nil ? nil : voiceChoice.provider.rawValue,
            voiceModel: voice == nil ? nil : voiceChoice.model,
            notesShots: session.notesShots)
    }

    var landingIsSafe: Bool {
        guard let landing else { return true }
        guard !landing.saving else { return false }
        if landing.movieError != nil, video?.hasUnsavedRecording == true { return false }
        return landing.archiveError == nil
            || (!landing.clipboardFailed && landing.movie == nil && voice?.takeFailure == nil)
    }

    func landingText(_ landing: Landing) -> String {
        let shots = landing.export.images.count
        let notes = !landing.export.text.isEmpty
        let what = shots == 0 ? "notes" : (shots == 1 ? "1 screenshot" : "\(shots) screenshots") + (notes ? " and notes" : "")
        if landing.clipboardFailed { return "Couldn’t write to the clipboard." }
        if landing.export.isEmpty {
            if landing.saving { return "Saving the video…" }
            return landing.archiveError == nil && landing.movieError == nil ? "Video kept in History" : "Video not saved"
        }
        if let app = landing.pasted { return "Pasted \(what) into \(app)" }
        return "Copied \(what)"
    }

    var landingNotice: Notice? {
        guard let landing else { return nil }
        var details: [String] = []
        if landing.silence { details.append(landing.soundless ? "The microphone sent no sound." : "No speech was heard in this take.") }
        if landing.needsAccessibility { details.append("Paste back needs Accessibility.") }
        if let problem = landing.pasteProblem { details.append(problem) }
        if landing.clipboardFailed, landing.archiveError == nil, !landing.saving { details.append("The session is saved in History.") }
        if let error = landing.movieError { details.append(error) }
        if let error = landing.archiveError { details.append("Not saved to History: \(error)") }
        if landing.slowSave { details.append("Saving to History…") }
        var actions: [NoticeAction] = []
        if let target = landing.pasteLater {
            actions.append(NoticeAction(title: "Paste into \(target.name)", style: .primary) { [weak self] in self?.pasteLanded() })
        }
        if landing.needsAccessibility {
            actions.append(NoticeAction(title: "Allow paste back") { [weak self] in
                if let url = SystemSettings.accessibility { self?.environment.openURL(url) }
            })
        }
        if landing.clipboardFailed {
            actions.append(NoticeAction(title: "Retry copy", style: .primary) { [weak self] in self?.retryCopy() })
        }
        if landing.archiveError != nil || landing.movieError != nil {
            actions.append(NoticeAction(title: "Retry save", style: .primary) { [weak self] in self?.retrySave() })
        }
        if landing.movie != nil, landing.archiveError != nil {
            actions.append(NoticeAction(title: "Save video…") { [weak self] in self?.saveVideo() })
        }
        if !landing.saving, !landingIsSafe {
            actions.append(NoticeAction(title: "Discard", style: .danger) { [weak self] in self?.teardown() })
        }
        actions.append(NoticeAction(title: "Review") { [weak self] in self?.openLandedReview() })
        if landing.archiveError == nil, !landing.saving {
            actions.append(NoticeAction(title: "History") { [weak self] in
                self?.dismissLanding()
                self?.showHistory()
            })
        }
        let closable = landingIsSafe
        return Notice(text: landingText(landing), detail: details.isEmpty ? nil : details.joined(separator: " "),
                      kind: landing.warns ? .alert : .done, actions: actions,
                      close: closable ? { [weak self] in self?.dismissLanding() } : nil)
    }

    var resultNotice: NoticePill? { dock.contentView as? NoticePill }

    func showLanding(focus: Bool = false) {
        guard let notice = landingNotice else { return }
        review = nil
        let pill = resultNotice ?? NoticePill()
        pill.show(notice)
        place(pill, key: focus)
        resultTimer?.cancel()
        if landing?.warns == false, landing?.saving == false, landing?.pasteLater == nil {
            resultTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                self?.dismissLanding()
            }
        }
        updateStatusItem()
    }

    func dismissLanding() {
        resultTimer?.cancel()
        resultTimer = nil
        guard landingIsSafe else {
            showLanding()
            return
        }
        teardown()
    }

    func retryCopy() {
        guard var landing else { return }
        landing.copied = landing.export.copy(to: pasteboard())
        landing.clipboardFailed = !landing.copied
        self.landing = landing
        showLanding()
    }

    func retrySave() {
        guard landing != nil, landingJob == nil else { return }
        landingJob = Task { [weak self] in
            await self?.saveToHistory()
            guard !Task.isCancelled, let self else { return }
            landingJob = nil
            answerQuit(landingIsSafe)
        }
    }

    func openLandedReview() {
        guard let session, session.phase == .review else { return }
        resultTimer?.cancel()
        presentReview(session)
    }

    func presentReview(_ session: CaptureSession, focus: Bool = true) {
        let review = ReviewDock(session: session,
                                resume: { [weak self] in self?.resume() },
                                discard: { [weak self] in self?.discardFromReview() },
                                captureClean: { [weak self] in self?.captureClean() },
                                copyCapture: { [weak self] in self?.copyReview() },
                                retryVoice: { [weak self] in self?.retryNotes() })
        showNotes(in: review)
        if landing == nil, let videoExportMessage { review.showMessage(videoExportMessage) }
        self.review = review
        place(review.view, key: focus)
    }

    var reviewPutsWorkAtRisk: Bool {
        if landing != nil { return !landingIsSafe }
        return hasWork
    }

    func discardFromReview() {
        guard let review else { return }
        if reviewPutsWorkAtRisk, !review.askingDiscard {
            review.askDiscard(discardQuestion) { [weak self] in self?.teardown() }
            place(review.view)
            return
        }
        teardown()
    }

    func closeReview() {
        guard review != nil else { return }
        if landing != nil {
            review = nil
            showLanding(focus: true)
        } else {
            resume()
        }
    }

    func showReview() {
        guard let session, session.phase == .recording || session.phase == .paused, pendingCopy == nil else { return }
        closePreview()
        holdVoice()
        if let pendingMark = session.pendingMark {
            Task { [weak self, weak session] in
                await pendingMark.value
                guard let self, let session, self.session === session else { return }
                self.voiceHeld = false
                self.showReview()
                if !self.voiceHeld { self.updateSession() }
            }
            return
        }
        guard session.exportIsReady else {
            openingCaptures?.cancel()
            openingCaptures = whenExportIsReady(session) { [weak self] failure in
                guard let self else { return }
                openingCaptures = nil
                voiceHeld = false
                if let failure {
                    returnToCapture()
                    alert(failure)
                } else {
                    showReview()
                }
                if !voiceHeld { updateSession() }
            }
            return
        }
        do {
            try session.review()
            pauseVideo()
            stopStretch()
            overlay?.hide()
            dim?.hide()
            guard session.phase == .review else {
                returnToCapture()
                releaseVoice()
                return
            }
            voiceHeld = false
            let focus = !finishingAside
            finishingAside = false
            presentReview(session, focus: focus)
        } catch {
            returnToCapture()
            releaseVoice()
            alert(error)
        }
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
        guard let session, session.phase == .review, pendingCopy == nil, landingJob == nil else { return }
        prepare?.cancel()
        review = nil
        landing = nil
        resultTimer?.cancel()
        voiceHeld = false
        session.resume()
        startVoice()
        if recording == nil { recording = makeRecordingDock() }
        overlay.map { presentDock($0.panel, false) }
        stretchStart = .now
        if let recording { place(recording.view, key: true) }
        startVideo()
        updateSession()
    }

    func copyReview() {
        guard let session, session.phase == .review, let review, pendingCopy == nil, landingJob == nil else { return }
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
                    self.answerQuit(false)
                    self.review?.showMessage(nil)
                    self.updateSession()
                }
            }
            return
        }
        land(session.export, voiceless: false)
    }

    func saveVideo() {
        guard let movie = landing?.movie, dock.attachedSheet == nil else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.quickTimeMovie]
        save.nameFieldStringValue = "Annotate.mov"
        save.beginSheetModal(for: dock) { [weak self] response in
            guard response == .OK, let self, let destination = save.url else { return }
            exportVideo { try FileManager.default.copyItem(at: movie, to: destination) }
        }
    }

    func exportVideo(save: @escaping () async throws -> Void) {
        guard videoExport == nil else { return }
        videoExport = Task { [weak self] in
            var message = "Video saved"
            do {
                try await save()
            } catch {
                message = error.localizedDescription
            }
            guard !Task.isCancelled, let self else { return }
            videoExport = nil
            videoExportMessage = message
            if message == "Video saved", var landing {
                landing.movie = nil
                self.landing = landing
            }
            if landing != nil, review == nil { showLanding() } else { review?.showMessage(message) }
        }
    }

    func decideQuit(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        guard quitReply == nil else { return .terminateCancel }
        if landingJob != nil {
            quitReply = reply
            return .terminateLater
        }
        if landing != nil {
            if landingIsSafe { return .terminateNow }
            showLanding(focus: true)
            return .terminateCancel
        }
        if let pendingMark = session?.pendingMark {
            quitReply = reply
            askAgain(after: pendingMark)
            return .terminateLater
        }
        guard let session, session.phase != .closed, hasWork else { return .terminateNow }
        let choice = askQuit(about: session)
        guard choice != .cancel else { return .terminateCancel }
        if landing != nil || landingJob != nil || self.session !== session { return decideQuit(reply: reply) }
        if choice == .keep {
            quitReply = reply
            keepForQuit(session)
            return .terminateLater
        }
        if pendingCopy == nil {
            if session.phase == .review { copyReview() } else { finish() }
        }
        guard landingJob != nil || pendingCopy != nil else { return .terminateCancel }
        quitReply = reply
        return .terminateLater
    }

    private func askAgain(after pendingMark: Task<Void, Never>) {
        Task { [weak self] in
            await pendingMark.value
            guard let self, let reply = quitReply else { return }
            quitReply = nil
            switch decideQuit(reply: reply) {
            case .terminateNow: reply(true)
            case .terminateCancel: reply(false)
            default: break
            }
        }
    }

    private func askQuit(about session: CaptureSession) -> QuitChoice {
        if let sheet = dock.attachedSheet { dock.endSheet(sheet) }
        closePreview()
        let wasRecording = session.phase == .recording
        if wasRecording { togglePause() }
        let hidden = [overlay?.panel, dock].compactMap { $0 }.filter(\.isVisible)
        askingQuit = true
        for panel in hidden { panel.orderOut(nil) }
        dim?.hide()
        let shots = session.screenshotCount
        var kept = shots == 1 ? "1 screenshot" : "\(shots) screenshots"
        if voice?.takes.isEmpty == false { kept += " and the voice take" }
        let choice = environment.askQuit("Annotate is recording.", "Quitting now keeps \(kept) in History without copying them.")
        askingQuit = false
        guard self.session === session else { return choice }
        if session.phase != .review { for panel in hidden where panel !== dock { panel.orderFrontRegardless() } }
        if hidden.contains(dock) { presentDock(dock, true) }
        if choice == .cancel, wasRecording, session.phase == .paused { togglePause(keepsScreenshot: true) }
        updateDim()
        return choice
    }

    private func keepForQuit(_ session: CaptureSession) {
        pendingCopy?.cancel()
        pendingCopy = nil
        keepingForQuit = true
        updateSession()
        Task { [weak self] in
            guard let self else { return }
            await voice?.collected()
            guard self.session === session else { return }
            updateSession()
            do {
                if session.phase != .review { try await session.prepareExport() }
                let export = session.phase == .review ? session.export : try session.markedExport()
                var finished = finishedSession(export)
                if video?.clipsAvailable == true { finished.video = try await composeMovie() }
                try await environment.archive.save(finished)
                answerQuit(true)
            } catch {
                keepingForQuit = false
                answerQuit(false)
                quitKeepFailed(error.localizedDescription)
            }
        }
    }

    private func quitKeepFailed(_ reason: String) {
        let text = "Couldn’t keep the session in History."
        returnToCapture()
        if let review {
            review.showMessage("\(text) \(reason)")
            place(review.view)
            return
        }
        sessionEvent = Notice(text: text, detail: reason, kind: .alert, actions: [
            NoticeAction(title: "OK") { [weak self] in
                self?.sessionEvent = nil
                self?.updateSession()
            },
        ])
        updateSession()
    }
}
