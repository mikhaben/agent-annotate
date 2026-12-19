import AppKit

final class ThumbnailButton: DockButton {
    var thumbnail: NSImage? { didSet { needsDisplay = true } }
    let number: Int

    init(number: Int, image: NSImage?, action: @escaping () -> Void) {
        self.number = number
        thumbnail = image
        super.init("Screenshot \(number)", action: action)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 92, height: 66) }

    override func draw(_ dirtyRect: NSRect) {
        let frame = bounds.insetBy(dx: 2, dy: 2)
        frame.fill(Theme.tile, radius: 8)
        if let thumbnail {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8).addClip()
            thumbnail.draw(in: frame, from: .zero, operation: .sourceOver, fraction: selected ? 1 : 0.55)
            NSGraphicsContext.restoreGraphicsState()
        }
        if selected {
            let ring = NSBezierPath(roundedRect: frame.insetBy(dx: -1, dy: -1), xRadius: 9, yRadius: 9)
            ring.lineWidth = 2
            Theme.accent.setStroke()
            ring.stroke()
        }
        let label = String(number)
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(10, .bold), .foregroundColor: Theme.ink]
        let size = label.size(withAttributes: attributes)
        let chip = CGRect(x: frame.minX + 5, y: frame.maxY - 19, width: max(15, size.width + 7), height: 15)
        chip.fill(NSColor.black.withAlphaComponent(0.72), radius: 4)
        label.draw(at: CGPoint(x: chip.midX - size.width / 2, y: chip.midY - size.height / 2), withAttributes: attributes)
    }

    override var isFlipped: Bool { false }
}

final class ThumbnailCross: HoverControl {
    init(_ label: String) {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(label)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        toolTip = label
        widthAnchor.constraint(equalToConstant: 24).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        bounds.fill(DockTheme.background, radius: 12)
        bounds.insetBy(dx: 2, dy: 2).fill(hovering ? Theme.attention : Theme.tileHover, radius: 10)
        Glyph.cross.draw(in: bounds.insetBy(dx: 6, dy: 6), color: hovering ? .white : Theme.ink)
    }
}

@MainActor
final class ReviewDock: NSObject, NSTextViewDelegate {
    private static let thumbnailPixels = 352

    let view: DockSurface
    private let image = NSImageView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let undoRemoval: DockButton
    private let messageRow: NSStackView
    private let back: DockButton
    private let forward: DockButton
    private let strip = NSStackView()
    private let clean: DockButton
    private let remove: DockButton
    private let removeThumbnail: ThumbnailCross
    private let copy: ToolbarButton
    private let discardButton: DockButton
    private let resumeButton: DockButton
    private let question = NSTextField(labelWithString: "")
    private let keep: DockButton
    private let confirm: DockButton
    private let actions: NSStackView
    private let asking: NSStackView
    private let notes = NSTextView()
    private let spokenScroll = NSScrollView()
    private let spokenLabel = NSTextField(labelWithString: "Spoken notes")
    private let spokenLines = stack([], axis: .vertical, spacing: 8)
    private(set) var spokenText: String?
    private let voiceStatus = NSTextField(wrappingLabelWithString: "")
    private let retry: DockButton
    private let voiceRow: NSStackView
    private let preview: NSView
    private weak var session: CaptureSession?
    private var shownImages: [Data] = []
    private var thumbnails: [Data: NSImage] = [:]
    private var shownPicture: Data?
    private let decoding = PixelBudget()
    private var loadingThumbnails: Task<Void, Never>?
    private var loadingPicture: Task<Void, Never>?
    private(set) var imageIndex = 0
    private var removed: CaptureSession.RemovedCapture?
    private let countdownLabel = CountdownLabel()
    private var hover: HoverWatch?
    private var confirmed: (() -> Void)?
    private let copyAction: () -> Void

