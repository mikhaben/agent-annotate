import AppKit
import AVFoundation
import AVKit

final class ShotTile: HoverControl {
    let thumb: ThumbView
    let actions: NSStackView
    let number: Int

    @MainActor
    init(number: Int, width: CGFloat, actions buttons: [TileButton], open: @escaping () -> Void) {
        self.number = number
        thumb = ThumbView(width: width, height: (width * 0.62).rounded())
        actions = stack(buttons, spacing: 2)
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("screenshot \(number)")
        setAccessibilityRole(.button)
        setAccessibilityLabel("Enlarge screenshot \(number)")
        onPress = open
        pin(thumb, inside: self)
        let badge = Surface(fill: NSColor.black.withAlphaComponent(0.62), radius: 7)
        let label = text("\(number)", size: 12, weight: .bold, color: .white)
        label.alignment = .center
        pin(label, inside: badge, insets: NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 7))
        let backing = Surface(fill: Theme.dockBackground, radius: Theme.controlRadius)
        pin(actions, inside: backing, insets: NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2))
        addSubview(badge)
        addSubview(backing)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            backing.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            backing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        backing.isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        showActions(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        showActions(false)
    }

    func showActions(_ shown: Bool) { actions.superview?.isHidden = !shown }

    override func draw(_ dirtyRect: NSRect) {}
}

@MainActor
final class VideoSection {
    let view: NSView
    private let poster: ThumbView
    private let stage: NSView
    private var playerView: AVPlayerView?
    private let url: URL

    init(url: URL, seconds: Double?, width: CGFloat, reveal: @escaping () -> Void, delete: @escaping () -> Void) {
        self.url = url
        poster = ThumbView(width: width, height: (width * 0.5625).rounded())
        poster.fills = false
        poster.placeholder = .video
        stage = NSView()
        stage.translatesAutoresizingMaskIntoConstraints = false
        pin(poster, inside: stage)
        let play = TileButton("Play video", glyph: .play, style: .primary, height: 44) {}
        stage.addSubview(play)
        NSLayoutConstraint.activate([
            play.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            play.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
        ])
        let missing = !FileManager.default.fileExists(atPath: url.path)
        let length = text(missing ? "The video file is missing from the session folder."
                          : "Video" + (seconds.map { " · " + SessionManifest.clock($0) } ?? ""),
                          size: 13, color: missing ? Theme.attentionInk : Theme.inkSoft)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = stack([length, spacer, TileButton("Show video in Finder", glyph: .folder, style: .icon, action: reveal),
                            TileButton("Delete video", glyph: .trash, style: .danger, action: delete)], spacing: 8)
        view = column([stage, footer], spacing: 8)
        play.isHidden = missing
        play.onPress = { [weak self, weak play] in
            play?.isHidden = true
            self?.play()
        }
        if !missing { loadPoster() }
    }

    private func loadPoster() {
        let url = url
        Task { [weak self] in
            guard let image = await Self.firstFrame(url) else { return }
            self?.poster.image = image
        }
    }

    nonisolated private static func firstFrame(_ url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        return try? await generator.image(at: .zero).image
    }

    private func play() {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = AVPlayer(url: url)
        pin(view, inside: stage)
        playerView = view
        view.player?.play()
    }

    func stop() {
        playerView?.player?.pause()
        playerView?.player = nil
    }
}

@MainActor
final class SessionDetail {
    let view = FlippedView()
    private(set) var session: StoredSession
    private(set) var player: SessionPlayer?
    private(set) var bar: PlayerBar?
    private(set) var transcribe: TranscribeButton?
    private var showsOriginal = false
    private var video: VideoSection?
    private var gallery: NSView?
    private unowned let app: AnnotateApp
    private unowned let page: HistoryPage

    init(app: AnnotateApp, session: StoredSession, page: HistoryPage) {
        self.app = app
        self.session = session
        self.page = page
        view.translatesAutoresizingMaskIntoConstraints = false
        view.identifier = NSUserInterfaceItemIdentifier("session detail")
    }

    var keeper: HistoryKeeper? { app.history }

    func leave() {
        player?.stop()
        video?.stop()
    }

