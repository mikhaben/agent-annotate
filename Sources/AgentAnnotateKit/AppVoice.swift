import AppKit

extension AnnotateApp {
    var voiceOn: Bool {
        guard wantsVoice, let voice else { return false }
        return !voice.disabled && voice.inputFailure == nil
    }

    var listened: Bool {
        guard let voice else { return false }
        return (wantsVoice && !voice.disabled) || !voice.takes.isEmpty || voice.soundless
    }

    var voiceTrouble: Notice? {
        if let voiceNotice { return voiceNotice }
        guard let voice else { return nil }
        if let failure = voice.takeFailure {
            guard failure != closedVoiceFailure else { return nil }
            var notice = voiceFailureNotice(failure, finishing: false)
            notice.close = { [weak self] in self?.closeVoiceTrouble(failure) }
            return notice
        }
        let soundless = voice.sendsNoSound ? "The microphone is sending no sound." : nil
        guard let text = voice.inputFailure ?? voice.notice ?? soundless, text != closedVoiceFailure else { return nil }
        return Notice(text: text, detail: text == soundless ? "Check that it isn’t muted or switched off." : nil, kind: .alert,
                      close: { [weak self] in self?.closeVoiceTrouble(text) })
    }

    private func closeVoiceTrouble(_ text: String) {
        closedVoiceFailure = text
        updateSession()
    }

    func voiceOff(_ reason: String, actions: [NoticeAction] = []) -> Notice {
        Notice(text: "Voice is off: \(reason)", kind: .alert, actions: actions, close: { [weak self] in
            self?.voiceNotice = nil
            self?.updateSession()
        })
    }

    var microphoneSettings: NoticeAction {
        NoticeAction(title: "Open System Settings") { [weak self] in
            if let url = SystemSettings.microphone { self?.environment.openURL(url) }
        }
    }

    func voiceMissingKey(_ provider: Provider) -> Notice {
        voiceOff("no \(provider.name) key is saved.", actions: [
            NoticeAction(title: "Open Providers", style: .primary) { [weak self] in self?.showSettings(.providers) },
        ])
    }

    private var takesVoice: Bool {
        guard let session, session.phase == .recording || session.phase == .paused else { return false }
        return pendingCopy == nil && landingJob == nil && !keepingForQuit
    }

    func switchVoice() {
        guard takesVoice, voiceAvailable else { return }
        voiceNotice = nil
        closedVoiceFailure = nil
        if let microphoneAsk {
            microphoneAsk.cancel()
            self.microphoneAsk = nil
        } else if voiceOn {
            setVoice(false)
        } else if var refusal = voiceRefusalNoticeFor(voiceChoice.provider) {
            refusal.close = { [weak self] in
                self?.voiceNotice = nil
                self?.updateSession()
            }
            voiceNotice = refusal
        } else if let problem = environment.services.microphoneProblem() {
            voiceNotice = voiceOff(problem)
        } else {
            do {
                let credential = try voiceCredential()
                if credential.key?.isEmpty == false {
                    askForMicrophone()
                } else {
                    voiceNotice = voiceMissingKey(credential.choice.provider)
                }
            } catch {
                voiceNotice = voiceOff(error.localizedDescription)
            }
        }
        updateSession()
    }

    private func askForMicrophone() {
        guard let session else { return }
        microphoneAsk = Task { [weak self, weak session] in
            guard let self, let session, !Task.isCancelled else { return }
            let hidden = environment.services.microphoneUndecided() ? stepAside() : []
            let allowed = await environment.services.microphoneAccess()
            guard self.session === session else { return }
            stepBack(hidden)
            guard !Task.isCancelled else { return }
            microphoneAsk = nil
            if !allowed {
                voiceNotice = voiceOff("microphone access is denied.", actions: [microphoneSettings])
            } else {
                setVoice(true)
                if takesVoice {
                    voice?.allow()
                    startVoice()
                }
            }
            updateSession()
        }
    }

    private func stepAside() -> [OverlayPanel] {
        let hidden = [overlay?.panel, dock].compactMap { $0 }.filter(\.isVisible)
        steppedAside = true
        for panel in hidden { panel.orderOut(nil) }
        dim?.hide()
        return hidden
    }

    private func stepBack(_ hidden: [OverlayPanel]) {
        guard steppedAside else { return }
        steppedAside = false
        for panel in hidden where panel !== dock { panel.orderFrontRegardless() }
        if hidden.contains(dock) { presentDock(dock, true) }
        updateDim()
    }
}
