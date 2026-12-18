import AppKit

struct LastTarget: Codable, Equatable {
    var mode: String
    var display: UInt32?
    var region: CGRect?
    var window: UInt32?
    var bundle: String?
    var app: String?

    static let defaultsKey = "lastTarget"
}

extension AnnotateApp {
    @objc func openPicker() { openPicker(byLink: false) }

    func openPicker(byLink: Bool) {
        if landing != nil {
            guard landingIsSafe else {
                showLanding(focus: true)
                return
            }
            teardown()
        }
        guard !opening, session == nil, !dock.isVisible else { return }
        guard let display = display(at: NSEvent.mouseLocation) else {
            alert(CaptureIssue.targetLost)
            teardown()
            return
        }
        pasteTarget = environment.frontmostApp()
        openedByLink = byLink
        anchor = display
        opening = true
        let picker = PickerDock(select: { [weak self] in self?.select($0) },
                                setVideo: { [weak self] in self?.setVideo($0) },
                                toggleVoice: { [weak self] in self?.toggleVoice() },
                                begin: { [weak self] in self?.startCapture() },
                                cancel: { [weak self] in self?.teardown() })
        self.picker = picker
        pickerNotice = voiceRefusalNotice
        showSelection()
        restoreLastTarget()
        place(picker.view, key: true)
        loadWindowChoices()
    }

    var lastTarget: LastTarget? {
        guard let data = environment.defaults.data(forKey: LastTarget.defaultsKey) else { return nil }
        return try? JSONDecoder().decode(LastTarget.self, from: data)
    }

    func remember(_ target: CaptureTarget, mode: PickMode) {
        var last = LastTarget(mode: mode.rawValue)
        switch target {
        case let .display(id, region):
            last.display = id
            last.region = region
        case let .window(id, owner):
            last.window = id
            let choice = windowChoices.first { $0.id == id }
            last.bundle = choice?.bundle ?? NSRunningApplication(processIdentifier: owner)?.bundleIdentifier
            last.app = choice?.app ?? NSRunningApplication(processIdentifier: owner)?.localizedName
        }
        if let data = try? JSONEncoder().encode(last) { environment.defaults.set(data, forKey: LastTarget.defaultsKey) }
    }

    func restoreLastTarget() {
        let displays = DisplayArea.available
        let last = lastTarget
        switch last.flatMap({ PickMode(rawValue: $0.mode) }) {
        case .region:
            if let last, let region = last.region,
               let display = displays.first(where: { $0.id == last.display && $0.frame.contains(region) }) {
                choose(.display(display.id, region: region), rect: region, mode: .region, label: "Region", lastUsed: true)
                return
            }
        case .window:
            pickMode = .window
            chosen = nil
            updatePicker()
            return
        case .screen:
            if let display = displays.first(where: { $0.id == last?.display }) {
                choose(.display(display.id, region: nil), rect: display.frame, mode: .screen, label: display.name,
                       lastUsed: true)
                return
            }
        case nil:
            break
        }
        if let anchor {
            choose(.display(anchor.id, region: nil), rect: anchor.frame, mode: .screen, label: anchor.name, lastUsed: false)
        }
    }

    func loadWindowChoices() {
        guard environment.screenAccess() else {
            if pickMode == .window, chosen == nil { fallBackToScreen() }
            return
        }
        prepare?.cancel()
        listingWindows = true
        prepare = Task { [weak self] in
            guard let self else { return }
            do {
                let windows = try await capture.windowChoices()
                try Task.checkCancellation()
                received(windows)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                listingWindows = false
                startWhenListed = false
                if pickMode == .window, chosen == nil { fallBackToScreen() }
            }
        }
    }

    func received(_ windows: [WindowChoice]) {
        let startsNow = startWhenListed
        listingWindows = false
        startWhenListed = false
        windowChoices = windows
        selectionView?.windows = windows
        guard pickMode == .window, chosen == nil else { return }
        if let last = lastTarget, last.mode == PickMode.window.rawValue,
           let match = windows.first(where: { $0.id == last.window })
            ?? windows.first(where: { last.bundle != nil && $0.bundle == last.bundle }) {
            choose(.window(match.id, owner: match.owner), rect: match.frame, mode: .window, label: match.app, lastUsed: true)
        } else if lastTarget?.mode != PickMode.window.rawValue,
                  let front = windows.first(where: { $0.owner == pasteTarget?.pid }) ?? windows.first {
            choose(.window(front.id, owner: front.owner), rect: front.frame, mode: .window, label: front.app,
                   lastUsed: false)
        } else {
            fallBackToScreen()
            return
        }
        if startsNow { startCapture() }
    }

    func fallBackToScreen() {
        guard let anchor else { return }
        choose(.display(anchor.id, region: nil), rect: anchor.frame, mode: .screen, label: anchor.name, lastUsed: false)
    }

    func choose(_ target: CaptureTarget?, rect: CGRect?, mode: PickMode, label: String?, lastUsed: Bool) {
        pickMode = mode
        chosen = target
        chosenLabel = label
        lastUsedShown = lastUsed
        pickerNeedsSelection = false
        startWhenListed = false
        selectionView?.lastUsed = lastUsed
        selectionView?.show(target == nil ? nil : rect, mode: mode, label: label)
        updatePicker()
    }

