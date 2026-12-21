import AppKit

extension AnnotateApp {
    func finishAside() {
        guard let session, !finishingAside, session.phase == .recording || session.phase == .paused else { return }
        finishingAside = true
        stopStretch()
        pauseVideo()
        overlay?.hide()
        dim?.hide()
        leaveDock()
    }

    func showAside() {
        guard finishingAside, let notice = asideNotice else { return }
        let pill = resultNotice ?? NoticePill()
        pill.show(notice)
        place(pill)
        if !dock.isVisible, !askingQuit { presentDock(dock, false) }
    }

    private var asideNotice: Notice? {
        let back = NoticeAction(title: "Back to capture") { [weak self] in self?.returnToCapture() }
        if landingJob != nil || keepingForQuit { return Notice(text: "Finishing…", kind: .working) }
        if pendingCopy != nil {
            return Notice(text: notesOutcome == .running ? "Transforming…" : "Transcribing…", kind: .working)
        }
        if finishFailed, let failure = voice?.takeFailure {
            var notice = voiceFailureNotice(failure)
            notice.actions.append(back)
            return notice
        }
        if let copyNotice { return Notice(text: copyNotice, kind: .info, actions: [back]) }
        return nil
    }

    func returnToCapture() {
        guard finishingAside, let session else { return }
        finishingAside = false
        guard session.phase == .recording || session.phase == .paused else { return }
        overlay.map { presentDock($0.panel, false) }
        if session.phase == .recording {
            stretchStart = .now
            startVideo()
        }
        updateSession()
        if let recording { place(recording.view, key: true) }
    }

    func pasteLanded() {
        guard var landing, let target = landing.pasteLater else { return }
        landing.pasteLater = nil
        landing.copied = landing.export.copy(to: pasteboard())
        landing.clipboardFailed = !landing.copied
        self.landing = landing
        guard landing.copied else { return showLanding() }
        resultTimer?.cancel()
        leaveDock()
        Task { [weak self] in
            guard let self else { return }
            let outcome = await environment.pasteBack(target)
            guard var current = self.landing else { return }
            switch outcome {
            case .pasted: current.pasted = target.name
            case .notAllowed: current.needsAccessibility = true
            case .gone: current.pasteProblem = "\(target.name) quit before the paste. The result is on the clipboard."
            }
            self.landing = current
            showLanding()
            presentDock(dock, false)
        }
    }
}
