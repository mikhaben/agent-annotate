import AppKit
import Carbon

enum ViewerContent: Equatable {
    case live([Data])
    case stored(String)

    init(live screenshots: [Data]) { self = .live(screenshots) }
}

@MainActor
final class SessionViewer {
    static let pendingWords = "The words for this screenshot appear when you finish."
    static let silentWords = "Nothing was said over this screenshot."
    static let untranscribedWords = "Voice not transcribed. The audio is kept."

    let panel = OverlayPanel()
    let toast = Toast()
    let counter = text("", size: 13.5, color: Theme.inkSoft)
    let transcribe = TileButton("Transcribe again", glyph: .rotate, style: .ghost, height: 30) {}
    let copy = TileButton("Copy image", glyph: .copy, height: 30) {}
    let finder = TileButton("Show in Finder", glyph: .folder, style: .icon) {}
    let closeButton = TileButton("Close", glyph: .cross, style: .icon) {}
    let back = TileButton("Back", glyph: .left, style: .icon) {}
    let forward = TileButton("Forward", glyph: .right, style: .icon) {}
    let picture = NSImageView()
    let words = NSTextField(wrappingLabelWithString: "")
    let wordsScroll = NSScrollView()
    private let barHolder = NSView()
    private lazy var barHeight = barHolder.heightAnchor.constraint(equalToConstant: 0)
    private(set) var bar: PlayerBar?
    private(set) var player: SessionPlayer?
    private(set) var timeline: AudioTimeline?
    private(set) var content: ViewerContent?
    private(set) var index = 0
    private(set) var isOpen = false
    private var pinned: String?
    private(set) var loading: Task<Void, Never>?
    private unowned let app: AnnotateApp

    init(app: AnnotateApp) {
        self.app = app
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        panel.shortcut = { [weak self] event in self?.key(event) == true }
        transcribe.onPress = { [weak self] in self?.transcribeAgain() }
        copy.onPress = { [weak self] in self?.copyImage() }
        finder.onPress = { [weak self] in self?.revealImage() }
        closeButton.onPress = { [weak self] in self?.close() }
        back.onPress = { [weak self] in self?.step(-1) }
        forward.onPress = { [weak self] in self?.step(1) }
        panel.contentView = makeContent()
    }