    func select(_ mode: PickMode) {
        switch mode {
        case .screen:
            if let anchor { choose(.display(anchor.id, region: nil), rect: anchor.frame, mode: .screen, label: anchor.name,
                                   lastUsed: false) }
        case .region:
            if let last = lastTarget, let region = last.region,
               let display = DisplayArea.available.first(where: { $0.id == last.display && $0.frame.contains(region) }) {
                choose(.display(display.id, region: region), rect: region, mode: .region, label: "Region", lastUsed: true)
            } else {
                choose(nil, rect: nil, mode: .region, label: nil, lastUsed: false)
            }
        case .window:
            if let front = windowChoices.first(where: { $0.owner == pasteTarget?.pid }) ?? windowChoices.first {
                choose(.window(front.id, owner: front.owner), rect: front.frame, mode: .window, label: front.app,
                       lastUsed: false)
            } else {
                choose(nil, rect: nil, mode: .window, label: nil, lastUsed: false)
                if !environment.screenAccess(), requestPermission() { loadWindowChoices() }
            }
        }
    }

    func showSelection() {
        let displays = DisplayArea.available
        let frame = displays.reduce(CGRect.null) { $0.union($1.frame) }
        guard !frame.isNull else { return }
        let panel = OverlayPanel(frame: frame)
        panel.allowsKey = false
        panel.level = .popUpMenu
        panel.acceptsMouseMovedEvents = true
        let content = SelectionView(mode: pickMode, displays: displays, windows: windowChoices, globalFrame: frame,
                                    report: { [weak self, weak panel] target, mode, label in
                                        guard let self, let panel, self.selection === panel else { return }
                                        self.pickMode = mode
                                        self.chosen = target
                                        self.chosenLabel = label
                                        self.lastUsedShown = false
                                        self.selectionView?.lastUsed = false
                                        self.pickerNeedsSelection = false
                                        self.startWhenListed = false
                                        self.updatePicker()
                                    })
        content.dims = dimsOutside
        panel.contentView = content
        selection = panel
        selectionView = content
        panel.orderFrontRegardless()
    }

    func resetPickerSelection() {
        prepare?.cancel()
        prepare = nil
        pickerBusy = false
        listingWindows = false
        startWhenListed = false
        chosen = nil
        selectionView?.show(nil, mode: pickMode, label: nil)
    }

    var voiceAvailable: Bool { !keys.saved.isEmpty }

    var voiceRefusalNotice: Notice? {
        guard wantsVoice, voiceAvailable, let refusal = keys.rejection(voiceChoice.provider) else { return nil }
        return Notice(text: refusal, detail: "Voice is off.", kind: .alert, actions: [
            NoticeAction(title: "Open Providers", style: .primary) { [weak self] in self?.showSettings(.providers) },
        ], close: { [weak self] in
            self?.pickerNotice = nil
            self?.updatePicker()
        })
    }

    func updatePicker() {
        guard let picker else { return }
        let notice = pickerNeedsSelection
            ? Notice(text: "Displays changed. Select a target again.", kind: .alert) : pickerNotice
        picker.update(mode: pickMode, hasTarget: chosen != nil, recordsVideo: wantsVideo,
                      recordsVoice: wantsVoice && voiceAvailable, voiceAvailable: voiceAvailable, busy: pickerBusy,
                      notice: notice)
        if dock.isVisible, dock.contentView === picker.view { place(picker.view) }
    }

    func startCapture() {
        if chosen == nil, pickMode == .window, listingWindows {
            startWhenListed = true
            return
        }
        guard let chosen, !pickerBusy, requestPermission() else { return }
        pickerBusy = true
        updatePicker()
        let mode = pickMode
        prepare = Task { [weak self] in
            guard let self else { return }
            do {
                let frame = try await capture.bounds(chosen)
                try Task.checkCancellation()
                let video = wantsVideo ? try SilentVideo() : nil
                remember(chosen, mode: mode)
                begin(target: chosen, frame: frame, video: video)
            } catch is CancellationError {
            } catch { if !Task.isCancelled { alert(error) } }
            guard !Task.isCancelled else { return }
            pickerBusy = false
            updatePicker()
        }
    }

    func requestPermission() -> Bool {
        if environment.screenAccess() { return true }
        if !environment.defaults.bool(forKey: Self.screenAccessAskedKey) {
            environment.defaults.set(true, forKey: Self.screenAccessAskedKey)
            permissionRequested = true
            return askForScreenAccess()
        }
        if !permissionRequested {
            permissionRequested = true
            if environment.requestScreenAccess() { return true }
        }
        alert(CaptureIssue.permission)
        return false
    }

    static let screenAccessAskedKey = "screenAccessAsked"

    private func askForScreenAccess() -> Bool {
        if let chosen { remember(chosen, mode: pickMode) }
        selection?.orderOut(nil)
        dock.orderOut(nil)
        guard environment.requestScreenAccess() else {
            teardown()
            return false
        }
        selection?.orderFrontRegardless()
        if let picker { place(picker.view, key: true) }
        return true
    }

    func toggleVoice() {
        if wantsVoice {
            setVoice(false)
            return
        }
        guard voiceAvailable else {
            pendingVoice = true
            showSettings(.providers)
            return
        }
        if let refusal = voiceRefusalNoticeFor(voiceChoice.provider) {
            pickerNotice = refusal
            updatePicker()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let allowed = await environment.services.microphoneAccess()
            if allowed {
                pickerNotice = nil
                setVoice(true)
            } else {
                pickerNotice = Notice(text: "Microphone access is denied.", detail: "Voice is off.", kind: .alert, actions: [
                    NoticeAction(title: "Open System Settings") { [weak self] in
                        if let url = SystemSettings.microphone { self?.environment.openURL(url) }
                    },
                ])
                updatePicker()
            }
        }
    }

    func voiceRefusalNoticeFor(_ provider: Provider) -> Notice? {
        guard let refusal = keys.rejection(provider) else { return nil }
        return Notice(text: refusal, detail: "Voice is off.", kind: .alert, actions: [
            NoticeAction(title: "Open Providers", style: .primary) { [weak self] in self?.showSettings(.providers) },
        ])
    }
}