    func update(_ next: StoredSession) {
        let (shown, now) = (session.manifest, next.manifest)
        if shown?.screenshots != now?.screenshots { gallery = nil }
        if shown?.video != now?.video {
            video?.stop()
            video = nil
        }
        if shown?.voice.map(\.file) != now?.voice.map(\.file) {
            player?.stop()
            player = nil
            bar = nil
        }
        if now?.hasBothNotes != true { showsOriginal = false }
        session = next
        guard let manifest = next.manifest, let keeper else { return }
        for subview in view.subviews { subview.removeFromSuperview() }
        let width: CGFloat = 600
        var parts: [NSView] = [navigation(), header(manifest)]
        if !manifest.screenshots.isEmpty {
            let gallery = self.gallery ?? screenshots(manifest, width: width)
            self.gallery = gallery
            parts.append(column([caption("Screenshots"), gallery], spacing: 9))
        }
        if let file = manifest.video {
            let video = self.video ?? VideoSection(url: next.file(file), seconds: manifest.videoSeconds, width: width, reveal: { [weak self] in
                guard let self else { return }
                app.reveal(self.session.file(file))
            }, delete: { [weak self] in self?.remove(.video) })
            self.video = video
            parts.append(column([caption("Video"), video.view], spacing: 9))
        }
        if manifest.hasVoice || !manifest.copiedText.isEmpty { parts.append(textSection(manifest, keeper: keeper)) }
        pin(column(parts, spacing: 26), inside: view)
    }

    private func remove(_ item: SessionItem) { page.remove(item, from: session.id) }

    private func navigation() -> NSView {
        let back = TileButton("History", glyph: .left, style: .ghost, height: 30) { [weak page] in page?.backToList() }
        let newer = TileButton("Newer session", glyph: .up, style: .icon) { [weak page] in page?.step(-1) }
        let older = TileButton("Older session", glyph: .down, style: .icon) { [weak page] in page?.step(1) }
        let list = page.sessions
        let at = list.firstIndex { $0.id == session.id } ?? 0
        newer.isEnabled = at > 0
        older.isEnabled = at < list.count - 1
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return stack([back, spacer, newer, older], spacing: 4)
    }

