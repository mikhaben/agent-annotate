import AppKit

extension AnnotateApp {
    var openShortcutLabel: String? { hotKeyRegistered ? shortcuts.combo(.open)?.label : nil }

    @objc func openSettings() { showSettings() }

    func showSettings(_ section: SettingsSection? = nil) {
        let settings = settings ?? SettingsWindow(app: self)
        if self.settings == nil {
            settings.closed = { [weak self] in
                self?.keys.cancelEditing()
                self?.pendingVoice = false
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
        case .general: GeneralPage(app: self)
        case .voice: VoicePage(app: self)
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
        guard wantsVoice, voice == nil else { return }
        do {
            let credential = try voiceCredential()
            guard credential.key != nil else {
                voiceNotice = "Voice is off: no \(credential.choice.provider.name) key is saved."
                return
            }
            let voice = VoiceRecorder(credential: { [weak self] in
                guard let self else { throw CancellationError() }
                return try voiceCredential()
            }, services: environment.services)
            voice.changed = { [weak self] in self?.updateSession() }
            self.voice = voice
        } catch {
            voiceNotice = "Voice is off: \(error.localizedDescription)"
        }
    }

    func toggleVoice() {
        if wantsVoice {
            setVoice(false)
            return
        }
        do {
            if try voiceCredential().key != nil {
                setVoice(true)
            } else {
                pendingVoice = true
                showSettings(.providers)
            }
        } catch {
            alert(error)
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
        item.button?.image = NSImage(systemSymbolName: "pencil.tip", accessibilityDescription: "Agent Annotate")
        item.menu = makeStatusMenu()
        statusItem = item
        applyShortcuts()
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
        menu.addItem(NSMenuItem(title: "Agent Annotate", action: nil, keyEquivalent: ""))
        menu.items[0].submenu = NSMenu(title: "Agent Annotate")
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        menu.addItem(editItem)
        return menu
    }

    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        let show = NSMenuItem(title: "Agent Annotate…", action: #selector(openPicker), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        openItem = show
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Agent Annotate", action: #selector(quit), keyEquivalent: "q")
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
