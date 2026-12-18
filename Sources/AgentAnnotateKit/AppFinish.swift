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
    var saving = false
    var slowSave = false

    var warns: Bool {
        clipboardFailed || pasteProblem != nil || needsAccessibility || archiveError != nil || movieError != nil || silence
    }
}

extension AnnotateApp {
    var voiceMode: VoiceRecorder.Mode {
        guard let session, pendingCopy == nil else { return .stopped }
        switch session.phase {
        case .recording: return voiceHeld || finishFailed ? .paused : .recording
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
              dock.attachedSheet == nil, pendingCopy == nil, landingJob == nil else { return }
        copyNotice = nil
        askingDiscard = false
        cleared?.hide.cancel()
        cleared = nil
        holdVoice()
        if session.afterCurrentGesture({ [weak self, weak session] committed in
            guard let self, let session, self.session === session else { return }
            self.voiceHeld = false
            if committed { self.finish(voiceless: voiceless) } else { self.abandonQuit() }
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
                abandonQuit()
                releaseVoice()
                return
            }
            if transformNotes() {
                waitThenFinish { [weak self] in await self?.transformer.settled() }
                return
            }
            if transformFailure != nil {
                abandonQuit()
                showReview()
                return
            }
        }
        do {
            let marked = try session.markedExport()
            let export = voiceless ? CaptureExport(text: session.text, images: marked.images) : marked
            guard !export.isEmpty || video?.clipsAvailable == true else {
                copyNotice = voice != nil ? "No speech heard" : "Nothing captured yet"
                abandonQuit()
                releaseVoice()
                return
            }
            finishFailed = false
            land(export, voiceless: voiceless)
        } catch {
            abandonQuit()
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
        updateSession()
    }

    func abandonQuit() {
        quitReply?(false)
        quitReply = nil
    }

    func land(_ export: CaptureExport, voiceless: Bool) {
        guard let session else { return }
        holdVoice()
        stopStretch()
        pauseVideo()
        resultTimer?.cancel()
        if session.phase != .review {
            do { try session.review(images: export.images) } catch {
                releaseVoice()
                alert(error)
                return
            }
        }
        overlay?.panel.orderOut(nil)
        dim?.hide()
        let silence = voice != nil && !voiceless && session.spokenNotes == nil
        let destination = openedByLink ? FinishDestination.copy : finishDestination
        let target = pasteTarget
        landingJob = Task { [weak self, weak session] in
            guard let self, let session else { return }
            var movie: URL?
            var movieError: String?
            if video?.clipsAvailable == true {
                do { movie = try await composeMovie() } catch { movieError = error.localizedDescription }
            }
            guard !Task.isCancelled, self.session === session else { return }
            var landing = Landing(export: export, finished: finishedSession(export, movie: movie), silence: silence)
            landing.movieError = movieError.map { "The video could not be written: \($0)" }
            if !export.isEmpty {
                landing.copied = export.copy(to: pasteboard())
                landing.clipboardFailed = !landing.copied
            }
            if landing.copied, destination == .paste {
                if let target {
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
            landing.movie = movie
            self.landing = landing
            refreshLanding()
            updateSession()
            await saveToHistory()
            landingJob = nil
            if let reply = quitReply {
                quitReply = nil
                reply(landingIsSafe)
            }
        }
        updateSession()
    }

    static let slowSaveNotice = Duration.seconds(1)

    func saveToHistory() async {
        guard var landing else { return }
        landing.saving = true
        landing.archiveError = nil
        self.landing = landing
        refreshLanding()
        let slow = Task { [weak self] in
            do { try await Task.sleep(for: Self.slowSaveNotice) } catch { return }
            guard let self, self.landing?.saving == true else { return }
            self.landing?.slowSave = true
            refreshLanding()
        }
        let finished = landing.finished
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
        let soundtrack = voice?.takes.flatMap(\.samples) ?? []
        try await video.save(to: destination, soundtrack: soundtrack.isEmpty ? nil : soundtrack,
                             sampleRate: VoiceAudio.sampleRate)
        return destination
    }

    func finishedSession(_ export: CaptureExport, movie: URL?) -> FinishedSession {
        guard let session else { preconditionFailure("A finished session exists while landing") }
        let takes = voice?.takes ?? []
        return FinishedSession(
            startedAt: session.startedAt, finishedAt: Date(), target: targetName(session.target),
            copiedText: export.text, instructions: session.text, spokenNotes: session.shownNotes ?? "",
            screenshots: export.images, video: movie,
            voice: takes.map { take in
                FinishedSession.VoiceTake(samples: take.samples, sampleRate: VoiceAudio.sampleRate,
                                          transcript: take.transcript,
                                          screenshot: take.timing.firstSample.flatMap { session.screenshot(shownAt: $0) },
                                          timing: take.timing)
            },
            voiceProvider: voice == nil ? nil : voiceChoice.provider.name,
            voiceModel: voice == nil ? nil : voiceChoice.model,
            notesShots: session.notesShots)
    }

    var landingIsSafe: Bool {
        guard let landing else { return true }
        guard !landing.saving else { return false }
        return landing.archiveError == nil || (landing.movie == nil && voice?.takeFailure == nil)
    }

    func landingText(_ landing: Landing) -> String {
        let shots = landing.export.images.count
        let notes = !landing.export.text.isEmpty
        let what = shots == 0 ? "notes" : (shots == 1 ? "1 screenshot" : "\(shots) screenshots") + (notes ? " and notes" : "")
        if landing.clipboardFailed { return "Couldn’t write to the clipboard." }
        if landing.export.isEmpty { return landing.archiveError == nil ? "Video kept in History" : "Video not saved" }
        if let app = landing.pasted { return "Pasted \(what) into \(app)" }
        return "Copied \(what)"
    }

    var landingNotice: Notice? {
        guard let landing else { return nil }
        var details: [String] = []
        if landing.silence { details.append("No speech was heard in this take.") }
        if landing.needsAccessibility { details.append("Paste back needs Accessibility.") }
        if let problem = landing.pasteProblem { details.append(problem) }
        if landing.clipboardFailed, landing.archiveError == nil, !landing.saving { details.append("The session is saved in History.") }
        if let error = landing.movieError { details.append(error) }
        if let error = landing.archiveError { details.append("Not saved to History: \(error)") }
        if landing.slowSave { details.append("Saving to History…") }
        var actions: [NoticeAction] = []
        if landing.needsAccessibility {
            actions.append(NoticeAction(title: "Allow paste back") { [weak self] in
                if let url = SystemSettings.accessibility { self?.environment.openURL(url) }
            })
        }
        if landing.clipboardFailed {
            actions.append(NoticeAction(title: "Retry copy", style: .primary) { [weak self] in self?.retryCopy() })
        }
        if landing.archiveError != nil {
            actions.append(NoticeAction(title: "Retry save", style: .primary) { [weak self] in self?.retrySave() })
        }
        if landing.movie != nil, landing.archiveError != nil {
            actions.append(NoticeAction(title: "Save video…") { [weak self] in self?.saveVideo() })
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

    func showLanding() {
        guard let notice = landingNotice else { return }
        review = nil
        let pill = NoticePill()
        pill.show(notice)
        place(pill, key: true)
        resultTimer?.cancel()
        if landing?.warns == false, landing?.saving == false {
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
            self?.landingJob = nil
        }
    }

    func openLandedReview() {
        guard let session, session.phase == .review else { return }
        resultTimer?.cancel()
        presentReview(session)
    }

    func presentReview(_ session: CaptureSession) {
        let review = ReviewDock(session: session,
                                resume: { [weak self] in self?.resume() },
                                discard: { [weak self] in self?.discardFromReview() },
                                captureClean: { [weak self] in self?.captureClean() },
                                copyCapture: { [weak self] in self?.copyReview() },
                                retryVoice: { [weak self] in self?.retryNotes() })
        showNotes(in: review)
        if landing == nil, let videoExportMessage { review.showMessage(videoExportMessage) }
        self.review = review
        place(review.view, key: true)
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
            showLanding()
        } else {
            resume()
        }
    }

    func showReview() {
        guard let session, session.phase == .recording || session.phase == .paused, pendingCopy == nil else { return }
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
        do {
            try session.review()
            pauseVideo()
            stopStretch()
            overlay?.panel.orderOut(nil)
            dim?.hide()
            guard session.phase == .review else {
                releaseVoice()
                return
            }
            voiceHeld = false
            presentReview(session)
        } catch {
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
        if recording == nil { recording = makeRecordingDock() }
        overlay?.panel.orderFrontRegardless()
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
        if landing != nil, let job = landingJob {
            Task { [weak self] in
                await job.value
                guard let self else { return reply(true) }
                if !landingIsSafe { showLanding() }
                reply(landingIsSafe)
            }
            return .terminateLater
        }
        guard let session, landing == nil, session.phase != .closed, hasWork else {
            if landing != nil, !landingIsSafe {
                showLanding()
                return .terminateCancel
            }
            return .terminateNow
        }
        let shots = session.screenshotCount
        var kept = shots == 1 ? "1 screenshot" : "\(shots) screenshots"
        if voice != nil { kept += " and the voice take" }
        switch environment.askQuit("Annotate is recording.", "Quitting now keeps \(kept) in History without copying them.") {
        case .cancel:
            return .terminateCancel
        case .finish:
            quitReply = reply
            finish()
            return quitReply == nil ? .terminateCancel : .terminateLater
        case .keep:
            if session.phase == .recording { togglePause() }
            Task { [weak self] in
                guard let self else { return }
                let export = (try? session.markedExport()) ?? session.export
                do {
                    let movie = video?.clipsAvailable == true ? try await composeMovie() : nil
                    try await environment.archive.save(finishedSession(CaptureExport(text: "", images: export.images), movie: movie))
                    reply(true)
                } catch {
                    reply(false)
                    sessionEvent = Notice(text: "Couldn’t keep the session in History.", detail: error.localizedDescription,
                                          kind: .alert, actions: [
                                              NoticeAction(title: "OK") { [weak self] in
                                                  self?.sessionEvent = nil
                                                  self?.updateSession()
                                              },
                                          ])
                    updateSession()
                }
            }
            return .terminateLater
        }
    }
}