    init(session: CaptureSession, resume: @escaping () -> Void, discard: @escaping () -> Void,
         captureClean: @escaping () -> Void, copyCapture: @escaping () -> Void, retryVoice: @escaping () -> Void) {
        self.session = session
        copyAction = copyCapture
        retry = DockButton("Retry", caption: "Retry", action: retryVoice)
        retry.compact = true
        clean = DockButton("Capture screenshot", icon: .scan, caption: "Capture screenshot", action: captureClean)
        remove = DockButton("Remove screenshot", icon: .trash, action: {})
        remove.compact = true
        removeThumbnail = ThumbnailCross("Remove this screenshot")
        copy = ToolbarButton("Copy", glyph: .copy, go: true, title: "Copy", action: {})
        back = DockButton("Previous screenshot", icon: .left, action: {})
        forward = DockButton("Next screenshot", icon: .right, action: {})
        undoRemoval = DockButton("Undo", caption: "Undo", action: {})
        undoRemoval.compact = true
        discardButton = DockButton("Discard", caption: "Discard", action: discard)
        discardButton.danger = true
        resumeButton = DockButton("Resume", caption: "Resume", action: resume)
        resumeButton.compact = true
        keep = DockButton("Keep", caption: "Keep", action: {})
        keep.compact = true
        confirm = DockButton("Discard anyway", caption: "Discard", action: {})
        confirm.danger = true

        let frame = NSView()
        frame.wantsLayer = true
        frame.layer?.backgroundColor = Theme.field.cgColor
        frame.layer?.cornerRadius = 14
        frame.translatesAutoresizingMaskIntoConstraints = false
        image.imageScaling = .scaleProportionallyUpOrDown
        image.setAccessibilityLabel("Screenshot preview")
        image.translatesAutoresizingMaskIntoConstraints = false
        remove.translatesAutoresizingMaskIntoConstraints = false
        clean.translatesAutoresizingMaskIntoConstraints = false
        frame.addSubview(image)
        frame.addSubview(remove)
        frame.addSubview(clean)
        NSLayoutConstraint.activate([
            frame.widthAnchor.constraint(equalToConstant: 560),
            frame.heightAnchor.constraint(equalToConstant: 404),
            image.leadingAnchor.constraint(equalTo: frame.leadingAnchor, constant: 18),
            image.trailingAnchor.constraint(equalTo: frame.trailingAnchor, constant: -18),
            image.topAnchor.constraint(equalTo: frame.topAnchor, constant: 10),
            image.bottomAnchor.constraint(equalTo: frame.bottomAnchor, constant: -10),
            remove.topAnchor.constraint(equalTo: frame.topAnchor, constant: 10),
            remove.trailingAnchor.constraint(equalTo: frame.trailingAnchor, constant: -10),
            clean.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            clean.centerYAnchor.constraint(equalTo: frame.centerYAnchor),
        ])
        preview = frame

        let scroll = NSScrollView()
        Self.quietScroller(scroll)
        scroll.documentView = notes
        let field = Surface(fill: Theme.field, radius: 14, ring: Theme.selectionRing)
        pin(scroll, inside: field, insets: NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 1))
        notes.string = session.text
        notes.font = Theme.font(14)
        notes.textColor = DockTheme.white
        notes.drawsBackground = false
        notes.insertionPointColor = DockTheme.white
        notes.isRichText = false
        notes.isAutomaticQuoteSubstitutionEnabled = false
        notes.isAutomaticDashSubstitutionEnabled = false
        notes.isVerticallyResizable = true
        notes.autoresizingMask = .width
        notes.textContainer?.widthTracksTextView = true
        notes.textContainerInset = NSSize(width: 9, height: 11)
        notes.setAccessibilityLabel("Instructions")
        field.heightAnchor.constraint(equalToConstant: 76).isActive = true
        message.textColor = Theme.attentionInk
        message.font = Theme.font(13)
        let spokenPage = FlippedView()
        spokenPage.translatesAutoresizingMaskIntoConstraints = false
        pin(spokenLines, inside: spokenPage)
        spokenLines.setAccessibilityLabel("Spoken notes")
        Self.quietScroller(spokenScroll)
        spokenScroll.documentView = spokenPage
        NSLayoutConstraint.activate([
            spokenPage.topAnchor.constraint(equalTo: spokenScroll.contentView.topAnchor),
            spokenPage.leadingAnchor.constraint(equalTo: spokenScroll.contentView.leadingAnchor),
            spokenPage.widthAnchor.constraint(equalTo: spokenScroll.contentView.widthAnchor),
        ])
        spokenScroll.isHidden = true
        voiceStatus.textColor = Theme.attentionInk
        voiceStatus.font = Theme.font(13)
        voiceStatus.setAccessibilityLabel("Voice status")
        voiceStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        voiceStatus.preferredMaxLayoutWidth = 200
        voiceRow = horizontal([voiceStatus, NSView(), retry], spacing: 8)
        voiceRow.isHidden = true
        messageRow = horizontal([message, NSView(), undoRemoval, countdownLabel], spacing: 8)
        messageRow.isHidden = true
        let instructionsLabel = Self.caption("Instructions")
        spokenLabel.font = Theme.font(13, .semibold)
        spokenLabel.textColor = Theme.inkFaint
        spokenLabel.isHidden = true
        let side = NSStackView(views: [instructionsLabel, field, spokenLabel, spokenScroll, voiceRow, messageRow])
        side.orientation = .vertical
        side.alignment = .leading
        side.spacing = 8
        side.setCustomSpacing(18, after: field)
        side.setHuggingPriority(.defaultLow, for: .vertical)
        for row in [field, spokenScroll, voiceRow, messageRow] as [NSView] {
            row.widthAnchor.constraint(equalTo: side.widthAnchor).isActive = true
        }
        side.widthAnchor.constraint(equalToConstant: 326).isActive = true
        let top = NSStackView(views: [preview, side])
        top.alignment = .top
        top.spacing = 20
        side.heightAnchor.constraint(equalTo: preview.heightAnchor).isActive = true