    private func makeContent() -> NSView {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.srgb(0x0A0A0B, 0.94).cgColor
        root.translatesAutoresizingMaskIntoConstraints = true
        counter.font = Theme.mono(13.5)
        counter.alignment = .center
        picture.imageScaling = .scaleProportionallyDown
        picture.translatesAutoresizingMaskIntoConstraints = false
        picture.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        picture.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        picture.setContentHuggingPriority(.defaultLow, for: .vertical)
        words.setContentHuggingPriority(.required, for: .vertical)
        words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        words.setContentCompressionResistancePriority(.required, for: .vertical)
        picture.setAccessibilityLabel("Screenshot")
        words.font = Theme.font(20, .medium)
        words.textColor = Theme.ink
        words.alignment = .center
        let wordsPage = FlippedView()
        wordsPage.translatesAutoresizingMaskIntoConstraints = false
        pin(words, inside: wordsPage)
        wordsScroll.drawsBackground = false
        wordsScroll.hasVerticalScroller = true
        wordsScroll.autohidesScrollers = true
        wordsScroll.scrollerStyle = .overlay
        wordsScroll.automaticallyAdjustsContentInsets = false
        wordsScroll.documentView = wordsPage
        let wordsClip = wordsScroll.contentView
        let belowWindowSize = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.windowSizeStayPut.rawValue - 20)
        let wordsFit = wordsScroll.heightAnchor.constraint(equalTo: wordsPage.heightAnchor)
        wordsFit.priority = belowWindowSize
        let wordsWide = wordsScroll.widthAnchor.constraint(equalToConstant: 760)
        wordsWide.priority = belowWindowSize
        barHolder.translatesAutoresizingMaskIntoConstraints = false
        toast.translatesAutoresizingMaskIntoConstraints = false
        let actions = stack([transcribe, copy, finder, closeButton], spacing: 8)
        actions.setHuggingPriority(.required, for: .vertical)
        for view in [counter, actions, back, forward, picture, wordsScroll, barHolder, toast] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            counter.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            counter.centerYAnchor.constraint(equalTo: actions.centerYAnchor),
            actions.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            actions.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            back.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 32),
            back.centerYAnchor.constraint(equalTo: picture.centerYAnchor),
            forward.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -32),
            forward.centerYAnchor.constraint(equalTo: picture.centerYAnchor),
            picture.topAnchor.constraint(equalTo: actions.bottomAnchor, constant: 28),
            picture.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 24),
            picture.trailingAnchor.constraint(equalTo: forward.leadingAnchor, constant: -24),
            wordsScroll.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 24),
            wordsScroll.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            wordsScroll.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -160),
            wordsScroll.heightAnchor.constraint(lessThanOrEqualTo: root.heightAnchor, multiplier: 0.3),
            wordsWide,
            wordsFit,
            wordsPage.topAnchor.constraint(equalTo: wordsClip.topAnchor),
            wordsPage.leadingAnchor.constraint(equalTo: wordsClip.leadingAnchor),
            wordsPage.widthAnchor.constraint(equalTo: wordsClip.widthAnchor),
            barHolder.topAnchor.constraint(equalTo: wordsScroll.bottomAnchor, constant: 18),
            barHolder.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            barHolder.widthAnchor.constraint(equalToConstant: 640),
            barHolder.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -22),
            barHeight,
            toast.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: barHolder.topAnchor, constant: -12),
        ])
        return root
    }

    func show(_ next: ViewerContent, at start: Int) {
        unpin()
        player?.stop()
        content = next
        if case let .stored(id) = next {
            app.history?.pin(id)
            pinned = id
        }
        rebuildAudio()
        index = max(0, min(start, count - 1))
        if let begin = timeline?.start(of: index) { player?.seek(begin) }
        if !isOpen {
            isOpen = true
            let screen = app.settings?.window.screen ?? NSScreen.main
            if let frame = screen?.frame { panel.setFrame(frame, display: false) }
            app.environment.presentWindow(panel)
        }
        refresh()
    }

    var stored: StoredSession? {
        guard case let .stored(id) = content else { return nil }
        return app.history?.store.session(id)
    }

    var count: Int {
        switch content {
        case let .live(images): images.count
        case .stored: stored?.manifest?.screenshots.count ?? 0
        case nil: 0
        }
    }

    private func rebuildAudio() {
        bar?.removeFromSuperview()
        bar = nil
        player = nil
        timeline = nil
        barHeight.constant = 0
        guard let session = stored, let manifest = session.manifest, let keeper = app.history, manifest.hasVoice else { return }
        let bar: PlayerBar
        switch keeper.audio(session) {
        case .none:
            return
        case let .missing(reason):
            bar = PlayerBar(player: nil, unavailable: reason)
        case let .ready(urls):
            let player = SessionPlayer(urls: urls, duration: manifest.voiceAudio.reduce(0) { $0 + $1.seconds })
            player.changed = { [weak self] in self?.followAudio() }
            self.player = player
            timeline = AudioTimeline(manifest)
            bar = PlayerBar(player: player)
        }
        self.bar = bar
        barHeight.constant = 48
        pin(bar, inside: barHolder)
    }

    func refresh() {
        guard isOpen else { return }
        if case .stored = content, stored?.manifest == nil {
            close()
            return
        }
        index = max(0, min(index, count - 1))
        counter.stringValue = count == 0 ? "Nothing captured yet" : "Screenshot \(index + 1) of \(count)"
        showPicture()
        back.isEnabled = index > 0
        forward.isEnabled = index < count - 1
        copy.isEnabled = count > 0
        let session = stored
        finder.isHidden = session == nil
        let running = session.map { app.history?.transcribing[$0.id] != nil } ?? false
        transcribe.isHidden = session?.manifest?.hasVoice != true
        transcribe.isEnabled = !running && bar?.player != nil
        transcribe.toolTip = bar?.player == nil ? bar?.unavailable.stringValue : nil
        let said = subtitle(session)
        if words.stringValue != said {
            words.stringValue = said
            words.superview?.scroll(.zero)
            wordsScroll.flashScrollers()
        }
        words.textColor = running ? Theme.inkFaint : (session?.manifest?.untranscribed == true ? Theme.attentionInk : Theme.ink)
        bar?.update()
    }

    private func subtitle(_ session: StoredSession?) -> String {
        guard let session else { return count > 0 ? Self.pendingWords : "" }
        guard let manifest = session.manifest, manifest.hasVoice else { return "" }
        let lines = SpokenLine.subtitles(manifest.spokenNotes, shots: manifest.screenshots.count)
        let said = lines.indices.contains(index) ? lines[index] : ""
        if !said.isEmpty { return said }
        return manifest.untranscribed ? Self.untranscribedWords : Self.silentWords
    }

    private func showPicture() {
        loading?.cancel()
        let shown = data(index)
        let space = (panel.screen ?? NSScreen.main)?.colorSpace?.cgColorSpace
        loading = Task { [weak self] in
            let image = await Self.decode(shown, for: space)
            guard !Task.isCancelled, let self, isOpen else { return }
            picture.image = image.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        }
    }

    @concurrent
    private static func decode(_ png: Data?, for space: CGColorSpace?) async -> CGImage? {
        guard let png, let image = try? InkDrawing.image(png),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    func data(_ index: Int) -> Data? {
        switch content {
        case let .live(images): images.indices.contains(index) ? images[index] : nil
        case .stored: stored.flatMap { app.history?.store.image($0, index) }
        case nil: nil
        }
    }

    func step(_ delta: Int) {
        let next = index + delta
        guard next >= 0, next < count else { return }
        index = next
        if let begin = timeline?.start(of: index) { player?.seek(begin) }
        refresh()
    }

    private func followAudio() {
        if let player, let shot = timeline?.shot(at: player.position), shot != index, shot < count {
            index = shot
            refresh()
        } else {
            bar?.update()
        }
    }

    func copyImage() {
        if app.copyImage(data(index)) { toast.show("Image copied", action: nil, lasts: .seconds(2), perform: nil) }
    }

    func revealImage() {
        guard let url = stored?.screenshot(index) else { return }
        app.reveal(url)
    }

    func transcribeAgain() {
        guard let session = stored else { return }
        app.history?.transcribeAgain(session.id)
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        loading?.cancel()
        picture.image = nil
        player?.stop()
        toast.dismiss()
        panel.orderOut(nil)
        unpin()
        content = nil
    }

    private func unpin() {
        guard let pinned else { return }
        self.pinned = nil
        app.history?.unpin(pinned)
    }

    func key(_ event: NSEvent) -> Bool {
        switch Int(event.keyCode) {
        case kVK_Escape: close()
        case kVK_LeftArrow: step(-1)
        case kVK_RightArrow: step(1)
        case kVK_Space: player?.toggle()
        default: return false
        }
        return true
    }
}
