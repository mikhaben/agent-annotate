import AppKit
import Carbon

final class KeyView: FlippedView {
    var handler: ((NSEvent) -> Bool)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if handler?(event) != true { super.keyDown(with: event) }
    }
}

final class ThumbView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    var video = false { didSet { needsDisplay = true } }
    var placeholder = Glyph.document { didSet { needsDisplay = true } }
    var fills = true
    private var loading: Task<Void, Never>? { didSet { needsDisplay = true } }

    init(width: CGFloat, height: CGFloat) {
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: height))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    deinit { loading?.cancel() }

    var isLoading: Bool { loading != nil }

    func show(_ index: Int, of session: StoredSession, from store: SessionStore, maxPixels: Int) {
        image = store.readyThumbnail(session, index, maxPixels: maxPixels)
        guard image == nil else { return }
        loading = Task { [weak self] in
            let thumbnail = await store.thumbnail(session, index, maxPixels: maxPixels)
            guard !Task.isCancelled, let self else { return }
            image = thumbnail
            loading = nil
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = 8
        bounds.fill(Theme.tile, radius: radius)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        if let image {
            context.saveGState()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).addClip()
            let size = CGSize(width: image.width, height: image.height)
            let scale = fills ? max(bounds.width / size.width, bounds.height / size.height)
                : min(bounds.width / size.width, bounds.height / size.height)
            let drawn = CGSize(width: size.width * scale, height: size.height * scale)
            let rect = CGRect(x: (bounds.width - drawn.width) / 2, y: (bounds.height - drawn.height) / 2,
                              width: drawn.width, height: drawn.height)
            context.interpolationQuality = .high
            context.draw(image, in: rect)
            context.restoreGState()
        } else if !isLoading {
            placeholder.draw(in: CGRect(x: bounds.midX - 11, y: bounds.midY - 11, width: 22, height: 22), color: Theme.inkFaint)
        }
        guard video else { return }
        let badge = CGRect(x: bounds.midX - 14, y: bounds.midY - 14, width: 28, height: 28)
        badge.fill(NSColor.black.withAlphaComponent(0.55), radius: 14)
        Glyph.play.draw(in: badge.insetBy(dx: 8, dy: 8), color: .white)
    }
}

enum CopyButton {
    @MainActor static func make(_ label: String, style: TileButton.Style = .icon, height: CGFloat = Theme.controlHeight,
                                copy: @escaping () -> Bool) -> TileButton {
        let button = TileButton(label, glyph: .copy, style: style, height: height) {}
        button.onPress = { [weak button] in
            if copy() { button?.showCopied() }
        }
        return button
    }
}

final class SessionRowView: HoverControl {
    let session: StoredSession
    var selected = false { didSet { needsDisplay = true; setAccessibilityValue(selected ? 1 : 0) } }
    let thumb = ThumbView(width: 96, height: 60)
    let trailing: TileButton

    @MainActor
    init(_ session: StoredSession, time: String, trailing: TileButton, open: @escaping () -> Void) {
        self.session = session
        self.trailing = trailing
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("session " + session.id)
        setAccessibilityRole(.button)
        onPress = open
        thumb.video = session.manifest?.video != nil
        thumb.placeholder = session.manifest == nil ? .alert : .document
        let title = text(session.title, weight: .semibold)
        let contents = text(Self.detail(session), size: 13, color: session.manifest == nil ? Theme.attentionInk : Theme.inkFaint)
        let clock = text(time, size: 12.5, color: Theme.inkFaint)
        clock.font = Theme.mono(12.5)
        clock.setContentCompressionResistancePriority(.required, for: .horizontal)
        let labels = stack([title, contents], axis: .vertical, spacing: 3)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = stack([thumb, labels, spacer, clock, trailing], spacing: 14)
        pin(row, inside: self, insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 12))
        setAccessibilityLabel(Self.label(session))
    }

    private static func detail(_ session: StoredSession) -> String {
        switch session.content {
        case let .readable(manifest): manifest.contents
        case let .unreadable(reason): reason
        }
    }

    static func label(_ session: StoredSession) -> String {
        "\(session.title), \(detail(session)), \(HistoryPage.time(session.date))"
    }

    required init?(coder: NSCoder) { nil }

    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: Theme.cardRadius, yRadius: Theme.cardRadius).fill() }

    override func draw(_ dirtyRect: NSRect) {
        bounds.fill(hovering ? Theme.tile : Theme.card, radius: Theme.cardRadius,
                    ring: selected ? Theme.popoverRing.faded(2.5) : Theme.cardRing)
    }
}