        strip.spacing = 8
        let rule = NSBox()
        rule.boxType = .custom
        rule.borderColor = DockTheme.outline
        rule.borderWidth = 1
        rule.fillColor = .clear
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        question.font = Theme.font(13.5, .semibold)
        question.textColor = DockTheme.white
        actions = horizontal([discardButton, resumeButton, copy], spacing: 8)
        asking = horizontal([question, keep, confirm], spacing: 8)
        asking.isHidden = true
        let footer = horizontal([back, strip, forward, NSView(), asking, actions], spacing: 6)
        let rows = [top, rule, footer]
        let content = NSStackView(views: rows)
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 14
        for row in rows { row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        view = DockSurface(content, padding: 16)
        super.init()
        notes.delegate = self
        hover = HoverWatch(messageRow) { [weak self] in self?.countdownLabel.hold($0) }
        countdownLabel.ended = { [weak self] in self?.showMessage(nil) }
        removeThumbnail.onPress = { [weak self] in self?.removeCapture() }
        for button in [copy, back, forward, remove, undoRemoval, keep, confirm] as [NSButton] {
            button.target = self
        }
        copy.action = #selector(copyResult)
        back.action = #selector(previous)
        forward.action = #selector(next)
        remove.action = #selector(removeCapture)
        undoRemoval.action = #selector(undoRemove)
        keep.action = #selector(keepWork)
        confirm.action = #selector(confirmDiscard)
        update()
    }

    private static func quietScroller(_ scroll: NSScrollView) {
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
    }

