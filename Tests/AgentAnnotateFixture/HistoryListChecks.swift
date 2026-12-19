@testable import AgentAnnotateKit
import AppKit

extension AnnotateApp {
    private static let listed = 60

    static func checkHistoryList() async throws {
        let root = try HistoryCheck.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = try VoiceRig()
        defer { rig.finish() }
        let app = HistoryCheck.app(rig, root: root)
        guard let keeper = app.history else { throw VoiceFailure(message: "History is missing") }
        defer { keeper.stop() }
        try fill(keeper.store)
        let page = try HistoryUI.page(app)
        guard let scroll = page.content.enclosingScrollView, let list = list(in: page) else {
            throw VoiceFailure(message: "History shows no list")
        }
        try await checkThumbnails(app, page, keeper.store)
        try checkScrolling(page, list, scroll)
        try checkFocusedRowStays(app, page, scroll)
        try checkAccessibility(page, list)
        page.backToList()
        try await checkRefresh(app, page, keeper.store)
        app.settings?.window.close()
    }

    private static func fill(_ store: SessionStore) throws {
        let png = try HistoryCheck.png(0.2, width: 640, height: 400)
        for index in 0..<listed {
            let finished = Date(timeIntervalSinceNow: -Double(index) * 5 * 3600 - 60)
            let folder = store.root.appendingPathComponent(String(format: "session %02d", index), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if index != 1 { try png.write(to: folder.appendingPathComponent("1.png")) }
            try SessionStore.write(SessionManifest(
                startedAt: finished.addingTimeInterval(-60), finishedAt: finished, target: "Window \(index)", copiedText: "",
                instructions: "", spokenNotes: "", screenshots: ["1.png"], video: nil, videoSeconds: nil, voice: [],
                voiceProvider: nil, voiceModel: nil, notesShots: []), in: folder)
        }
    }

    private static func list(in page: HistoryPage) -> HistoryList? {
        VoiceCheck.subviews(of: page.content).compactMap { $0 as? HistoryList }.first
    }

    private static func checkThumbnails(_ app: AnnotateApp, _ page: HistoryPage, _ store: SessionStore) async throws {
        try HistoryCheck.expect(page.rows.allSatisfy { $0.thumb.image == nil && $0.thumb.isLoading },
                                "Opening History must not wait for thumbnails")
        try await HistoryUI.thumbnailsLoaded(app)
        for (index, row) in page.rows.enumerated() where index != 1 {
            let image = row.thumb.image
            try HistoryCheck.expect(image.map { max($0.width, $0.height) } == 240, "Row \(index) must show a thumbnail decoded at 240 pixels")
        }
        try HistoryCheck.expect(page.rows[1].thumb.image == nil && !page.rows[1].thumb.isLoading,
                                "A missing screenshot must end loading and show its placeholder")
        try HistoryCheck.expect(store.readyThumbnail(page.sessions[0], 0, maxPixels: 240) != nil, "A loaded thumbnail must be reused")
    }

    private static func checkScrolling(_ page: HistoryPage, _ list: HistoryList, _ scroll: NSScrollView) throws {
        let clip = scroll.contentView
        let reach = (scroll.documentView?.frame.height ?? 0) - clip.bounds.height
        let fits = Int(clip.bounds.height / HistoryList.rowHeight) + 3
        var seen: Set<String> = []
        for step in 0...80 {
            clip.scroll(to: CGPoint(x: 0, y: reach * Double(step) / 80))
            let visible = list.convert(clip.bounds, from: clip).intersection(list.bounds)
            let rows = page.rows
            try HistoryCheck.expect(rows.count <= fits, "Only rows near the viewport may exist: \(rows.count) of \(page.sessions.count), limit \(fits)")
            let covered = rows.filter { $0.frame.intersects(visible) }
            try HistoryCheck.expect((covered.map(\.frame.minY).min() ?? .infinity) <= visible.minY + 60
                                    && (covered.map(\.frame.maxY).max() ?? 0) >= visible.maxY - 60,
                                    "Rows must cover the viewport at step \(step)")
            seen.formUnion(covered.map(\.session.id))
        }
        try HistoryCheck.expect(seen.count == listed, "Scrolling must reach all \(listed) sessions, it showed \(seen.count)")
    }

    private static func checkFocusedRowStays(_ app: AnnotateApp, _ page: HistoryPage, _ scroll: NSScrollView) throws {
        scroll.contentView.scroll(to: .zero)
        guard let window = app.settings?.window, let row = page.rows.first,
              let copy = VoiceCheck.subviews(of: row).compactMap({ $0 as? TileButton }).first else { throw VoiceFailure(message: "No first row") }
        try HistoryCheck.expect(window.makeFirstResponder(copy), "The copy button must take the keyboard")
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 2_000))
        try HistoryCheck.expect(row.superview != nil && window.firstResponder === copy,
                                "Scrolling must not take the keyboard away from a focused row")
        window.makeFirstResponder(page.content)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 2_100))
        try HistoryCheck.expect(row.superview == nil, "A row without the keyboard must go once it is out of view")
        scroll.contentView.scroll(to: .zero)
    }

    private static func checkAccessibility(_ page: HistoryPage, _ list: HistoryList) throws {
        let children = list.accessibilityChildren() ?? []
        let labels = children.compactMap { ($0 as? any NSAccessibilityProtocol)?.accessibilityLabel() }
        let wanted = page.sessions.map(SessionRowView.label)
        try HistoryCheck.expect(labels.filter { wanted.contains($0) } == wanted, "Accessibility must list every session in order")
        guard let last = children.last as? NSAccessibilityElement else { throw VoiceFailure(message: "The last session has a row out of view") }
        try HistoryCheck.expect(last.accessibilityPerformPress() && page.detail?.session.id == page.sessions.last?.id,
                                "Pressing a session out of view must open it")
    }

    private static func checkRefresh(_ app: AnnotateApp, _ page: HistoryPage, _ store: SessionStore) async throws {
        let row = page.rows.first
        app.settings?.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        try HistoryCheck.expect(row != nil && page.rows.first === row, "Focusing the window must keep the rows when nothing changed")
        let started = Date(timeIntervalSinceNow: -30)
        try await store.save(try HistoryCheck.session(started: started, minutes: 0.1, shots: 1))
        try HistoryCheck.expect(page.sessions.count == listed + 1 && page.rows.first?.session.id == page.sessions[0].id,
                                "A saved session must appear at the top")
        try await HistoryUI.thumbnailsLoaded(app)
        let before = page.rows.first?.thumb.image
        try await store.save(try HistoryCheck.session(started: started, minutes: 0.2, shots: 3))
        try await HistoryUI.thumbnailsLoaded(app)
        let after = page.rows.first?.thumb.image
        try HistoryCheck.expect(page.sessions.count == listed + 1 && before != nil && after != nil
                                && before?.dataProvider?.data != after?.dataProvider?.data,
                                "Saving a session again must replace its thumbnail")
    }
}
