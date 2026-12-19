import AppKit

struct EditCommand {
    let title: String
    let action: Selector
    let key: String
    var modifiers: NSEvent.ModifierFlags = .command

    static var all: [EditCommand] {
        [EditCommand(title: "Undo", action: Selector(("undo:")), key: "z"),
         EditCommand(title: "Redo", action: Selector(("redo:")), key: "z", modifiers: [.command, .shift]),
         EditCommand(title: "Cut", action: #selector(NSText.cut), key: "x"),
         EditCommand(title: "Copy", action: #selector(NSText.copy(_:)), key: "c"),
         EditCommand(title: "Paste", action: #selector(NSText.paste), key: "v"),
         EditCommand(title: "Select All", action: #selector(NSResponder.selectAll), key: "a")]
    }
}

struct MenuBarScreen {
    let frame: CGRect
    let barHeight: CGFloat

    static let menuClearance: CGFloat = 8

    @MainActor static var available: [MenuBarScreen] {
        NSScreen.screens.map { screen in
            let bar = max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top)
            return MenuBarScreen(frame: screen.frame, barHeight: bar > 0 ? bar : NSStatusBar.system.thickness)
        }
    }

    func reaches(_ point: CGPoint) -> Bool {
        (frame.minX...frame.maxX).contains(point.x) && (frame.minY...frame.maxY).contains(point.y)
    }

    static func menuOrigin(pointer: CGPoint, inButton offset: CGPoint?, button: CGSize, menuWidth: CGFloat,
                           screens: [MenuBarScreen]) -> CGPoint? {
        guard let screen = screens.first(where: { $0.reaches(pointer) }) else { return nil }
        let plausible = offset.flatMap { CGRect(origin: .zero, size: button).contains($0) ? $0.x : nil }
        let left = pointer.x - (plausible ?? button.width / 2)
        let x = min(max(left, screen.frame.minX), max(screen.frame.minX, screen.frame.maxX - menuWidth))
        return CGPoint(x: x, y: screen.frame.maxY - screen.barHeight - menuClearance)
    }
}

extension AnnotateApp {
    func installStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarIcon.image()
        item.button?.target = self
        item.button?.action = #selector(statusItemPressed)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        statusMenu = makeStatusMenu()
        statusItem = item
        applyShortcuts()
    }

    @objc func statusItemPressed() {
        guard let button = statusItem?.button, let menu = statusMenu else { return }
        openStatusMenu(menu, from: button, event: NSApp.currentEvent, pointer: NSEvent.mouseLocation,
                       screens: MenuBarScreen.available, popUp: { menu.popUp(positioning: nil, at: $0, in: nil) }) { [weak self] in
            guard let item = self?.statusItem else { return }
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        }
    }

    func openStatusMenu(_ menu: NSMenu, from button: NSButton, event: NSEvent?, pointer: CGPoint, screens: [MenuBarScreen],
                        popUp: (CGPoint) -> Void, press: () -> Void) {
        let clicked = event.map { [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp].contains($0.type) } ?? false
        guard clicked, let event else { return press() }
        let offset = event.window != nil && event.window === button.window
            ? button.convert(event.locationInWindow, from: nil) : nil
        guard let origin = MenuBarScreen.menuOrigin(pointer: pointer, inButton: offset, button: button.bounds.size,
                                                    menuWidth: menu.size.width, screens: screens) else { return press() }
        button.highlight(true)
        popUp(origin)
        button.highlight(false)
    }

    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
            return item
        }
        captureItems = [.open: add("Annotate…", #selector(openPicker as () -> Void)),
                        .selectWindow: add(Command.selectWindow.name, #selector(selectWindow)),
                        .selectRegion: add(Command.selectRegion.name, #selector(selectRegion)),
                        .captureScreen: add(Command.captureScreen.name, #selector(captureScreen))]
        menu.addItem(.separator())
        _ = add("History…", #selector(openHistory))
        _ = add("Settings…", #selector(openSettings), key: ",")
        menu.addItem(.separator())
        _ = add("Quit Annotate", #selector(quit), key: "q")
        return menu
    }

    func run(_ command: Command) {
        switch command {
        case .open: openPicker()
        case .selectWindow: selectWindow()
        case .selectRegion: selectRegion()
        case .captureScreen: captureScreen()
        default: break
        }
    }
}