    private func showLines(_ notes: String) {
        for view in spokenLines.arrangedSubviews { view.removeFromSuperview() }
        for line in SpokenLine.parse(notes) {
            let words = NSTextField(wrappingLabelWithString: line.text)
            words.font = Theme.font(14)
            words.textColor = Theme.ink
            words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            var row: NSView = words
            if let shot = line.shot {
                let chip = TileButton("\(shot + 1)", height: 22) { [weak self] in
                    guard let self, shownImages.indices.contains(shot) else { return }
                    show(shot)
                }
                chip.identifier = NSUserInterfaceItemIdentifier("Show image \(shot + 1)")
                chip.setAccessibilityLabel("Show image \(shot + 1)")
                row = spokenRow(chip, words)
            }
            spokenLines.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: spokenLines.widthAnchor).isActive = true
        }
    }

    private static func caption(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = Theme.font(13, .semibold)
        label.textColor = Theme.inkFaint
        return label
    }

    func update() {
        guard let session else { return }
        if shownImages != session.reviewImages {
            shownImages = session.reviewImages
            imageIndex = min(imageIndex, max(0, shownImages.count - 1))
            rebuildStrip()
        }
        remove.isHidden = shownImages.isEmpty
        clean.isHidden = session.marks.count > 0 || !shownImages.isEmpty
        clean.isEnabled = !session.takingCleanShot
        updateNavigation()
        updateExportControls()
        if let issue = session.message { showMessage(issue) }
    }

    private func rebuildStrip() {
        for view in strip.arrangedSubviews { view.removeFromSuperview() }
        thumbnails = thumbnails.filter { shownImages.contains($0.key) }
        for (index, png) in shownImages.enumerated() {
            let button = ThumbnailButton(number: index + 1, image: thumbnails[png]) { [weak self] in self?.show(index) }
            strip.addArrangedSubview(button)
        }
        loadThumbnails()
    }

    var isLoading: Bool { loadingThumbnails != nil || loadingPicture != nil }

    private func loadThumbnails() {
        loadingThumbnails?.cancel()
        let images = shownImages
        let budget = decoding
        let pixels = Self.thumbnailPixels
        loadingThumbnails = Task { [weak self] in
            await withTaskGroup(of: (Int, CGImage?).self) { group in
                for (index, png) in images.enumerated() where self?.thumbnails[png] == nil {
                    group.addTask { (index, await ShownPicture.shrink(png, maxPixels: pixels, budget: budget)) }
                }
                for await (index, small) in group {
                    guard !Task.isCancelled, let self, let small else { continue }
                    let thumbnail = NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
                    self.thumbnails[images[index]] = thumbnail
                    (self.strip.arrangedSubviews[index] as? ThumbnailButton)?.thumbnail = thumbnail
                }
            }
            guard !Task.isCancelled else { return }
            self?.loadingThumbnails = nil
        }
    }

    private func showPicture() {
        let png = shownImages.indices.contains(imageIndex) ? shownImages[imageIndex] : nil
        guard png != shownPicture else { return }
        shownPicture = png
        loadingPicture?.cancel()
        let space = (view.window?.screen ?? NSScreen.main)?.colorSpace?.cgColorSpace
        loadingPicture = Task { [weak self] in
            let picture = await ShownPicture.decode(png, for: space)
            guard !Task.isCancelled, let self else { return }
            image.image = picture.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            loadingPicture = nil
        }
    }

    private func show(_ index: Int) {
        imageIndex = index
        updateNavigation()
    }

    func textDidChange(_ notification: Notification) {
        session?.text = notes.string
        updateExportControls()
    }

    func showMessage(_ text: String?) {
        removed = nil
        countdownLabel.follow(nil)
        message.stringValue = text ?? ""
        undoRemoval.isHidden = true
        messageRow.isHidden = text == nil
    }

    var messageText: String? { messageRow.isHidden ? nil : message.stringValue }
    var voiceStatusText: String? { voiceRow.isHidden ? nil : voiceStatus.stringValue }
    var thumbnailCount: Int { strip.arrangedSubviews.count }
    var askingDiscard: Bool { !asking.isHidden }
    var discardQuestion: String? { askingDiscard ? question.stringValue : nil }
    var canUndoRemoval: Bool { removed != nil }
    var removalCountdown: String? { countdownLabel.shown }

    func setVoice(notes: String?, transcribing: Bool, transforming: Bool = false, failure: String?,
                  retry canRetry: Bool) {
        if spokenText != notes {
            spokenText = notes
            showLines(notes ?? "")
        }
        spokenScroll.isHidden = notes == nil
        spokenLabel.isHidden = notes == nil
        voiceStatus.stringValue = failure ?? (transcribing ? "Transcribing…" : transforming ? "Transforming…" : "")
        voiceRow.isHidden = failure == nil && !transcribing && !transforming
        retry.isHidden = !canRetry || transcribing || transforming
        updateExportControls()
    }

    func askDiscard(_ text: String, confirm: @escaping () -> Void) {
        question.stringValue = text
        confirmed = confirm
        asking.isHidden = false
        actions.isHidden = true
        view.window?.makeFirstResponder(keep)
    }

    @objc private func keepWork() {
        confirmed = nil
        asking.isHidden = true
        actions.isHidden = false
        view.window?.contentView?.needsLayout = true
    }

    @objc private func confirmDiscard() {
        let confirmed = confirmed
        self.confirmed = nil
        confirmed?()
    }

    private func updateExportControls() {
        copy.isEnabled = session?.export.isEmpty == false && session?.takingCleanShot == false
        copy.needsDisplay = true
    }

    private func updateNavigation() {
        let total = shownImages.count
        showPicture()
        back.isEnabled = imageIndex > 0
        forward.isEnabled = imageIndex + 1 < total
        back.isHidden = total < 2
        forward.isHidden = total < 2
        for case let (index, button as ThumbnailButton) in strip.arrangedSubviews.enumerated() {
            button.selected = index == imageIndex
        }
        removeThumbnail.removeFromSuperview()
        if let selected = strip.arrangedSubviews.indices.contains(imageIndex) ? strip.arrangedSubviews[imageIndex] : nil {
            removeThumbnail.translatesAutoresizingMaskIntoConstraints = false
            selected.addSubview(removeThumbnail)
            NSLayoutConstraint.activate([
                removeThumbnail.trailingAnchor.constraint(equalTo: selected.trailingAnchor, constant: 6),
                removeThumbnail.topAnchor.constraint(equalTo: selected.topAnchor, constant: -6),
            ])
        }
    }

    @objc private func previous() { show(max(0, imageIndex - 1)) }
    @objc private func next() { show(min(shownImages.count - 1, imageIndex + 1)) }

    @objc func removeCapture() {
        guard let session, let removal = session.removeReviewCapture(at: imageIndex) else { return }
        update()
        removed = removal
        message.stringValue = "Removed screenshot \(removal.index + 1)"
        undoRemoval.isHidden = false
        countdownLabel.follow(Countdown {})
        messageRow.isHidden = false
    }

    @objc func undoRemove() {
        guard let session, let removed else { return }
        self.removed = nil
        session.restore(removed)
        imageIndex = removed.index
        update()
        showMessage(nil)
    }

    @objc private func copyResult() {
        copyAction()
        view.window?.contentView?.needsLayout = true
    }
}
