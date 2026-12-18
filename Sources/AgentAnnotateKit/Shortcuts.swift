import AppKit
import Carbon

struct KeyCombo: Codable, Hashable {
    var code: UInt16
    var key: String
    var command = false
    var shift = false
    var option = false
    var control = false

    static let names: [UInt16: String] = [
        36: "Return", 53: "Esc", 49: "Space", 48: "Tab", 51: "Delete", 117: "Del",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
        109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17",
        79: "F18", 80: "F19", 90: "F20",
    ]

    static let ansi: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J",
        39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 50: "`",
    ]

    static func code(_ event: NSEvent) -> UInt16 {
        event.keyCode == UInt16(kVK_ANSI_KeypadEnter) ? UInt16(kVK_Return) : event.keyCode
    }

    init(code: UInt16, key: String, command: Bool = false, shift: Bool = false, option: Bool = false,
         control: Bool = false) {
        self.code = code
        self.key = key
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    init?(event: NSEvent) {
        let code = Self.code(event)
        let key: String
        if let name = Self.names[code] {
            key = name
        } else {
            let typed = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? ""
            if typed.count == 1, let scalar = typed.unicodeScalars.first, scalar.isASCII,
               !CharacterSet.controlCharacters.contains(scalar) {
                key = typed.uppercased()
            } else if let name = Self.ansi[code] {
                key = name
            } else {
                return nil
            }
        }
        let flags = event.modifierFlags
        self.init(code: code, key: key, command: flags.contains(.command), shift: flags.contains(.shift),
                  option: flags.contains(.option), control: flags.contains(.control))
    }

    static func held(_ flags: NSEvent.ModifierFlags) -> [String] {
        (flags.contains(.control) ? ["⌃"] : []) + (flags.contains(.option) ? ["⌥"] : [])
            + (flags.contains(.shift) ? ["⇧"] : []) + (flags.contains(.command) ? ["⌘"] : [])
    }

    var tiles: [String] {
        (control ? ["⌃"] : []) + (option ? ["⌥"] : []) + (shift ? ["⇧"] : []) + (command ? ["⌘"] : []) + [key]
    }

    var label: String { tiles.joined() }

    var isFunctionKey: Bool { key.hasPrefix("F") && Int(key.dropFirst()) != nil }

    var worksEverywhere: Bool { command || control || option || isFunctionKey }

    var isBare: Bool { !command && !shift && !option && !control }

    func matches(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        guard flags.contains(.command) == command, flags.contains(.shift) == shift,
              flags.contains(.option) == option, flags.contains(.control) == control else { return false }
        if key.count == 1, key.first?.isLetter == true, let typed = event.charactersIgnoringModifiers?.uppercased(),
           typed.count == 1, typed.first?.isASCII == true, typed.first?.isLetter == true {
            return typed == key
        }
        return Self.code(event) == code
    }

    var carbonModifiers: UInt32 {
        UInt32((command ? cmdKey : 0) | (shift ? shiftKey : 0) | (option ? optionKey : 0) | (control ? controlKey : 0))
    }

    var menuKey: String {
        let special: [String: Int] = [
            "Return": 0x0D, "Esc": 0x1B, "Space": 0x20, "Tab": 0x09, "Delete": 0x08, "Del": NSDeleteFunctionKey,
            "←": NSLeftArrowFunctionKey, "→": NSRightArrowFunctionKey, "↓": NSDownArrowFunctionKey,
            "↑": NSUpArrowFunctionKey, "Home": NSHomeFunctionKey, "End": NSEndFunctionKey,
            "Page Up": NSPageUpFunctionKey, "Page Down": NSPageDownFunctionKey,
        ]
        var value = special[key]
        if isFunctionKey, let number = Int(key.dropFirst()) { value = NSF1FunctionKey + number - 1 }
        guard let value, let scalar = UnicodeScalar(value) else { return key.lowercased() }
        return String(Character(scalar))
    }

    var menuModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if command { flags.insert(.command) }
        if shift { flags.insert(.shift) }
        if option { flags.insert(.option) }
        if control { flags.insert(.control) }
        return flags
    }
}

enum Command: String, CaseIterable, Codable {
    case open, selectWindow, selectRegion, captureScreen, pointer, pen, arrow, rectangle, pin, laser, eraser, newScreenshot
    case undo, redo, copy, voice, pause, disarm

    static let toolbar: [Command] = [.pointer, .pen, .arrow, .rectangle, .pin, .laser, .eraser, .undo, .redo, .copy,
                                     .pause, .disarm, .newScreenshot, .voice]

    static let everywhere: [Command] = [.open, .selectWindow, .selectRegion, .captureScreen]

    static let groups: [(title: String, commands: [Command])] = [
        ("Capture", everywhere),
        ("Tools", [.pointer, .pen, .arrow, .rectangle, .pin, .laser, .eraser, .newScreenshot]),
        ("Edit", [.undo, .redo]),
        ("Session", [.copy, .voice, .pause, .disarm]),
    ]

    var name: String {
        switch self {
        case .open: "Open the picker"
        case .selectWindow: "Select a window"
        case .selectRegion: "Select a region"
        case .captureScreen: "Capture the screen"
        case .pointer: "Use the app"
        case .pen: "Pen"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .pin: "Pin"
        case .laser: "Laser"
        case .eraser: "Eraser"
        case .newScreenshot: "New screenshot"
        case .undo: "Undo"
        case .redo: "Redo"
        case .copy: "Start, then finish"
        case .voice: "Voice on or off"
        case .pause: "Pause or resume"
        case .disarm: "Cancel"
        }
    }

    var hint: String? { self == .pointer ? "Or hold Space" : nil }