@MainActor
final class HistoryPage: SettingsPage {
    let view: NSView
    let content = KeyView()
    private(set) var sessions: [StoredSession] = []
    private(set) var selected: String?
    private(set) var detail: SessionDetail?
    private(set) var purgeNote: String?
    private var list: HistoryList?
    private var shown: Shown?
    private unowned let app: AnnotateApp

    private struct Shown: Equatable {
        let sessions: [StoredSession]
        let purgeNote: String?
        let retentionDays: Int
        let today: Date
        let locale: Locale
        let zone: TimeZone
    }

    init(app: AnnotateApp) {
        self.app = app
        content.translatesAutoresizingMaskIntoConstraints = false
        content.identifier = NSUserInterfaceItemIdentifier("page History")
        view = content
        content.handler = { [weak self] event in self?.key(event) == true }
        app.history?.purge()
    }

    var keeper: HistoryKeeper? { app.history }

    var rows: [SessionRowView] { list?.rows ?? [] }

    func refresh() {
        guard let keeper else {
            shown = nil
            render(unavailable: true)
            return
        }
        if let note = keeper.takePurgeNote() { purgeNote = note }
        if let notice = keeper.pendingNotice {
            keeper.pendingNotice = nil
            app.showHistoryNotice(notice)
        }
        sessions = keeper.store.sessions()
        if let detail {
            if let session = sessions.first(where: { $0.id == detail.session.id }), session.manifest != nil {
                detail.update(session)
                return
            }
            closeDetail()
        }
        if selected.map({ id in !sessions.contains { $0.id == id } }) ?? true { selected = sessions.first?.id }
        let next = Shown(sessions: sessions, purgeNote: purgeNote, retentionDays: keeper.retentionDays,
                         today: Calendar.current.startOfDay(for: .now), locale: .current, zone: .current)
        if next == shown {
            updateSelection()
            if let window = content.window, window.firstResponder === window { window.makeFirstResponder(content) }
            return
        }
        render(unavailable: false)
        shown = next
    }

    func leave() {
        closeDetail()
    }

