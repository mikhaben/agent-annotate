import AppKit

enum SettingsSection: String, CaseIterable {
    case history, general, providers, transformations, shortcuts, links

    var title: String {
        switch self {
        case .history: "History"
        case .general: "General"
        case .providers: "Providers"
        case .transformations: "Transformations"
        case .shortcuts: "Shortcuts"
        case .links: "Links"
        }
    }

    var glyph: Glyph {
        switch self {
        case .history: .clock
        case .general: .gear
        case .providers: .key
        case .transformations: .wand
        case .shortcuts: .command
        case .links: .link
        }
    }
}

@MainActor
protocol SettingsPage: AnyObject {
    var view: NSView { get }
    func refresh()
    func leave()
}

extension SettingsPage {
    func leave() {}
}

final class NavItem: HoverControl {
    let section: SettingsSection
    var selected = false { didSet { needsDisplay = true; setAccessibilityValue(selected ? 1 : 0) } }

    init(_ section: SettingsSection, choose: @escaping (SettingsSection) -> Void) {
        self.section = section
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("nav " + section.title)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(section.title)
        onPress = { choose(section) }
        heightAnchor.constraint(equalToConstant: 42).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill() }

    override func draw(_ dirtyRect: NSRect) {
        if selected {
            bounds.fill(Theme.card, radius: 14, ring: Theme.selectionRing)
        } else if hovering {
            bounds.fill(Theme.navHover, radius: 14)
        }
        let tile = CGRect(x: 8, y: (bounds.height - 28) / 2, width: 28, height: 28)
        tile.fill(selected ? Theme.accent : Theme.tile, radius: Theme.controlRadius)
        section.glyph.draw(in: tile.insetBy(dx: 6, dy: 6), color: selected ? Theme.onAccent : Theme.inkSoft)
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(), .foregroundColor: Theme.ink]
        let size = section.title.size(withAttributes: attributes)
        section.title.draw(at: CGPoint(x: tile.maxX + 11, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

final class SettingsPanel: NSPanel {
    override var canBecomeMain: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if let command = EditCommand.all.first(where: { $0.modifiers == flags && $0.key == key }) {
            return firstResponder?.tryToPerform(command.action, with: nil) == true
        }
        guard flags == .command, key == "w" else { return false }
        performClose(nil)
        return true
    }
}

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let size = CGSize(width: 920, height: 650)
    static let sectionDefaultsKey = "settingsSection"

    let window: NSWindow
    let toast = Toast()
    private(set) var section: SettingsSection
    private(set) var page: (any SettingsPage)?
    private let navItems: [NavItem]
    private let document = FlippedView()
    private let scroll = NSScrollView()
    private unowned let app: AnnotateApp
    var closed: (() -> Void)?

    init(app: AnnotateApp) {
        self.app = app
        section = app.environment.defaults.string(forKey: Self.sectionDefaultsKey)
            .flatMap(SettingsSection.init(rawValue:)) ?? .general
        window = SettingsPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                               styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        var items: [NavItem] = []
        let choose: (SettingsSection) -> Void = { [weak app] section in app?.settings?.show(section) }
        for section in SettingsSection.allCases { items.append(NavItem(section, choose: choose)) }
        navItems = items
        super.init()
        window.title = "Annotate Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar(identifier: "settings")
        window.toolbarStyle = .unified
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.pane
        window.isReleasedWhenClosed = false
        WindowFront.prepare(window)
        window.setAccessibilitySubrole(.standardWindow)
        window.delegate = self
        window.contentView = makeContent()
        show(section)
    }

    private func makeContent() -> NSView {
        let content = Surface(fill: Theme.pane, radius: 0)
        let sidebar = Surface(fill: Theme.sidebar, radius: 0)
        let line = Surface(fill: Theme.sidebarLine, radius: 0)
        let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 28).isActive = true
        let identity = stack([icon, text("Annotate", weight: .semibold)], spacing: 11)
        let nav = column([identity, column(navItems, spacing: 3)], spacing: 18)
        identity.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 0)
        sidebar.addSubview(nav)
        sidebar.addSubview(line)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        toast.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sidebar)
        content.addSubview(scroll)
        content.addSubview(toast)
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: content.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 232),
            line.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            line.topAnchor.constraint(equalTo: sidebar.topAnchor),
            line.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            line.widthAnchor.constraint(equalToConstant: 1),
            nav.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            nav.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            nav.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 54),
            scroll.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor),
            toast.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -22),
        ])
        content.widthAnchor.constraint(equalToConstant: Self.size.width).isActive = true
        content.heightAnchor.constraint(equalToConstant: Self.size.height).isActive = true
        return content
    }

    func show(_ next: SettingsSection) {
        if page != nil, next == section { return }
        page?.leave()
        page?.view.removeFromSuperview()
        toast.dismiss()
        dismissDialog()
        section = next
        app.environment.defaults.set(next.rawValue, forKey: Self.sectionDefaultsKey)
        for item in navItems { item.selected = item.section == next }
        let page = app.makeSettingsPage(next)
        self.page = page
        let view = page.view
        view.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 44),
            view.widthAnchor.constraint(equalToConstant: 600),
            view.topAnchor.constraint(equalTo: document.topAnchor, constant: 36),
            view.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -48),
        ])
        page.refresh()
        document.scroll(.zero)
    }

    func refresh() { page?.refresh() }

    private(set) var dialog: InstructionDialog?

    func present(_ dialog: InstructionDialog) {
        dismissDialog()
        guard let content = window.contentView else { return }
        self.dialog = dialog
        pin(dialog, inside: content)
        window.makeFirstResponder(dialog.textView)
    }

    func dismissDialog() {
        dialog?.removeFromSuperview()
        dialog = nil
    }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }

    func windowDidResignKey(_ notification: Notification) { page?.leave() }

    func windowWillClose(_ notification: Notification) {
        page?.leave()
        toast.dismiss()
        closed?()
    }
}
