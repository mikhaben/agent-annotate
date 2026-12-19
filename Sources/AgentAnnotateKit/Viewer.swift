import AppKit
import Carbon

enum ViewerContent: Equatable {
    case live([Data])
    case stored(String)

    init(live screenshots: [Data]) { self = .live(screenshots) }
}

@MainActor
final class SessionViewer {
    static let silentWords = "Nothing was said over this screenshot."
    static let untranscribedWords = "Voice not transcribed. The audio is kept."
    nonisolated static let liveShare: CGFloat = 0.6
    nonisolated static let storedShare: CGFloat = 0.85
    nonisolated static let edge: CGFloat = 12
    nonisolated static let headerHeight: CGFloat = 50
    nonisolated static let wordsHeight: CGFloat = 92
    nonisolated static let barHeight: CGFloat = 60

    let panel = OverlayPanel()
    let toast = Toast()
    let counter = text("", size: 13.5, color: Theme.inkSoft)
    let transcribe = TranscribeButton()
    let copy = TileButton("Copy image", glyph: .copy, height: 30) {}
    let finder = TileButton("Show in Finder", glyph: .folder, style: .icon) {}
    let closeButton = TileButton("Close", glyph: .cross, style: .icon) {}
    let back = TileButton("Back", glyph: .left, style: .icon) {}
    let forward = TileButton("Forward", glyph: .right, style: .icon) {}
    let picture = NSImageView()
    let words = NSTextField(wrappingLabelWithString: "")
    let wordsScroll = NSScrollView()
    private let barHolder = NSView()
    private lazy var wordsTall = wordsScroll.heightAnchor.constraint(equalToConstant: 0)
    private lazy var barTall = barHolder.heightAnchor.constraint(equalToConstant: 0)
    private(set) var bar: PlayerBar?
    private(set) var player: SessionPlayer?
    private(set) var timeline: AudioTimeline?
    private(set) var content: ViewerContent?
    private(set) var index = 0
    private(set) var isOpen = false
    private var pinned: String?
    private var monitors: [Any] = []
    private var closings = 0
    private(set) var loading: Task<Void, Never>?
    private(set) weak var flying: NSPanel?
    private unowned let app: AnnotateApp

