import AppKit

final class HistoryList: FlippedView {
    static let rowHeight: CGFloat = 80
    private static let width: CGFloat = 600
    private static let rowSpacing: CGFloat = 8
    private static let captionSpacing: CGFloat = 9
    private static let daySpacing: CGFloat = 22
    private static let overscan = rowHeight + rowSpacing

    private enum Entry {
        case day(NSView)
        case session(StoredSession, top: CGFloat)
    }

    private let makeRow: (StoredSession) -> SessionRowView
    private let open: (StoredSession) -> Void
    private var entries: [Entry] = []
    private var mounted: [Int: SessionRowView] = [:]
    var selected: String? {
        didSet { for row in mounted.values { mark(row) } }
    }

    init(_ sessions: [StoredSession], makeRow: @escaping (StoredSession) -> SessionRowView,
         open: @escaping (StoredSession) -> Void) {
        self.makeRow = makeRow
        self.open = open
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: 0))
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: place(sessions)).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    var rows: [SessionRowView] { mounted.sorted { $0.key < $1.key }.map(\.value) }

    private func place(_ sessions: [StoredSession]) -> CGFloat {
        var bottom: CGFloat = 0
        var previous: Date?
        for session in sessions {
            if previous.map({ Calendar.current.isDate($0, inSameDayAs: session.date) }) != true {
                let day = caption(HistoryPage.day(session.date))
                day.translatesAutoresizingMaskIntoConstraints = true
                day.frame = CGRect(x: 0, y: previous == nil ? 0 : bottom + Self.daySpacing,
                                   width: Self.width, height: day.fittingSize.height)
                addSubview(day)
                entries.append(.day(day))
                bottom = day.frame.maxY + Self.captionSpacing
            } else {
                bottom += Self.rowSpacing
            }
            entries.append(.session(session, top: bottom))
            bottom += Self.rowHeight
            previous = session.date
        }
        return bottom
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard window != nil, let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(mountVisibleRows),
                                               name: NSView.boundsDidChangeNotification, object: clip)
    }

    @objc func mountVisibleRows() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let seen = convert(clip.bounds, from: clip).insetBy(dx: 0, dy: -Self.overscan)
        for (index, entry) in entries.enumerated() {
            guard case let .session(session, top) = entry else { continue }
            let near = top < seen.maxY && top + Self.rowHeight > seen.minY
            if near, mounted[index] == nil {
                mount(session, at: index, top: top)
            } else if !near, let row = mounted[index], !holdsFocus(row) {
                row.removeFromSuperview()
                mounted[index] = nil
            }
        }
    }

    private func mount(_ session: StoredSession, at index: Int, top: CGFloat) {
        let row = makeRow(session)
        row.translatesAutoresizingMaskIntoConstraints = true
        row.frame = CGRect(x: 0, y: top, width: Self.width, height: Self.rowHeight)
        mark(row)
        mounted[index] = row
        addSubview(row)
    }

    private func mark(_ row: SessionRowView) {
        let chosen = row.session.id == selected
        if row.selected != chosen { row.selected = chosen }
    }

    private func holdsFocus(_ row: NSView) -> Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: row) == true
    }

    override func accessibilityChildren() -> [Any]? {
        entries.enumerated().map { index, entry in
            switch entry {
            case let .day(caption): caption
            case let .session(session, top):
                mounted[index] ?? DistantRow(session, top: top, in: self) { [weak self] in self?.open(session) }
            }
        }
    }

    private final class DistantRow: NSAccessibilityElement {
        private let press: @MainActor @Sendable () -> Void

        @MainActor
        init(_ session: StoredSession, top: CGFloat, in list: HistoryList, open: @escaping @MainActor @Sendable () -> Void) {
            press = open
            super.init()
            setAccessibilityRole(.button)
            setAccessibilityLabel(SessionRowView.label(session))
            setAccessibilityParent(list)
            let frame = CGRect(x: 0, y: top, width: HistoryList.width, height: HistoryList.rowHeight)
            setAccessibilityFrame(NSAccessibility.screenRect(fromView: list, rect: frame))
        }

        override func accessibilityPerformPress() -> Bool {
            let press = press
            MainActor.assumeIsolated { press() }
            return true
        }
    }
}
