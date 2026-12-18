import AppKit

extension AnnotateApp {
    var openShortcutLabel: String? { hotKeyRegistered ? shortcuts.combo(.open)?.label : nil }

    @objc func openSettings() { showSettings() }

    @objc func openHistory() { showHistory() }

    func showSettings(_ section: SettingsSection? = nil) {
        if session?.phase == .recording { togglePause() }
        let settings = settings ?? SettingsWindow(app: self)
        if self.settings == nil {
            settings.closed = { [weak self] in
                self?.keys.cancelEditing()
                self?.pendingVoice = false
                self?.settings?.toast.dismiss()
                self?.settings = nil
            }
            settings.window.center()
            self.settings = settings
        }
        if let section { settings.show(section) }
        environment.presentWindow(settings.window)
    }

    func makeSettingsPage(_ section: SettingsSection) -> any SettingsPage {
        switch section {
        case .history: HistoryPage(app: self)
        case .general: GeneralPage(app: self)
        case .providers: ProvidersPage(app: self)
        case .transformations: TransformationsPage(app: self)
        case .shortcuts: ShortcutsPage(app: self)
        case .links: LinksPage(app: self)
        }
    }

    static let voiceProviderDefaultsKey = "voiceProvider"
    static let voiceModelDefaultsKey = "voiceModel"

    func makeKeys() -> ProviderKeys {
        let keys = ProviderKeys(environment: environment)
        keys.changed = { [weak self] provider in self?.providerKeyChanged(provider) }
        keys.updated = { [weak self] in self?.settings?.refresh() }
        return keys
    }

    var storedVoiceChoice: VoiceChoice {
        let defaults = environment.defaults
        guard let provider = defaults.string(forKey: Self.voiceProviderDefaultsKey).flatMap(Provider.init(rawValue:)),
              let fallback = provider.voiceModels.first else { return .standard }
        let model = defaults.string(forKey: Self.voiceModelDefaultsKey)
        return VoiceChoice(provider: provider, model: provider.voiceModels.first { $0.id == model }?.id ?? fallback.id)
    }

    var voiceChoice: VoiceChoice { storedVoiceChoice }

    func chooseVoice(_ choice: VoiceChoice) {
        environment.defaults.set(choice.provider.rawValue, forKey: Self.voiceProviderDefaultsKey)
        environment.defaults.set(choice.model, forKey: Self.voiceModelDefaultsKey)
        settings?.refresh()
    }

    func voiceCredential() throws -> VoiceCredential {
        let choice = voiceChoice
        return VoiceCredential(choice: choice, key: try keys.key(choice.provider))
    }

    func providerKeyChanged(_ provider: Provider) {
        if environment.defaults.string(forKey: Self.voiceProviderDefaultsKey) == nil, keys.hasKey(provider),
           !keys.hasKey(VoiceChoice.standard.provider), let model = provider.voiceModels.first {
            chooseVoice(VoiceChoice(provider: provider, model: model.id))
        }
        voice?.credentialChanged()
        transformer.keyChanged()
        if keys.saved.isEmpty {
            setVoice(false)
        } else if pendingVoice {
            pendingVoice = false
            setVoice(true)
        }
        settings?.refresh()
    }

    func startVoice() {
        guard wantsVoice, voiceAvailable, voice == nil else { return }
        do {
            let credential = try voiceCredential()
            guard credential.key != nil else {
                voiceNotice = voiceMissingKey(credential.choice.provider)
                return
            }
            let voice = VoiceRecorder(credential: { [weak self] in
                guard let self else { throw CancellationError() }
                return try voiceCredential()
            }, services: environment.services)
            voice.changed = { [weak self] in self?.updateSession() }
            voice.levelChanged = { [weak self] in
                guard let self, let recording, let voice = self.voice else { return }
                recording.setLevel(voice.level)
            }
            voice.refused = { [weak self] provider, status in self?.keys.reject(provider, status: status) }
            self.voice = voice
        } catch {
            voiceNotice = voiceOff(error.localizedDescription)
        }
    }

    func setVoice(_ enabled: Bool) {
        wantsVoice = enabled
        environment.defaults.set(enabled, forKey: Self.voiceDefaultsKey)
        updatePicker()
        settings?.refresh()
    }

    func setVideo(_ enabled: Bool) {
        wantsVideo = enabled
        environment.defaults.set(enabled, forKey: Self.videoDefaultsKey)
        updatePicker()
        settings?.refresh()
    }