    init(app: AnnotateApp) {
        self.app = app
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        panel.hasShadow = true
        panel.shortcut = { [weak self] event in self?.key(event) == true }
        transcribe.chosen = { [weak self] in self?.transcribeAgain(transforming: $0) }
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
        root.layer?.backgroundColor = Theme.popover.cgColor
        root.layer?.cornerRadius = Theme.popoverRadius
        root.layer?.borderColor = Theme.popoverRing.cgColor
        root.layer?.borderWidth = 1
        counter.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .medium)
        counter.setContentCompressionResistancePriority(.required, for: .horizontal)
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            picture.setContentCompressionResistancePriority(.fittingSizeCompression, for: axis)
            picture.setContentHuggingPriority(.fittingSizeCompression, for: axis)
        }
        picture.setAccessibilityLabel("Screenshot")
        words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        words.font = Theme.font(17, .medium)
        words.textColor = Theme.ink
        words.alignment = .center
        let wordsPage = FlippedView()
        wordsPage.translatesAutoresizingMaskIntoConstraints = false
        pin(words, inside: wordsPage, insets: NSEdgeInsets(top: 12, left: 24, bottom: 8, right: 24))
        wordsScroll.drawsBackground = false
        wordsScroll.hasVerticalScroller = true
        wordsScroll.autohidesScrollers = true
        wordsScroll.scrollerStyle = .overlay
        wordsScroll.automaticallyAdjustsContentInsets = false
        wordsScroll.documentView = wordsPage
        let clip = wordsScroll.contentView
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = stack([back, counter, forward, spacer, transcribe, copy, finder, closeButton], spacing: 6)
        for view in [header, picture, wordsScroll, barHolder, toast] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            header.heightAnchor.constraint(equalToConstant: 30),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.edge),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            picture.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.headerHeight),
            picture.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.edge),
            picture.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.edge),
            wordsScroll.topAnchor.constraint(equalTo: picture.bottomAnchor),
            wordsScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.edge),
            wordsScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.edge),
            wordsTall,
            wordsPage.topAnchor.constraint(equalTo: clip.topAnchor),
            wordsPage.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            wordsPage.widthAnchor.constraint(equalTo: clip.widthAnchor),
            barHolder.topAnchor.constraint(equalTo: wordsScroll.bottomAnchor),
            barHolder.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            barHolder.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -2 * Self.edge),
            barHolder.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.edge),
            barTall,
            toast.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: picture.bottomAnchor, constant: -12),
        ])
        return root
    }

    var isLive: Bool {
        if case .live = content { true } else { false }
    }

    func show(_ next: ViewerContent, at start: Int, from thumbnail: CGRect? = nil) {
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
        let opens = !isOpen
        isOpen = true
        if opens { picture.image = nil }
        if let place = place(app) { panel.setFrame(place, display: false) }
        refresh()
        if opens { open(from: thumbnail) }
    }

    private func place(_ app: AnnotateApp) -> CGRect? {
        let home = isLive ? app.dock.frame : app.settings?.window.frame
        let center = home.map { CGPoint(x: $0.midX, y: $0.midY) }
        let screen = center.flatMap { point in NSScreen.screens.first { $0.frame.contains(point) } } ?? NSScreen.main
        guard let screen else { return nil }
        let shots = headers.compactMap { $0.flatMap(Self.pngSize) }.map {
            CGSize(width: $0.width / screen.backingScaleFactor, height: $0.height / screen.backingScaleFactor)
        }
        return Self.frame(for: shots, live: isLive, reading: wordsTall.constant + barTall.constant, in: screen.visibleFrame,
                          home: home ?? screen.visibleFrame)
    }

    nonisolated static func frame(for shots: [CGSize], live: Bool, reading: CGFloat, in area: CGRect, home: CGRect) -> CGRect {
        let share = live ? liveShare : storedShare
        let floor = live ? home.maxY + edge : area.minY
        let most = CGSize(width: area.width * share, height: min(area.height * share, area.maxY - floor - 8))
        let chrome = CGSize(width: edge * 2, height: headerHeight + edge + reading)
        let sizes = shots.map { shot -> CGSize in
            let scale = min(1, (most.width - chrome.width) / shot.width, (most.height - chrome.height) / shot.height)
            return CGSize(width: shot.width * scale, height: shot.height * scale)
        }
        let least = live ? CGSize(width: 400, height: 160) : CGSize(width: 680, height: 300)
        let width = min(most.width, max(least.width, (sizes.map(\.width).max() ?? 0) + chrome.width)).rounded()
        let height = min(most.height, max(least.height, (sizes.map(\.height).max() ?? 0) + chrome.height)).rounded()
        let x = min(max(home.midX - width / 2, area.minX + 8), area.maxX - width - 8)
        let y = live ? floor : min(max(home.midY - height / 2, area.minY + 8), area.maxY - height - 8)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    private var headers: [Data?] {
        switch content {
        case let .live(images): return images
        case .stored:
            guard let stored else { return [] }
            return (0..<(stored.manifest?.screenshots.count ?? 0)).map { index in
                guard let url = stored.screenshot(index), let file = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? file.close() }
                return try? file.read(upToCount: Self.pngHeader)
            }
        case nil: return []
        }
    }

    nonisolated static let pngHeader = 24

    nonisolated static func pngSize(_ png: Data) -> CGSize? {
        let header = Array(png.prefix(pngHeader))
        guard header.count == pngHeader, header.starts(with: [0x89, 0x50, 0x4E, 0x47]),
              Array(header[12..<16]) == Array("IHDR".utf8) else { return nil }
        let numbers = [header[16..<20], header[20..<24]].map { $0.reduce(0) { $0 << 8 | Int($1) } }
        guard numbers[0] > 0, numbers[1] > 0 else { return nil }
        return CGSize(width: numbers[0], height: numbers[1])
    }

    private func open(from thumbnail: CGRect?) {
        closings += 1
        panel.ignoresMouseEvents = false
        panel.alphaValue = 0
        if isLive { app.presentDock(panel, true) } else { app.environment.presentWindow(panel) }
        guard panel.isVisible else {
            panel.alphaValue = 1
            return
        }
        Motion.fade(panel, to: 1, over: Motion.standard)
        if let thumbnail, !Motion.reduced() { flyOnceLoaded(from: thumbnail) }
        watchClicks()
    }

    private func flyOnceLoaded(from thumbnail: CGRect) {
        let turn = closings
        let first = index
        Task { [weak self] in
            while let loading = self?.loading {
                await loading.value
                guard let self, isOpen, closings == turn, index == first else { return }
                guard self.loading == loading else { continue }
                if let image = picture.image { fly(image, from: thumbnail) }
                return
            }
        }
    }

    private func fly(_ image: NSImage, from thumbnail: CGRect) {
        panel.contentView?.layoutSubtreeIfNeeded()
        let box = panel.convertToScreen(picture.convert(picture.bounds, to: nil))
        let scale = min(box.width / image.size.width, box.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let landing = CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
        let sky = OverlayPanel(frame: thumbnail.union(landing))
        sky.allowsKey = false
        sky.ignoresMouseEvents = true
        sky.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
        let view = NSView()
        view.wantsLayer = true
        sky.contentView = view
        let shot = CALayer()
        shot.contents = image.layerContents(forContentsScale: panel.backingScaleFactor)
        shot.cornerRadius = 6
        shot.masksToBounds = true
        Motion.still {
            shot.frame = landing.offsetBy(dx: -sky.frame.minX, dy: -sky.frame.minY)
            view.layer?.addSublayer(shot)
        }
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = max(thumbnail.width / landing.width, 0.01)
        let travel = CABasicAnimation(keyPath: "position")
        travel.fromValue = NSValue(point: CGPoint(x: thumbnail.midX - sky.frame.minX, y: thumbnail.midY - sky.frame.minY))
        let flight = CAAnimationGroup()
        flight.animations = [grow, travel]
        flight.duration = Motion.standard
        flight.timingFunction = Motion.curve
        flying = sky
        sky.orderFrontRegardless()
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { Motion.fade(sky, to: 0) { sky.orderOut(nil) } } }
        shot.add(flight, forKey: "flight")
        CATransaction.commit()
    }

    private func watchClicks() {
        guard monitors.isEmpty else { return }
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let local = NSEvent.addLocalMonitorForEvents(matching: presses, handler: { [weak self] event in
            guard let self else { return event }
            return clicked(in: event.window, at: event.locationInWindow) ? nil : event
        }) { monitors.append(local) }
        if let other = NSEvent.addGlobalMonitorForEvents(matching: presses, handler: { [weak self] _ in self?.close() }) {
            monitors.append(other)
        }
    }

    func clicked(in window: NSWindow?, at point: CGPoint) -> Bool {
        guard isOpen, window !== panel, window == nil || window !== transcribe.panel else { return false }
        if let window, window === app.dock {
            if !(window.contentView?.hitTest(point) is CaptureStackButton) { close() }
            return false
        }
        close()
        return true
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
        wordsTall.constant = 0
        barTall.constant = 0
        guard let session = stored, let manifest = session.manifest, let keeper = app.history, manifest.hasVoice else { return }
        wordsTall.constant = Self.wordsHeight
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
        barTall.constant = Self.barHeight
        pin(bar, inside: barHolder, insets: NSEdgeInsets(top: 12, left: 0, bottom: 0, right: 0))
    }

    func refresh() {
        guard isOpen else { return }
        if case .stored = content, stored?.manifest == nil {
            close()
            return
        }
        index = max(0, min(index, count - 1))
        counter.stringValue = "Screenshot \(index + 1) of \(count)"
        back.isHidden = count < 2
        forward.isHidden = count < 2
        showPicture()
        back.isEnabled = index > 0
        forward.isEnabled = index < count - 1
        copy.isEnabled = count > 0
        let session = stored
        finder.isHidden = session == nil
        let running = session.map { app.history?.transcribing[$0.id] != nil } ?? false
        transcribe.isHidden = session?.manifest?.hasVoice != true
        transcribe.offersTransform = app.offersTransformations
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
        guard let manifest = session?.manifest, manifest.hasVoice else { return "" }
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
            let image = await ShownPicture.decode(shown, for: space)
            guard !Task.isCancelled, let self, isOpen else { return }
            picture.image = image.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        }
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
        if app.copyImage(data(index)) { copy.showCopied() }
    }

    func revealImage() {
        guard let url = stored?.screenshot(index) else { return }
        app.reveal(url)
    }

    func transcribeAgain(transforming: Bool) {
        guard let session = stored else { return }
        app.history?.transcribeAgain(session.id, transforming: transforming)
    }

    func close() {
        guard isOpen else { return }
        let home = isLive ? app.dock : app.settings?.window
        isOpen = false
        transcribe.close()
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        loading?.cancel()
        player?.stop()
        toast.dismiss()
        unpin()
        content = nil
        guard panel.isVisible else {
            picture.image = nil
            return
        }
        if panel.isKeyWindow, let home, home.isVisible { home.makeKey() }
        panel.ignoresMouseEvents = true
        closings += 1
        let turn = closings
        Motion.fade(panel, to: 0) { [weak self] in
            guard let self, closings == turn else { return }
            panel.orderOut(nil)
            picture.image = nil
        }
    }

    private func unpin() {
        guard let pinned else { return }
        self.pinned = nil
        app.history?.unpin(pinned)
    }

    func key(_ event: NSEvent) -> Bool {
        if transcribe.isOpen { return false }
        switch Int(event.keyCode) {
        case kVK_Escape: close()
        case kVK_Space where isLive:
            close()
            return app.key(event)
        case kVK_LeftArrow: step(-1)
        case kVK_RightArrow: step(1)
        case kVK_Space: player?.toggle()
        default: return isLive && app.key(event)
        }
        return true
    }
}