    var glyph: Glyph {
        switch self {
        case .open: .captures
        case .selectWindow: .appWindow
        case .selectRegion: .scan
        case .captureScreen: .display
        case .pointer: .pointer
        case .pen: .pencil
        case .laser: .laser
        case .pause: .pause
        case .arrow: .arrow
        case .rectangle: .rectangle
        case .pin: .pin
        case .eraser: .eraser
        case .newScreenshot: .plus
        case .voice: .mic
        case .undo: .undo
        case .redo: .redo
        case .copy: .check
        case .disarm: .cross
        }
    }

    var tool: InkTool? {
        switch self {
        case .pen: .pen
        case .arrow: .arrow
        case .rectangle: .rectangle
        case .pin: .pin
        case .eraser: .eraser
        case .laser: .laser
        default: nil
        }
    }

    var everywhere: Bool { Self.everywhere.contains(self) }

    var standard: KeyCombo? {
        switch self {
        case .selectWindow, .selectRegion, .captureScreen: nil
        case .open: KeyCombo(code: UInt16(kVK_ANSI_A), key: "A", command: true, shift: true)
        case .pointer: KeyCombo(code: UInt16(kVK_ANSI_V), key: "V")
        case .pen: KeyCombo(code: UInt16(kVK_ANSI_P), key: "P")
        case .laser: KeyCombo(code: UInt16(kVK_ANSI_L), key: "L")
        case .pause: KeyCombo(code: UInt16(kVK_ANSI_P), key: "P", command: true, shift: true)
        case .arrow: KeyCombo(code: UInt16(kVK_ANSI_A), key: "A")
        case .rectangle: KeyCombo(code: UInt16(kVK_ANSI_B), key: "B")
        case .pin: KeyCombo(code: UInt16(kVK_ANSI_N), key: "N")
        case .eraser: KeyCombo(code: UInt16(kVK_ANSI_E), key: "E")
        case .newScreenshot: KeyCombo(code: UInt16(kVK_ANSI_S), key: "S")
        case .voice: KeyCombo(code: UInt16(kVK_ANSI_M), key: "M")
        case .undo: KeyCombo(code: UInt16(kVK_ANSI_Z), key: "Z", command: true)
        case .redo: KeyCombo(code: UInt16(kVK_ANSI_Z), key: "Z", command: true, shift: true)
        case .copy: KeyCombo(code: UInt16(kVK_Return), key: "Return")
        case .disarm: KeyCombo(code: UInt16(kVK_Escape), key: "Esc")
        }
    }
}

struct Shortcuts {
    static let defaultsKey = "shortcuts"
    static let reserved: Set<String> = ["⌘Q", "⌘H", "⌥⌘H", "⌘M", "⌘,", "⌘X", "⌘C", "⌘V", "⌘A"]

    var custom: [Command: KeyCombo?] = [:]

    init(custom: [Command: KeyCombo?] = [:]) { self.custom = custom }

    init(defaults: UserDefaults) {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        for (name, value) in stored {
            guard let command = Command(rawValue: name) else { continue }
            if value is NSNull {
                custom[command] = .some(nil)
            } else if let object = value as? [String: Any], let row = try? JSONSerialization.data(withJSONObject: object),
                      let combo = try? JSONDecoder().decode(KeyCombo.self, from: row) {
                custom[command] = combo
            }
        }
    }

    func save(to defaults: UserDefaults) {
        let stored = Dictionary(uniqueKeysWithValues: custom.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    func combo(_ command: Command) -> KeyCombo? {
        if let override = custom[command] { return override }
        let taken = custom.contains { $0.key != command && $0.value == command.standard }
        return taken ? nil : command.standard
    }

    func isChanged(_ command: Command) -> Bool { custom[command] != nil }

    var isCustomized: Bool { !custom.isEmpty }

    mutating func set(_ combo: KeyCombo?, for command: Command) {
        if combo == command.standard { custom[command] = nil } else { custom[command] = .some(combo) }
    }

    func owner(of combo: KeyCombo, except command: Command) -> Command? {
        Command.allCases.first { $0 != command && self.combo($0) == combo }
    }

    func command(for event: NSEvent) -> Command? {
        Command.toolbar.first { combo($0)?.matches(event) == true }
    }
}

@MainActor
protocol HotKeys: AnyObject {
    func register(_ combo: KeyCombo, for command: Command, pressed: @escaping () -> Void) -> Bool
    func unregister()
}

@MainActor
final class CarbonHotKeys: HotKeys {
    private static let signature: OSType = 0x414E4E54
    private var handler: EventHandlerRef?
    private var hotKeys: [UInt32: (reference: EventHotKeyRef, pressed: () -> Void)] = [:]

    func register(_ combo: KeyCombo, for command: Command, pressed: @escaping () -> Void) -> Bool {
        guard let position = Command.everywhere.firstIndex(of: command), listen() else { return false }
        let id = UInt32(position + 1)
        if let previous = hotKeys.removeValue(forKey: id) { UnregisterEventHotKey(previous.reference) }
        var reference: EventHotKeyRef?
        guard RegisterEventHotKey(UInt32(combo.code), combo.carbonModifiers, EventHotKeyID(signature: Self.signature, id: id),
                                  GetApplicationEventTarget(), 0, &reference) == noErr, let reference else { return false }
        hotKeys[id] = (reference, pressed)
        return true
    }

    private func listen() -> Bool {
        guard handler == nil else { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            var hotKey = EventHotKeyID()
            guard let data, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            let id = hotKey.id
            MainActor.assumeIsolated {
                Unmanaged<CarbonHotKeys>.fromOpaque(data).takeUnretainedValue().hotKeys[id]?.pressed()
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }

    func unregister() {
        for hotKey in hotKeys.values { UnregisterEventHotKey(hotKey.reference) }
        hotKeys = [:]
    }
}
