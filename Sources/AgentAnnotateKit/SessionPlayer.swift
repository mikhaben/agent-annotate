import AppKit
import AVFoundation

@MainActor
final class SessionPlayer {
    let urls: [URL]
    let duration: Double
    private(set) var position: Double = 0
    private(set) var playing = false
    private(set) var failure: String?
    var changed: (() -> Void)?
    private var player: AVPlayer?
    private var observer: Any?
    private var ended: (any NSObjectProtocol)?
    private var building: Task<Void, Never>?

    init(urls: [URL], duration: Double) {
        self.urls = urls
        self.duration = max(duration, 0)
    }

    func toggle() { playing ? pause() : play() }

    func play() {
        guard failure == nil, duration > 0 else { return }
        if position >= duration { position = 0 }
        playing = true
        changed?()
        if let player {
            player.seek(to: Self.time(position), toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
            return
        }
        guard building == nil else { return }
        building = Task { [weak self] in
            guard let self else { return }
            do {
                let item = AVPlayerItem(asset: try await Self.composition(urls))
                guard !Task.isCancelled else { return }
                building = nil
                attach(AVPlayer(playerItem: item))
            } catch {
                building = nil
                guard !Task.isCancelled else { return }
                failure = "The voice audio can’t be played: \(error.localizedDescription)"
                playing = false
                changed?()
            }
        }
    }

    private func attach(_ player: AVPlayer) {
        self.player = player
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                      object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        player.seek(to: Self.time(position), toleranceBefore: .zero, toleranceAfter: .zero)
        if playing { player.play() }
    }

    private func tick(_ seconds: Double) {
        guard playing, seconds.isFinite else { return }
        position = min(max(seconds, 0), duration)
        changed?()
    }

    private func reachedEnd() {
        playing = false
        position = duration
        changed?()
    }

    func pause() {
        guard playing else { return }
        playing = false
        player?.pause()
        changed?()
    }

    func seek(_ seconds: Double) {
        position = min(max(seconds, 0), duration)
        player?.seek(to: Self.time(position), toleranceBefore: .zero, toleranceAfter: .zero)
        changed?()
    }

    func stop() {
        building?.cancel()
        building = nil
        player?.pause()
        if let observer { player?.removeTimeObserver(observer) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
        observer = nil
        ended = nil
        player = nil
        playing = false
    }

    var label: String { "\(SessionManifest.clock(position)) / \(SessionManifest.clock(duration))" }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    private static func composition(_ urls: [URL]) async throws -> AVComposition {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw SessionAudioIssue(reason: "no audio track could be made")
        }
        var cursor = CMTime.zero
        for url in urls {
            guard let source = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first else {
                throw SessionAudioIssue(reason: "\(url.lastPathComponent) has no audio")
            }
            let range = try await source.load(.timeRange)
            try track.insertTimeRange(range, of: source, at: cursor)
            cursor = cursor + range.duration
        }
        return composition
    }
}

struct AudioTimeline: Equatable {
    struct Take: Equatable {
        let first: UInt64?
        let offset: Double
        let seconds: Double
    }

    let takes: [Take]
    let kept: [UInt64]

    init(_ manifest: SessionManifest) {
        var offset = 0.0
        var takes: [Take] = []
        for take in manifest.voice where take.file != nil {
            takes.append(Take(first: take.firstSample, offset: offset, seconds: take.seconds))
            offset += take.seconds
        }
        self.takes = takes
        kept = manifest.notesShots.filter(\.kept).map(\.captured).sorted()
    }

    func shot(at time: Double) -> Int? {
        guard kept.count > 1,
              let take = takes.last(where: { $0.offset <= time }) ?? takes.first, let first = take.first else { return nil }
        let clock = first + UInt64((max(0, time - take.offset) * 1_000_000_000).rounded())
        return max(0, (kept.lastIndex { $0 <= clock }) ?? 0)
    }

    func start(of shot: Int) -> Double? {
        guard kept.count > 1, kept.indices.contains(shot) else { return nil }
        let captured = kept[shot]
        for take in takes {
            guard let first = take.first else { continue }
            let end = first + UInt64(take.seconds * 1_000_000_000)
            guard captured < end else { continue }
            return take.offset + (captured > first ? Double(captured - first) / 1_000_000_000 : 0)
        }
        return nil
    }
}

final class ScrubTrack: NSView {
    var fraction: Double = 0 { didSet { needsDisplay = true; setAccessibilityValue(fraction) } }
    var scrubbed: ((Double) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("Position")
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Position")
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { scrub(event) }
    override func mouseDragged(with event: NSEvent) { scrub(event) }

    func scrub(toFraction value: Double) {
        scrubbed?(min(max(value, 0), 1))
    }

    private func scrub(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        scrub(toFraction: bounds.width > 0 ? Double(point.x / bounds.width) : 0)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rail = CGRect(x: 0, y: (bounds.height - 4) / 2, width: bounds.width, height: 4)
        rail.fill(Theme.tileHover, radius: 2)
        let done = CGRect(x: 0, y: rail.minY, width: bounds.width * CGFloat(fraction), height: 4)
        done.fill(Theme.ink, radius: 2)
        let knob = CGRect(x: done.maxX - 6, y: (bounds.height - 12) / 2, width: 12, height: 12)
        knob.fill(Theme.ink, radius: 6)
    }
}

@MainActor
final class PlayerBar: Surface {
    let player: SessionPlayer?
    let play: TileButton
    let track = ScrubTrack()
    let time = text("", size: 12.5, color: Theme.inkSoft)
    let unavailable: NSTextField

    init(player: SessionPlayer?, unavailable reason: String? = nil, reveal: (() -> Void)? = nil) {
        self.player = player
        play = TileButton("Play", glyph: .play, style: .icon) {}
        unavailable = NSTextField(wrappingLabelWithString: reason ?? "")
        super.init(fill: Theme.tile, radius: Theme.tileRadius)
        time.font = Theme.mono(12.5)
        unavailable.font = Theme.font(13)
        unavailable.textColor = Theme.attentionInk
        play.onPress = { [weak self] in self?.player?.toggle() }
        track.scrubbed = { [weak self] fraction in
            guard let player = self?.player else { return }
            player.seek(fraction * player.duration)
        }
        var items: [NSView] = [play, track, time]
        if let reveal { items.append(TileButton("Show voice audio in Finder", glyph: .folder, style: .icon, action: reveal)) }
        let row = stack(items, spacing: 12)
        pin(row, inside: self, insets: NSEdgeInsets(top: 7, left: 8, bottom: 7, right: 10))
        if let reason {
            row.isHidden = true
            unavailable.stringValue = "Voice audio unavailable. " + reason
            pin(unavailable, inside: self, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        }
        identifier = NSUserInterfaceItemIdentifier("player")
        update()
    }

    required init?(coder: NSCoder) { nil }

    func update() {
        guard let player else { return }
        let playing = player.playing
        play.glyph = playing ? .pause : .play
        play.title = playing ? "Pause" : "Play"
        play.identifier = NSUserInterfaceItemIdentifier(play.title)
        track.fraction = player.duration > 0 ? player.position / player.duration : 0
        time.stringValue = player.label
        if let failure = player.failure {
            unavailable.stringValue = failure
            if unavailable.superview == nil {
                subviews.first?.isHidden = true
                pin(unavailable, inside: self, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
            }
        }
    }
}