    func installStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarIcon.image()
        item.button?.target = self
        item.button?.action = #selector(statusItemPressed)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        statusMenu = makeStatusMenu()
        statusItem = item
        applyShortcuts()
    }

    static let statusMenuMoveLimit = Duration.seconds(1)

    @objc func statusItemPressed() {
        guard let item = statusItem, let window = item.button?.window else { return }
        openStatusMenu(from: window, pointer: NSEvent.mouseLocation, screens: NSScreen.screens.map(\.frame)) { [weak self] in
            guard let self, let item = statusItem else { return }
            item.menu = statusMenu
            item.button?.performClick(nil)
            item.menu = nil
        }
    }

    func openStatusMenu(from window: NSWindow, pointer: CGPoint, screens: [CGRect], open: @escaping () -> Void) {
        endStatusMenuWait()
        guard let clicked = screens.first(where: { Self.area($0, reaches: pointer) }),
              !Self.area(clicked, reaches: CGPoint(x: window.frame.midX, y: window.frame.midY)) else { return open() }
        let moves = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: window,
                                                           queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let frame = window?.frame, Self.area(clicked, reaches: CGPoint(x: frame.midX, y: frame.midY)),
                      (frame.minX...frame.maxX).contains(pointer.x) else { return }
                self?.openWaitingStatusMenu()
            }
        }
        let limit = Task { [weak self] in
            do { try await Task.sleep(for: Self.statusMenuMoveLimit) } catch { return }
            self?.openWaitingStatusMenu()
        }
        statusMenuWait = (moves, limit, open)
    }

    nonisolated static func area(_ area: CGRect, reaches point: CGPoint) -> Bool {
        (area.minX...area.maxX).contains(point.x) && (area.minY...area.maxY).contains(point.y)
    }

    func openWaitingStatusMenu() {
        let open = statusMenuWait?.open
        endStatusMenuWait()
        open?()
    }

    func endStatusMenuWait() {
        guard let statusMenuWait else { return }
        NotificationCenter.default.removeObserver(statusMenuWait.moves)
        statusMenuWait.limit.cancel()
        self.statusMenuWait = nil
    }

    static func makeMainMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        let items: [(String, String, String, NSEvent.ModifierFlags)] = [
            ("Undo", "undo:", "z", [.command]), ("Redo", "redo:", "z", [.command, .shift]),
            ("Cut", "cut:", "x", [.command]), ("Copy", "copy:", "c", [.command]),
            ("Paste", "paste:", "v", [.command]), ("Select All", "selectAll:", "a", [.command]),
        ]
        for (index, (title, action, key, modifiers)) in items.enumerated() {
            if index == 2 { edit.addItem(.separator()) }
            let item = NSMenuItem(title: title, action: NSSelectorFromString(action), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            edit.addItem(item)
        }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Annotate", action: nil, keyEquivalent: ""))
        menu.items[0].submenu = NSMenu(title: "Annotate")
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        menu.addItem(editItem)
        return menu
    }

    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        let show = NSMenuItem(title: "Annotate…", action: #selector(openPicker as () -> Void), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        openItem = show
        let history = NSMenuItem(title: "History…", action: #selector(openHistory), keyEquivalent: "")
        history.target = self
        menu.addItem(history)
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Annotate", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    func setShortcuts(_ next: Shortcuts) {
        shortcuts = next
        next.save(to: environment.defaults)
        applyShortcuts()
    }

    func pauseHotKey(_ paused: Bool) {
        hotKeyPaused = paused
        applyShortcuts()
    }

    func applyShortcuts() {
        environment.hotKeys.unregister()
        hotKeyRegistered = false
        let combo = shortcuts.combo(.open)
        if let combo, !hotKeyPaused {
            hotKeyRegistered = environment.hotKeys.register(combo) { [weak self] in self?.openPicker() }
        }
        hotKeyFailed = combo != nil && !hotKeyPaused && !hotKeyRegistered
        if let openItem {
            openItem.keyEquivalent = hotKeyRegistered ? combo?.menuKey ?? "" : ""
            openItem.keyEquivalentModifierMask = hotKeyRegistered ? combo?.menuModifiers ?? [] : []
            openItem.toolTip = hotKeyFailed ? combo.map { "The \($0.label) shortcut is unavailable on this Mac." } : nil
        }
        recording?.setShortcuts(shortcuts)
        settings?.refresh()
    }
}