    private func header(_ manifest: SessionManifest) -> NSView {
        let title = heading(manifest.target)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let meta = text("\(HistoryPage.day(session.date)), \(HistoryPage.time(session.date))", size: 13.5, color: Theme.inkFaint)
        let titles = stack([title, meta], axis: .vertical, spacing: 4)
        let copy = CopyButton.make("Copy session", style: .primary) { [weak self] in
            guard let self else { return false }
            return app.copyStored(session)
        }
        copy.isHidden = !manifest.canCopy
        let folder = TileButton("Show session folder in Finder", glyph: .folder, style: .icon) { [weak self] in
            guard let self else { return }
            app.reveal(session.folder)
        }
        let delete = TileButton("Delete session", glyph: .trash, style: .danger) { [weak self] in
            guard let self else { return }
            page.delete(session.id, reopen: true)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return stack([titles, spacer, copy, folder, delete], spacing: 8)
    }

    private func screenshots(_ manifest: SessionManifest, width: CGFloat) -> NSView {
        let gap: CGFloat = 12
        let tileWidth = ((width - gap) / 2).rounded(.down)
        var rows: [NSView] = []
        var current: [NSView] = []
        for (index, name) in manifest.screenshots.enumerated() {
            let number = index + 1
            let copy = CopyButton.make("Copy image \(number)") { [weak self] in
                guard let self else { return false }
                return app.copyImage(keeper?.store.image(session, index))
            }
            let reveal = TileButton("Show image \(number) in Finder", glyph: .folder, style: .icon) { [weak self] in
                guard let self, let url = session.screenshot(index) else { return }
                app.reveal(url)
            }
            let delete = TileButton("Delete image \(number)", glyph: .trash, style: .danger) { [weak self] in self?.remove(.screenshot(name)) }
            let tile = ShotTile(number: number, width: tileWidth, actions: [copy, reveal, delete]) {}
            tile.onPress = { [weak self, weak tile] in
                guard let self else { return }
                let thumb = tile?.thumb
                app.openStoredViewer(session, at: index,
                                     from: thumb.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) })
            }
            if let store = keeper?.store { tile.thumb.show(index, of: session, from: store, maxPixels: Int(tileWidth * 2)) }
            current.append(tile)
            if current.count == 2 {
                rows.append(stack(current, spacing: gap, alignment: .top))
                current = []
            }
        }
        if !current.isEmpty { rows.append(stack(current, spacing: gap, alignment: .top)) }
        return stack(rows, axis: .vertical, spacing: gap)
    }

    private func textSection(_ manifest: SessionManifest, keeper: HistoryKeeper) -> NSView {
        let audio = keeper.audio(session)
        let running = keeper.transcribing[session.id]
        var actions: [NSView] = []
        if manifest.hasVoice {
            let again = transcribeButton(.ghost, keeper: keeper)
            if case let .missing(reason) = audio {
                again.isEnabled = false
                again.toolTip = reason
            }
            if running != nil { again.isEnabled = false }
            transcribe = again
            actions.append(again)
        } else {
            transcribe = nil
        }
        if !manifest.copiedText.isEmpty {
            actions.append(CopyButton.make("Copy text", style: .plain, height: 30) { [weak self] in
                guard let self else { return false }
                return app.copyText(manifest.text(original: showsOriginal))
            })
        }
        let title = manifest.hasVoice ? "Voice and text" : "Text"
        actions.append(TileButton("Delete \(title.lowercased())", glyph: .trash, style: .danger) { [weak self] in self?.remove(.words) })
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = stack([caption(title), spacer] + actions, spacing: 8)
        var body: [NSView] = []
        if manifest.hasVoice {
            switch audio {
            case .none: break
            case let .missing(reason):
                player = nil
                bar = PlayerBar(player: nil, unavailable: reason)
            case let .ready(urls):
                if manifest.video == nil {
                    let player = self.player ?? SessionPlayer(urls: urls, duration: manifest.voiceAudio.reduce(0) { $0 + $1.seconds })
                    player.changed = { [weak self] in self?.bar?.update() }
                    self.player = player
                    let first = urls.first
                    bar = PlayerBar(player: player) { [weak self] in if let first { self?.app.reveal(first) } }
                } else {
                    bar = nil
                }
            }
            if let bar { body.append(bar) }
        }
        if let running {
            let line = text(HistoryKeeper.label(running), size: 13.5, color: Theme.inkSoft)
            line.identifier = NSUserInterfaceItemIdentifier("transcribing again")
            body.append(stack([GlyphView(.rotate, side: 16), line], spacing: 8))
        } else if manifest.untranscribed, case .ready = audio {
            body.append(NoticeBox("Voice not transcribed. The audio is kept.",
                                  trailing: [transcribeButton(.primary, keeper: keeper)]))
        }
        let ink = running == nil ? Theme.ink : Theme.inkFaint
        if !manifest.instructions.isEmpty {
            let typed = NSTextField(wrappingLabelWithString: manifest.instructions)
            typed.font = Theme.font(Theme.textSize, .semibold)
            typed.textColor = ink
            typed.identifier = NSUserInterfaceItemIdentifier("typed text")
            body.append(typed)
        }
        if !SpokenLine.parse(manifest.spokenNotes).isEmpty {
            let holder = NSView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            let show: (Bool) -> Void = { [weak self, weak holder] original in
                guard let self, let holder else { return }
                showsOriginal = original
                for view in holder.subviews { view.removeFromSuperview() }
                pin(spokenList(manifest.notes(original: original), ink: ink), inside: holder)
            }
            if manifest.hasBothNotes {
                let spacer = NSView()
                spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
                body.append(stack([NotesSwitch(showsOriginal: showsOriginal, chosen: show), spacer], spacing: 0))
            }
            show(showsOriginal)
            body.append(holder)
        }
        if body.isEmpty { body.append(text("No speech was heard.", size: 13.5, color: Theme.inkFaint)) }
        let card = Surface(fill: Theme.card, radius: Theme.cardRadius, ring: Theme.cardRing)
        pin(column(body, spacing: 14), inside: card, insets: NSEdgeInsets(top: 16, left: 16, bottom: 18, right: 16))
        return column([top, card], spacing: 9)
    }

    private func transcribeButton(_ style: TranscribeButton.Style, keeper: HistoryKeeper) -> TranscribeButton {
        let button = TranscribeButton(style)
        button.offersTransform = app.offersTransformations
        button.chosen = { [weak self] transforming in
            guard let self else { return }
            keeper.transcribeAgain(session.id, transforming: transforming)
        }
        return button
    }

    private func spokenList(_ notes: String, ink: NSColor) -> NSView {
        let list = column(SpokenLine.parse(notes).map { line in
            let words = NSTextField(wrappingLabelWithString: line.text)
            words.font = Theme.font(Theme.textSize, .regular)
            words.textColor = ink
            words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            guard let shot = line.shot else { return words }
            let chip = TileButton("\(shot + 1)", style: .plain, height: 22) { [weak self] in
                guard let self else { return }
                app.openStoredViewer(session, at: shot)
            }
            chip.identifier = NSUserInterfaceItemIdentifier("Show image \(shot + 1)")
            chip.setAccessibilityLabel("Show image \(shot + 1)")
            return spokenRow(chip, words)
        }, spacing: 8)
        list.identifier = NSUserInterfaceItemIdentifier("spoken notes")
        return list
    }
}