    private func render(unavailable: Bool) {
        for view in content.subviews { view.removeFromSuperview() }
        list = nil
        let keep = TileButton("Kept \(keeper?.retentionDays ?? HistoryKeeper.defaultRetention) days", glyph: .clock,
                              style: .ghost, height: 30) { [weak app] in app?.showSettings(.general) }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var parts: [NSView] = [stack([heading("History"), spacer, keep], spacing: 16)]
        if let purgeNote {
            let note = Surface(fill: Theme.card, radius: Theme.controlRadius)
            note.identifier = NSUserInterfaceItemIdentifier("purge note")
            pin(text(purgeNote, size: 13, weight: .semibold, color: Theme.inkSoft), inside: note,
                insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
            parts.append(note)
        }
        if unavailable {
            parts.append(empty(SessionArchiveUnavailable().localizedDescription, detail: nil))
        } else if sessions.isEmpty {
            parts.append(empty("No sessions yet",
                               detail: "Finished sessions stay here for \(keeper?.retentionDays ?? HistoryKeeper.defaultRetention) days."))
        } else {
            let list = HistoryList(sessions, makeRow: { [unowned self] in row($0) }, open: { [weak self] in self?.choose($0) })
            self.list = list
            parts.append(list)
        }
        let page = column(parts, spacing: 20)
        pin(page, inside: content)
        updateSelection()
        content.window?.contentView?.layoutSubtreeIfNeeded()
        list?.mountVisibleRows()
        content.window?.makeFirstResponder(content)
    }

    private func empty(_ title: String, detail: String?) -> NSView {
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.identifier = NSUserInterfaceItemIdentifier("history empty")
        var items: [NSView] = [GlyphView(.folder, side: 28, color: Theme.inkSoft), text(title, weight: .bold)]
        if let detail { items.append(text(detail, size: 13.5, color: Theme.inkFaint)) }
        let inner = stack(items, axis: .vertical, spacing: 8, alignment: .centerX)
        inner.setCustomSpacing(14, after: items[0])
        holder.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            inner.topAnchor.constraint(equalTo: holder.topAnchor, constant: 110),
            inner.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        return holder
    }

    private func row(_ session: StoredSession) -> SessionRowView {
        let time = Self.time(session.date)
        let trailing: TileButton
        if session.manifest == nil {
            trailing = TileButton("Delete session from \(time)", glyph: .trash, style: .danger) { [weak self] in
                self?.delete(session.id, reopen: false)
            }
        } else {
            trailing = CopyButton.make("Copy session from \(time)") { [weak app] in app?.copyStored(session) == true }
            trailing.isHidden = session.manifest?.canCopy != true
        }
        let row = SessionRowView(session, time: time, trailing: trailing) { [weak self] in self?.choose(session) }
        if let store = keeper?.store, session.screenshot(0) != nil { row.thumb.show(0, of: session, from: store, maxPixels: 240) }
        return row
    }

    private func choose(_ session: StoredSession) {
        selected = session.id
        open(session.id)
    }

    private func updateSelection() { list?.selected = selected }

    func open(_ id: String) {
        guard let session = sessions.first(where: { $0.id == id }), session.manifest != nil, let keeper else {
            updateSelection()
            return
        }
        closeDetail()
        selected = id
        keeper.pin(id)
        let detail = SessionDetail(app: app, session: session, page: self)
        self.detail = detail
        for view in content.subviews { view.removeFromSuperview() }
        list = nil
        shown = nil
        pin(detail.view, inside: content)
        detail.update(session)
        content.window?.makeFirstResponder(content)
        content.enclosingScrollView?.documentView?.scroll(.zero)
    }

    func closeDetail() {
        guard let detail else { return }
        self.detail = nil
        detail.leave()
        keeper?.unpin(detail.session.id)
    }

    func backToList() {
        closeDetail()
        refresh()
    }

    func step(_ delta: Int) {
        let visible = sessions
        let current = detail?.session.id ?? selected
        guard let at = visible.firstIndex(where: { $0.id == current }) else {
            selected = visible.first?.id
            updateSelection()
            return
        }
        let next = at + delta
        guard visible.indices.contains(next) else { return }
        selected = visible[next].id
        if detail != nil {
            if visible[next].manifest != nil { open(visible[next].id) }
        } else {
            updateSelection()
        }
    }

    func delete(_ id: String, reopen: Bool) {
        guard let keeper else { return }
        let next = detail?.session.id == id ? neighbour(of: id) : nil
        let countdown = keeper.delete(id)
        if let next { open(next) }
        app.settings?.toast.show(deletionText, action: "Undo", countdown: countdown) { [weak self] in
            guard let self else { return }
            keeper.undoDeletions()
            refresh()
            if reopen { open(id) }
        }
    }

    @discardableResult
    func remove(_ item: SessionItem, from id: String) -> Task<Void, Never> {
        if item == .words { keeper?.stopTranscribing(id) }
        return Task { [weak self] in
            guard let self, let keeper else { return }
            do {
                if case .lastItem = try await keeper.store.remove(item, from: id) { delete(id, reopen: true) }
            } catch {
                let reason = (error as? HistorySaveFailure)?.reason ?? error.localizedDescription
                app.showHistoryNotice(HistoryNotice(text: "Couldn’t finish deleting: \(reason)", alert: true))
            }
        }
    }

    private func neighbour(of id: String) -> String? {
        guard let at = sessions.firstIndex(where: { $0.id == id }) else { return nil }
        return (sessions[(at + 1)...].first { $0.manifest != nil } ?? sessions[..<at].last { $0.manifest != nil })?.id
    }

    private var deletionText: String {
        let count = keeper?.pendingDeletions.count ?? 0
        return count > 1 ? "\(count) sessions deleted" : "Session deleted"
    }

    func deletionsKept() {
        guard let toast = app.settings?.toast, toast.actionTitle == "Undo", toast.visibleText?.hasSuffix("deleted") == true else { return }
        if keeper?.pendingDeletions.isEmpty == false { toast.reword(deletionText) } else { toast.dismiss() }
    }

    func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch Int(event.keyCode) {
        case kVK_UpArrow: step(-1)
        case kVK_DownArrow: step(1)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard detail == nil, let selected else { return false }
            open(selected)
        case kVK_Escape:
            if detail != nil { backToList() } else { app.settings?.window.performClose(nil) }
        default: return false
        }
        return true
    }

    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return formatter.string(from: date)
    }

    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("jjmm")
        return formatter.string(from: date)
    }
}
