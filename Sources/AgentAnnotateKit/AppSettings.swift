import AppKit

extension AnnotateApp: NSMenuItemValidation {
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard [#selector(hideAnnotate), #selector(hideOthers)].contains(item.action) else { return true }
        return settings != nil && session?.phase != .recording
    }

    var openShortcutLabel: String? { liveHotKeys.contains(.open) ? shortcuts.combo(.open)?.label : nil }

    @objc func openSettings() { showSettings() }

    @objc func openHistory() { showHistory() }

    @objc func hideAnnotate() { NSApp.hide(nil) }

    @objc func hideOthers() { NSApp.hideOtherApplications(nil) }

    func showSettings(_ section: SettingsSection? = nil) {
        if session?.phase == .recording { togglePause() }
        if picker != nil { teardown() }
        let settings = settings ?? SettingsWindow(app: self)
        if self.settings == nil {
            settings.closed = { [weak self] in
                self?.keys.cancelEditing()
                self?.pendingVoice = false
                self?.settings?.toast.dismiss()
                self?.settings = nil
                self?.environment.showInDock(false)
            }
            settings.window.center()
            self.settings = settings
        }
        if let section { settings.show(section) }
        environment.showInDock(true)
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
        let available = voiceAvailable
        recording?.offersVoice = available
        if !available {
            setVoice(false)
        } else if pendingVoice {
            pendingVoice = false
            setVoice(true)
        }
        updateSession()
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
        if picker != nil { checkMicrophone() }
        updatePicker()
        settings?.refresh()
    }

    func setVideo(_ enabled: Bool) {
        wantsVideo = enabled
        environment.defaults.set(enabled, forKey: Self.videoDefaultsKey)
        updatePicker()
        settings?.refresh()
    }

    static func makeMainMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        for (index, command) in EditCommand.all.enumerated() {
            if index == 2 { edit.addItem(.separator()) }
            let item = NSMenuItem(title: command.title, action: command.action, keyEquivalent: command.key)
            item.keyEquivalentModifierMask = command.modifiers
            edit.addItem(item)
        }
        let app = NSMenu(title: "Annotate")
        app.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Annotate", action: #selector(hideAnnotate), keyEquivalent: "h")
        app.addItem(withTitle: "Hide Others", action: #selector(hideOthers), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Annotate", action: #selector(quit), keyEquivalent: "q")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom), keyEquivalent: "")
        let menu = NSMenu()
        for submenu in [app, edit, window] {
            let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
        }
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
        liveHotKeys = []
        failedHotKeys = []
        for command in Command.everywhere {
            let combo = shortcuts.combo(command)
            if let combo, !hotKeyPaused {
                let registered = environment.hotKeys.register(combo, for: command) { [weak self] in self?.run(command) }
                if registered { liveHotKeys.insert(command) } else { failedHotKeys.insert(command) }
            }
            guard let item = captureItems[command] else { continue }
            let live = liveHotKeys.contains(command)
            item.keyEquivalent = live ? combo?.menuKey ?? "" : ""
            item.keyEquivalentModifierMask = live ? combo?.menuModifiers ?? [] : []
            item.toolTip = failedHotKeys.contains(command)
                ? combo.map { "The \($0.label) shortcut is unavailable on this Mac." } : nil
        }
        recording?.setShortcuts(shortcuts)
        settings?.refresh()
    }
}
