import AppKit

final class ThumbnailButton: DockButton {
    let thumbnail: NSImage?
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

@MainActor
final class ReviewDock: NSObject, NSTextViewDelegate {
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
    private let removeThumbnail: DockButton
    private let copy: ToolbarButton
    private let discardButton: DockButton
    private let resumeButton: DockButton
    private let question = NSTextField(labelWithString: "")
    private let keep: DockButton
    private let confirm: DockButton
    private let actions: NSStackView
    private let asking: NSStackView
    private let notes = NSTextView()
    private let spokenScroll = NSTextView.scrollableTextView()
    private let spokenLabel = NSTextField(labelWithString: "Spoken notes")
    private let spoken: NSTextView
    private let voiceStatus = NSTextField(wrappingLabelWithString: "")
    private let retry: DockButton
    private let voiceRow: NSStackView
    private let preview: NSView
    private weak var session: CaptureSession?
    private var shownImages: [Data] = []
    private var thumbnails: [NSImage?] = []
    private(set) var imageIndex = 0
    private var removed: CaptureSession.RemovedCapture?
    private var confirmed: (() -> Void)?
    private let copyAction: () -> Void

    init(session: CaptureSession, resume: @escaping () -> Void, discard: @escaping () -> Void,
         captureClean: @escaping () -> Void, copyCapture: @escaping () -> Void, retryVoice: @escaping () -> Void) {
        self.session = session
        copyAction = copyCapture
        guard let spoken = spokenScroll.documentView as? NSTextView else {
            preconditionFailure("A scrollable text view holds a text view")
        }
        self.spoken = spoken
        retry = DockButton("Retry", caption: "Retry", action: retryVoice)
        retry.compact = true
        clean = DockButton("Capture screenshot", symbol: "camera", caption: "Capture screenshot", action: captureClean)
        remove = DockButton("Remove screenshot", symbol: "trash", action: {})
        remove.compact = true
        removeThumbnail = DockButton("Remove this screenshot", symbol: "xmark", action: {})
        removeThumbnail.compact = true
        copy = ToolbarButton("Copy", glyph: .copy, go: true, title: "Copy", action: {})
        back = DockButton("Previous screenshot", symbol: "chevron.left", action: {})
        forward = DockButton("Next screenshot", symbol: "chevron.right", action: {})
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
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = notes
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 12
        scroll.layer?.backgroundColor = Theme.field.cgColor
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
        scroll.heightAnchor.constraint(equalToConstant: 74).isActive = true
        message.textColor = Theme.attentionInk
        message.font = Theme.font(13)
        spoken.isEditable = false
        spoken.isSelectable = true
        spoken.drawsBackground = false
        spoken.textContainerInset = NSSize(width: 0, height: 2)
        spoken.setAccessibilityLabel("Spoken notes")
        spokenScroll.drawsBackground = false
        spokenScroll.hasVerticalScroller = true
        spokenScroll.isHidden = true
        voiceStatus.textColor = Theme.attentionInk
        voiceStatus.font = Theme.font(13)
        voiceStatus.setAccessibilityLabel("Voice status")
        voiceStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        voiceStatus.preferredMaxLayoutWidth = 200
        voiceRow = horizontal([voiceStatus, NSView(), retry], spacing: 8)
        voiceRow.isHidden = true
        messageRow = horizontal([message, NSView(), undoRemoval], spacing: 8)
        messageRow.isHidden = true
        let instructionsLabel = Self.caption("Instructions")
        spokenLabel.font = Theme.font(13, .semibold)
        spokenLabel.textColor = Theme.inkFaint
        spokenLabel.isHidden = true
        let side = NSStackView(views: [instructionsLabel, scroll, spokenLabel, spokenScroll, voiceRow, messageRow])
        side.orientation = .vertical
        side.alignment = .leading
        side.spacing = 8
        side.setCustomSpacing(18, after: scroll)
        side.setHuggingPriority(.defaultLow, for: .vertical)
        for row in [scroll, spokenScroll, voiceRow, messageRow] as [NSView] {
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
        for button in [copy, back, forward, remove, removeThumbnail, undoRemoval, keep, confirm] as [NSButton] {
            button.target = self
        }
        copy.action = #selector(copyResult)
        back.action = #selector(previous)
        forward.action = #selector(next)
        remove.action = #selector(removeCapture)
        removeThumbnail.action = #selector(removeCapture)
        undoRemoval.action = #selector(undoRemove)
        keep.action = #selector(keepWork)
        confirm.action = #selector(confirmDiscard)
        update()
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
            thumbnails = shownImages.map { NSImage(data: $0) }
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
        for (index, thumbnail) in thumbnails.enumerated() {
            let button = ThumbnailButton(number: index + 1, image: thumbnail) { [weak self] in self?.show(index) }
            strip.addArrangedSubview(button)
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
        message.stringValue = text ?? ""
        undoRemoval.isHidden = true
        messageRow.isHidden = text == nil
    }

    var messageText: String? { messageRow.isHidden ? nil : message.stringValue }
    var spokenText: String? { spokenScroll.isHidden ? nil : spoken.string }
    var voiceStatusText: String? { voiceRow.isHidden ? nil : voiceStatus.stringValue }
    var thumbnailCount: Int { strip.arrangedSubviews.count }
    var askingDiscard: Bool { !asking.isHidden }
    var discardQuestion: String? { askingDiscard ? question.stringValue : nil }
    var canUndoRemoval: Bool { removed != nil }

    func setVoice(notes: String?, transcribing: Bool, transforming: Bool = false, failure: String?,
                  retry canRetry: Bool) {
        if spoken.string != notes ?? "" {
            spoken.string = notes ?? ""
            spoken.font = Theme.font(14)
            spoken.textColor = DockTheme.white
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
        image.image = shownImages.indices.contains(imageIndex) ? NSImage(data: shownImages[imageIndex]) : nil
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
                removeThumbnail.widthAnchor.constraint(equalToConstant: 20),
                removeThumbnail.heightAnchor.constraint(equalToConstant: 20),
                removeThumbnail.trailingAnchor.constraint(equalTo: selected.trailingAnchor, constant: 4),
                removeThumbnail.topAnchor.constraint(equalTo: selected.topAnchor, constant: -4),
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
