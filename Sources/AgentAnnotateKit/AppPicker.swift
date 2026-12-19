import AppKit
import Carbon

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
    @objc func selectWindow() { openPicker(mode: .window) }
    @objc func selectRegion() { openPicker(mode: .region) }

    @objc func captureScreen() {
        if let selection {
            guard !selection.isDragging, let display = display(at: NSEvent.mouseLocation) else { return }
            start(display.pick, remembers: false)
            return
        }
        guard prepareForCapture(), let display = anchor else { return }
        start(display.pick, remembers: false)
    }

    func openPicker(byLink: Bool = false, mode: PickMode? = nil) {
        if picker != nil, let selection {
            if let mode, !selection.isDragging { select(mode) }
            return
        }
        guard prepareForCapture() else { return }
        openedByLink = byLink
        opening = true
        if let mode { remember(mode) }
        picker = PickerDock(select: { [weak self] in self?.select($0) },
                            setVideo: { [weak self] in self?.setVideo($0) },
                            toggleVoice: { [weak self] in self?.toggleVoice() },
                            cancel: { [weak self] in self?.teardown() })
        pickerNotice = voiceRefusalNotice
        stopFollowingMicrophone = environment.services.followMicrophone { [weak self] in self?.checkMicrophone() }
        checkMicrophone()
        updatePicker()
        showPicker()
    }

    private func prepareForCapture() -> Bool {
        if landing != nil {
            guard landingIsSafe else {
                showLanding(focus: true)
                return false
            }
            teardown()
        }
        guard !opening, session == nil, !dock.isVisible else { return false }
        guard let display = display(at: NSEvent.mouseLocation) else {
            alert(CaptureIssue.targetLost)
            teardown()
            return false
        }
        pasteTarget = environment.frontmostApp()
        anchor = display
        return true
    }

    private func showPicker() {
        guard let picker else { return }
        fadeBar(to: 0, over: 0)
        place(picker.view)
        presentDock(dock, false)
        fadeBar(to: 1)
        showSelection(last: lastPick(in: pickMode))
    }

    static let modeDefaultsKey = "pickMode"

    static func rememberedMode(_ defaults: UserDefaults) -> PickMode {
        defaults.string(forKey: modeDefaultsKey).flatMap(PickMode.init) ?? storedTarget(defaults).flatMap { PickMode(rawValue: $0.mode) }
            ?? .window
    }

    private static func storedTarget(_ defaults: UserDefaults) -> LastTarget? {
        guard let data = defaults.data(forKey: LastTarget.defaultsKey) else { return nil }
        return try? JSONDecoder().decode(LastTarget.self, from: data)
    }

    var lastTarget: LastTarget? { Self.storedTarget(environment.defaults) }

    func remember(_ mode: PickMode) {
        pickMode = mode
        environment.defaults.set(mode.rawValue, forKey: Self.modeDefaultsKey)
    }

    func remember(_ pick: Pick) {
        var last = LastTarget(mode: pick.mode.rawValue)
        switch pick.target {
        case let .display(id, region):
            last.display = id
            last.region = region
        case let .window(id, owner):
            last.window = id
            last.bundle = selection?.windows.first { $0.id == id }?.bundle
                ?? NSRunningApplication(processIdentifier: owner)?.bundleIdentifier
            last.app = pick.label
        }
        if let data = try? JSONEncoder().encode(last) { environment.defaults.set(data, forKey: LastTarget.defaultsKey) }
        remember(pick.mode)
    }

    func lastPick(in mode: PickMode) -> Pick? {
        guard let last = lastTarget, last.mode == mode.rawValue else { return nil }
        switch mode {
        case .window:
            let windows = selection?.windows ?? environment.windows()
            let match = windows.first { $0.id == last.window && $0.bundle == last.bundle }
                ?? windows.first { last.bundle != nil && $0.bundle == last.bundle }
            return match?.pick
        case .region:
            guard let region = last.region?.integral,
                  let display = DisplayArea.available.first(where: { $0.id == last.display && $0.frame.contains(region) })
            else { return nil }
            return Pick(target: .display(display.id, region: region), frame: region, mode: .region, label: "Region")
        case .screen:
            return DisplayArea.available.first { $0.id == last.display }?.pick
        }
    }

    func showSelection(last: Pick? = nil) {
        let selection = SelectionOverlay(mode: pickMode, displays: DisplayArea.available, windows: environment.windows(),
                                         pointer: NSEvent.mouseLocation, dims: dimsOutside,
                                         present: { [weak self] panel, key in
                                             guard let self, !key || dock.attachedSheet == nil else { return }
                                             presentDock(panel, key)
                                         })
        selection.picked = { [weak self, weak selection] pick in
            if pick.mode != .region, let selection { self?.startingClick = (selection.pointer, .now) }
            self?.start(pick)
        }
        selection.dragging = { [weak self] dragging in self?.fadeBar(to: dragging ? 0 : 1) }
        selection.reachedDisplay = { [weak self] display in self?.moveBar(to: display) }
        for pane in selection.panes {
            pane.panel.shortcut = { [weak self] in self?.key($0) == true }
            pane.panel.keyUp = { [weak self] in self?.keyUp($0) == true }
        }
        self.selection = selection
        selection.open(last: last)
    }

    func reopenSelection() {
        for pane in selection?.handOver() ?? [] { pane.panel.orderOut(nil) }
        selection = nil
        fadeBar(to: 1)
        showSelection()
        updatePicker()
    }

    func closeSelection() {
        guard let selection else { return }
        selection.close()
        self.selection = nil
        leaveBar()
        if dock.isVisible { dock.makeKey() }
    }

    func isSecondClick(at point: CGPoint) -> Bool {
        guard let startingClick, ContinuousClock.now - startingClick.time < .seconds(NSEvent.doubleClickInterval) else { return false }
        return hypot(point.x - startingClick.point.x, point.y - startingClick.point.y) < RegionDrag.slop
    }

    func handOverSelection(to target: CaptureTarget) -> DimPanel {
        leaveBar()
        let panes = selection?.handOver()
        selection = nil
        return DimPanel(taking: panes, corner: target.corner, present: presentDock)
    }

    func select(_ mode: PickMode) {
        guard selection?.isDragging != true else { return }
        remember(mode)
        lostTarget = nil
        selection?.enter(mode, last: mode == .region ? lastPick(in: .region) : nil)
        updatePicker()
    }

    func pickerKey(_ event: NSEvent, code: UInt16, bare: Bool) -> Bool {
        let first = !event.isARepeat
        switch Int(code) {
        case kVK_Escape:
            if first, selection?.dropDrag() != true { teardown() }
        case kVK_Return where bare:
            if first, let selection, !selection.isDragging, let lit = selection.lit { start(lit) }
        case kVK_Space where selection?.isDragging == true:
            selection?.holdToMove(true)
        case kVK_Space where bare, kVK_Tab where bare:
            if first { select(pickMode.next) }
        default:
            return false
        }
        return true
    }

    func moveBar(to display: DisplayArea) {
        anchor = display
        guard let picker else { return }
        fadeBar(to: 0, over: 0)
        place(picker.view)
        fadeBar(to: 1)
    }

    func fadeBar(to alpha: CGFloat, over duration: Double = Motion.bar) {
        dock.ignoresMouseEvents = alpha == 0
        Motion.fade(dock, to: alpha, over: duration)
    }

    private func leaveBar() {
        guard let picker else { return }
        if dock.contentView === picker.view { Motion.dissolve(dock, over: Motion.bar) }
        fadeBar(to: 1, over: 0)
    }

    var voiceAvailable: Bool { !keys.saved.isEmpty }

    var voiceRefusalNotice: Notice? {
        guard wantsVoice, voiceAvailable, var refusal = voiceRefusalNoticeFor(voiceChoice.provider) else { return nil }
        refusal.close = { [weak self] in
            self?.pickerNotice = nil
            self?.updatePicker()
        }
        return refusal
    }

    func checkMicrophone() {
        let problem = wantsVoice && voiceAvailable ? environment.services.microphoneProblem() : nil
        guard problem != microphoneProblem else { return }
        microphoneProblem = problem
        pickerNotice = problem.map(pickerVoiceOff) ?? voiceRefusalNotice
        updatePicker()
    }

    func leaveMicrophone() {
        stopFollowingMicrophone?()
        stopFollowingMicrophone = nil
        microphoneProblem = nil
    }

    private func pickerVoiceOff(_ problem: String) -> Notice {
        var notice = voiceOff(problem)
        notice.close = { [weak self] in
            self?.pickerNotice = nil
            self?.updatePicker()
        }
        return notice
    }

    func updatePicker() {
        guard let picker else { return }
        let notice = lostTarget.map { Notice(text: "\($0) closed.", detail: "Choose another window.", kind: .alert) } ?? pickerNotice
        picker.update(mode: pickMode, recordsVideo: wantsVideo, recordsVoice: wantsVoice && voiceAvailable && microphoneProblem == nil,
                      voiceAvailable: voiceAvailable, notice: notice)
        if dock.isVisible, dock.contentView === picker.view { place(picker.view) }
    }

    func start(_ pick: Pick, remembers: Bool = true) {
        guard session == nil, dock.attachedSheet == nil, requestPermission(for: pick, remembers: remembers) else { return }
        do {
            let frame = try environment.targetFrame(pick.target)
            let video = wantsVideo ? try SilentVideo() : nil
            if remembers { remember(pick) }
            begin(target: pick.target, frame: frame, video: video)
        } catch CaptureIssue.targetLost where selection != nil {
            lostTarget = pick.label
            fadeBar(to: 1)
            selection?.refresh(environment.windows())
            updatePicker()
        } catch {
            alert(error)
        }
    }

    func requestPermission(for pick: Pick, remembers: Bool = true) -> Bool {
        if environment.screenAccess() { return true }
        if !environment.defaults.bool(forKey: Self.screenAccessAskedKey) {
            environment.defaults.set(true, forKey: Self.screenAccessAskedKey)
            permissionRequested = true
            return askForScreenAccess(pick, remembers: remembers)
        }
        if !permissionRequested {
            permissionRequested = true
            if environment.requestScreenAccess() { return true }
        }
        alert(CaptureIssue.permission)
        return false
    }

    static let screenAccessAskedKey = "screenAccessAsked"

    private func askForScreenAccess(_ pick: Pick, remembers: Bool) -> Bool {
        if remembers { remember(pick) }
        for pane in selection?.panes ?? [] { pane.panel.orderOut(nil) }
        dock.orderOut(nil)
        guard environment.requestScreenAccess() else {
            teardown()
            return false
        }
        for pane in selection?.panes ?? [] { presentDock(pane.panel, false) }
        return true
    }

    func toggleVoice() {
        if wantsVoice, microphoneProblem == nil {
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
        microphoneProblem = environment.services.microphoneProblem()
        if let microphoneProblem {
            pickerNotice = pickerVoiceOff(microphoneProblem)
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
                pickerNotice = Notice(text: "Microphone access is denied.", detail: "Voice is off.", kind: .alert, actions: [microphoneSettings])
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
