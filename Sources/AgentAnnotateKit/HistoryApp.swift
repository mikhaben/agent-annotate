import AppKit

extension AnnotateApp {
    func makeHistory() -> HistoryKeeper? {
        guard let store = environment.archive as? SessionStore else { return nil }
        let keeper = HistoryKeeper(store: store, defaults: environment.defaults, credential: { [weak self] in
            guard let self else { throw CancellationError() }
            return try voiceCredential()
        }, makeTranscriber: environment.services.makeTranscriber, makeTransformer: { [unowned self] in transformerWithCurrentSettings() })
        keeper.notify = { [weak self] notice in self?.showHistoryNotice(notice) }
        keeper.openProviders = { [weak self] in
            self?.viewer?.close()
            self?.showSettings(.providers)
        }
        keeper.changed = { [weak self] in self?.historyChanged() }
        keeper.deletionsKept = { [weak self] in (self?.settings?.page as? HistoryPage)?.deletionsKept() }
        return keeper
    }

    func installHistory() {
        history?.start()
        showViewer = { [weak self] screenshots, index in
            guard let self else { return }
            openViewer(ViewerContent(live: screenshots), at: index, from: recording?.captures.slotOnScreen)
        }
        showHistory = { [weak self] in self?.showSettings(.history) }
    }

    func historyChanged() {
        if let page = settings?.page as? HistoryPage { page.refresh() }
        viewer?.refresh()
    }

    func showHistoryNotice(_ notice: HistoryNotice) {
        if let toast = viewer?.isOpen == true ? viewer?.toast : settings?.toast {
            if notice.alert || notice.action == nil {
                toast.show(notice.text, action: notice.action, alert: notice.alert,
                           lasts: notice.alert ? nil : Toast.brief, perform: notice.perform, undo: notice.undo)
            } else {
                toast.show(notice.text, action: notice.action, countdown: Countdown(HistoryKeeper.undoWindow) {},
                           perform: notice.perform)
            }
        } else {
            pendingHistoryNotice = notice
        }
    }

    var pendingHistoryNotice: HistoryNotice? {
        get { history?.pendingNotice }
        set { history?.pendingNotice = newValue }
    }

    func copyStored(_ session: StoredSession) -> Bool {
        guard let manifest = session.manifest, let store = history?.store else { return false }
        let images = manifest.screenshots.indices.compactMap { store.image(session, $0) }
        guard images.count == manifest.screenshots.count else {
            showHistoryNotice(HistoryNotice(text: "Couldn’t copy: a screenshot of this session is missing from its folder.",
                                            alert: true))
            return false
        }
        return report(CaptureExport(text: manifest.copiedText, images: images).copy(to: pasteboard()))
    }

    func copyText(_ text: String) -> Bool {
        let board = pasteboard()
        board.clearContents()
        return report(board.setString(text, forType: .string))
    }

    func copyImage(_ data: Data?) -> Bool {
        guard let data else {
            showHistoryNotice(HistoryNotice(text: "Couldn’t copy: the screenshot file is missing.", alert: true))
            return false
        }
        return report(CaptureExport(text: "", images: [data]).copy(to: pasteboard()))
    }

    private func report(_ copied: Bool) -> Bool {
        if !copied { showHistoryNotice(HistoryNotice(text: "Couldn’t write to the clipboard.", alert: true)) }
        return copied
    }

    func reveal(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            showHistoryNotice(HistoryNotice(text: "\(url.lastPathComponent) is no longer on this Mac.", alert: true))
            return
        }
        environment.reveal([url])
    }

    func openViewer(_ content: ViewerContent, at index: Int, from thumbnail: CGRect? = nil) {
        let viewer = viewer ?? SessionViewer(app: self)
        self.viewer = viewer
        viewer.show(content, at: index, from: thumbnail)
    }

    func openStoredViewer(_ session: StoredSession, at index: Int, from thumbnail: CGRect? = nil) {
        guard session.manifest?.screenshots.indices.contains(index) == true else { return }
        openViewer(.stored(session.id), at: index, from: thumbnail)
    }

    @discardableResult
    func closePreview() -> Bool {
        guard let viewer, viewer.isOpen, viewer.isLive else { return false }
        viewer.close()
        return true
    }
}
