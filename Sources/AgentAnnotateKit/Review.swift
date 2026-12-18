import AppKit

@MainActor
final class ReviewDock: NSObject, NSTextViewDelegate {
    let view: DockSurface
    private let image = NSImageView()
    private let count = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let back: DockButton
    private let forward: DockButton
    private let clean: DockButton
    private let remove: DockButton
    private let copy: DockButton
    private let save: DockButton?
    private let notes = NSTextView()
    private let spokenScroll = NSTextView.scrollableTextView()
    private let spoken: NSTextView
    private let voiceStatus = NSTextField(wrappingLabelWithString: "")
    private let retry: DockButton
    private let voiceRow: NSStackView
    private let photoRow: NSStackView
    private let cleanRow: NSStackView
    private weak var session: CaptureSession?
    private var shownImages: [Data] = []
    private var imageIndex = 0
    private var videoExporting = false
    private let copyAction: () -> Void

    init(session: CaptureSession, video: Bool, resume: @escaping () -> Void,
         discard: @escaping () -> Void, captureClean: @escaping () -> Void,
         saveVideo: @escaping () -> Void, copyCapture: @escaping () -> Void, retryVoice: @escaping () -> Void) {
        self.session = session
        copyAction = copyCapture
        guard let spoken = spokenScroll.documentView as? NSTextView else {
            preconditionFailure("A scrollable text view holds a text view")
        }
        self.spoken = spoken
        retry = DockButton("Retry", symbol: "arrow.clockwise", caption: "Retry", action: retryVoice)
        clean = DockButton("Capture screenshot", symbol: "camera", caption: "Capture screenshot", action: captureClean)
        remove = DockButton("Remove capture", symbol: "trash", caption: "Remove capture", action: {})
        copy = DockButton("Copy", symbol: "document.on.document", caption: "Copy", action: {})
        save = video ? DockButton("Save video", symbol: "square.and.arrow.up", caption: "Save video", action: saveVideo) : nil
        back = DockButton("Previous capture", symbol: "chevron.left", action: {})
        forward = DockButton("Next capture", symbol: "chevron.right", action: {})

        let images = NSStackView(views: [back, image, forward])
        images.alignment = .centerY
        photoRow = images
        cleanRow = horizontal([clean, NSView()])
        let header = horizontal([count, NSView(), remove,
                                 DockButton("Resume", symbol: "arrow.left", caption: "Resume", action: resume)])
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = notes
        notes.string = session.text
        notes.font = .systemFont(ofSize: 15)
        notes.textColor = DockTheme.white
        notes.backgroundColor = NSColor.white.withAlphaComponent(0.055)
        notes.insertionPointColor = DockTheme.white
        notes.isRichText = false
        notes.isAutomaticQuoteSubstitutionEnabled = false
        notes.isAutomaticDashSubstitutionEnabled = false
        notes.isVerticallyResizable = true
        notes.autoresizingMask = .width
        notes.textContainer?.widthTracksTextView = true
        notes.textContainerInset = NSSize(width: 8, height: 8)
        notes.setAccessibilityLabel("Instructions")
        scroll.heightAnchor.constraint(equalToConstant: 70).isActive = true
        count.textColor = DockTheme.white
        count.font = .systemFont(ofSize: 13, weight: .semibold)
        message.textColor = Theme.attentionInk
        message.font = .systemFont(ofSize: 13)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.setAccessibilityLabel("Captured image preview")
        image.widthAnchor.constraint(equalToConstant: 340).isActive = true
        image.heightAnchor.constraint(equalToConstant: 200).isActive = true
        spoken.isEditable = false
        spoken.isSelectable = true
        spoken.drawsBackground = false
        spoken.textContainerInset = NSSize(width: 0, height: 4)
        spoken.setAccessibilityLabel("Spoken notes")
        spokenScroll.drawsBackground = false
        spokenScroll.hasVerticalScroller = true
        spokenScroll.heightAnchor.constraint(equalToConstant: 90).isActive = true
        spokenScroll.isHidden = true
        voiceStatus.textColor = Theme.attentionInk
        voiceStatus.font = .systemFont(ofSize: 13)
        voiceStatus.setAccessibilityLabel("Voice status")
        voiceStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        voiceStatus.setContentHuggingPriority(.defaultLow, for: .horizontal)
        voiceStatus.preferredMaxLayoutWidth = 340
        voiceRow = horizontal([voiceStatus, retry])
        voiceRow.isHidden = true
        let footer = horizontal([
            DockButton("Discard", caption: "Discard", action: discard), NSView(), copy,
        ])
        let rows = [header, images, cleanRow, scroll, spokenScroll, voiceRow, message, footer] + (save.map { [horizontal([$0, NSView()])] } ?? [])
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 6
        stack.widthAnchor.constraint(equalToConstant: 448).isActive = true
        for row in rows { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        view = DockSurface(stack, padding: 14)
        super.init()
        notes.delegate = self
        for button in [copy, back, forward, remove] { button.target = self }
        copy.action = #selector(copyResult)
        back.action = #selector(previous)
        forward.action = #selector(next)
        remove.action = #selector(removeCapture)
        update()
    }

    func update() {
        guard let session else { return }
        if shownImages != session.reviewImages {
            shownImages = session.reviewImages
            imageIndex = min(imageIndex, max(0, shownImages.count - 1))
        }
        photoRow.isHidden = shownImages.isEmpty
        remove.isHidden = shownImages.isEmpty
        cleanRow.isHidden = session.marks.count > 0 || !shownImages.isEmpty
        clean.isEnabled = !session.takingCleanShot
        clean.needsDisplay = true
        updateNavigation()
        updateExportControls()
        if let issue = session.message { showMessage(issue) }
    }

    func textDidChange(_ notification: Notification) {
        session?.text = notes.string
        updateExportControls()
    }

    func showMessage(_ text: String?) {
        message.stringValue = text ?? ""
        message.isHidden = text == nil
    }

    var spokenText: String? { spokenScroll.isHidden ? nil : spoken.string }
    var voiceStatusText: String? { voiceRow.isHidden ? nil : voiceStatus.stringValue }

    func setVoice(notes: String?, transcribing: Bool, transforming: Bool = false, failure: String?,
                  retry canRetry: Bool) {
        if spoken.string != notes ?? "" {
            spoken.string = notes ?? ""
            spoken.font = .systemFont(ofSize: 13)
            spoken.textColor = DockTheme.white
        }
        spokenScroll.isHidden = notes == nil
        voiceStatus.stringValue = failure ?? (transcribing ? "Transcribing…" : transforming ? "Transforming…" : "")
        voiceRow.isHidden = failure == nil && !transcribing && !transforming
        retry.isHidden = !canRetry || transcribing || transforming
        updateExportControls()
    }

    func setVideoExporting(_ exporting: Bool) {
        videoExporting = exporting
        if exporting { showMessage("Saving video…") }
        updateExportControls()
    }

    private func updateExportControls() {
        let enabled = session?.export.isEmpty == false && session?.takingCleanShot == false
        copy.isEnabled = enabled
        copy.needsDisplay = true
        save?.isEnabled = !videoExporting
        save?.needsDisplay = true
    }

    private func updateNavigation() {
        let total = shownImages.count
        image.image = shownImages.indices.contains(imageIndex) ? NSImage(data: shownImages[imageIndex]) : nil
        count.stringValue = total == 0 ? "Review" : "Capture \(imageIndex + 1) of \(total)"
        back.isEnabled = imageIndex > 0
        forward.isEnabled = imageIndex + 1 < total
        back.needsDisplay = true
        forward.needsDisplay = true
    }

    @objc private func previous() { imageIndex -= 1; updateNavigation() }
    @objc private func next() { imageIndex += 1; updateNavigation() }

    @objc private func removeCapture() {
        session?.removeReviewCapture(at: imageIndex)
        update()
    }

    @objc private func copyResult() {
        copyAction()
        view.window?.contentView?.needsLayout = true
    }
}
