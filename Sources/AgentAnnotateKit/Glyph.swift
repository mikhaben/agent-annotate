import AppKit

enum Glyph {
    case gear, mic, key, wand, command, link, video, display, plus, copy, check, cross, pencil, back, spinner
    case alert, up, down, trash, chevrons, arrow, rectangle, pin, eraser, undo, redo, captures, pause, play
    case laser, pointer, micOff, appWindow, scan, clipboardCheck, squareDashed, accessibility, rotate, folder, sparkles
    case clock, left, right, document, enter, palette

    private var shapes: String {
        switch self {
        case .gear:
            #"<path d="M9.671 4.136a2.34 2.34 0 0 1 4.659 0 2.34 2.34 0 0 0 3.319 1.915 2.34 2.34 0 0 1 2.33 4.033 2.34 2.34 0 0 0 0 3.831 2.34 2.34 0 0 1-2.33 4.033 2.34 2.34 0 0 0-3.319 1.915 2.34 2.34 0 0 1-4.659 0 2.34 2.34 0 0 0-3.32-1.915 2.34 2.34 0 0 1-2.33-4.033 2.34 2.34 0 0 0 0-3.831A2.34 2.34 0 0 1 6.35 6.051a2.34 2.34 0 0 0 3.319-1.915"/>"#
                + #"<circle cx="12" cy="12" r="3"/>"#
        case .mic:
            #"<path d="M12 19v3"/><path d="M19 10v2a7 7 0 0 1-14 0v-2"/>"#
                + #"<rect x="9" y="2" width="6" height="13" rx="3"/>"#
        case .key:
            #"<path d="m15.5 7.5 2.3 2.3a1 1 0 0 0 1.4 0l2.1-2.1a1 1 0 0 0 0-1.4L19 4"/><path d="m21 2-9.6 9.6"/>"#
                + #"<circle cx="7.5" cy="15.5" r="5.5"/>"#
        case .wand:
            #"<path d="m21.64 3.64-1.28-1.28a1.21 1.21 0 0 0-1.72 0L2.36 18.64a1.21 1.21 0 0 0 0 1.72l1.28 1.28a1.2 1.2 0 0 0 1.72 0L21.64 5.36a1.2 1.2 0 0 0 0-1.72"/>"#
                + #"<path d="m14 7 3 3"/><path d="M5 6v4"/><path d="M19 14v4"/><path d="M10 2v2"/><path d="M7 8H3"/>"#
                + #"<path d="M21 16h-4"/><path d="M11 3H9"/>"#
        case .command:
            #"<path d="M15 6v12a3 3 0 1 0 3-3H6a3 3 0 1 0 3 3V6a3 3 0 1 0-3 3h12a3 3 0 1 0-3-3"/>"#
        case .link:
            #"<path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/>"#
                + #"<path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/>"#
        case .video:
            #"<path d="m16 13 5.223 3.482a.5.5 0 0 0 .777-.416V7.87a.5.5 0 0 0-.752-.432L16 10.5"/>"#
                + #"<rect x="2" y="6" width="14" height="12" rx="2"/>"#
        case .display:
            #"<rect width="20" height="14" x="2" y="3" rx="2"/><line x1="8" x2="16" y1="21" y2="21"/>"#
                + #"<line x1="12" x2="12" y1="17" y2="21"/>"#
        case .plus:
            #"<path d="M5 12h14"/><path d="M12 5v14"/>"#
        case .copy:
            #"<rect width="14" height="14" x="8" y="8" rx="2" ry="2"/>"#
                + #"<path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/>"#
        case .check:
            #"<path d="M20 6 9 17l-5-5"/>"#
        case .cross:
            #"<path d="M18 6 6 18"/><path d="m6 6 12 12"/>"#
        case .pencil:
            #"<path d="M21.174 6.812a1 1 0 0 0-3.986-3.987L3.842 16.174a2 2 0 0 0-.5.83l-1.321 4.352a.5.5 0 0 0 .623.622l4.353-1.32a2 2 0 0 0 .83-.497z"/>"#
                + #"<path d="m15 5 4 4"/>"#
        case .back:
            #"<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/>"#
        case .spinner:
            #"<path d="M21 12a9 9 0 1 1-6.219-8.56"/>"#
        case .alert:
            #"<circle cx="12" cy="12" r="10"/><line x1="12" x2="12" y1="8" y2="12"/>"#
                + #"<line x1="12" x2="12.01" y1="16" y2="16"/>"#
        case .up:
            #"<path d="m18 15-6-6-6 6"/>"#
        case .down:
            #"<path d="m6 9 6 6 6-6"/>"#
        case .trash:
            #"<path d="M10 11v6"/><path d="M14 11v6"/><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"/>"#
                + #"<path d="M3 6h18"/><path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/>"#
        case .folder:
            #"<path d="m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2"/>"#
        case .sparkles:
            #"<path d="M11.017 2.814a1 1 0 0 1 1.966 0l1.051 5.558a2 2 0 0 0 1.594 1.594l5.558 1.051a1 1 0 0 1 0 1.966l-5.558 1.051a2 2 0 0 0-1.594 1.594l-1.051 5.558a1 1 0 0 1-1.966 0l-1.051-5.558a2 2 0 0 0-1.594-1.594l-5.558-1.051a1 1 0 0 1 0-1.966l5.558-1.051a2 2 0 0 0 1.594-1.594z"/>"#
                + #"<path d="M20 2v4"/><path d="M22 4h-4"/><circle cx="4" cy="20" r="2"/>"#
        case .chevrons:
            #"<path d="m7 15 5 5 5-5"/><path d="m7 9 5-5 5 5"/>"#
        case .arrow:
            #"<path d="M13 5h6v6"/><path d="M19 5 5 19"/>"#
        case .enter:
            #"<path d="m9 10-5 5 5 5"/><path d="M20 4v7a4 4 0 0 1-4 4H4"/>"#
        case .rectangle:
            #"<rect width="18" height="18" x="3" y="3" rx="2"/>"#
        case .pin:
            #"<path d="M20 10c0 4.993-5.539 10.193-7.399 11.799a1 1 0 0 1-1.202 0C9.539 20.193 4 14.993 4 10a8 8 0 0 1 16 0"/>"#
                + #"<circle cx="12" cy="10" r="3"/>"#
        case .eraser:
            #"<path d="M21 21H8a2 2 0 0 1-1.42-.587l-3.994-3.999a2 2 0 0 1 0-2.828l10-10a2 2 0 0 1 2.829 0l5.999 6a2 2 0 0 1 0 2.828L12.834 21"/>"#
                + #"<path d="m5.082 11.09 8.828 8.828"/>"#
        case .undo:
            #"<path d="M9 14 4 9l5-5"/><path d="M4 9h10.5a5.5 5.5 0 0 1 5.5 5.5a5.5 5.5 0 0 1-5.5 5.5H11"/>"#
        case .redo:
            #"<path d="m15 14 5-5-5-5"/><path d="M20 9H9.5A5.5 5.5 0 0 0 4 14.5A5.5 5.5 0 0 0 9.5 20H13"/>"#
        case .captures:
            #"<path d="m22 11-1.296-1.296a2.4 2.4 0 0 0-3.408 0L11 16"/>"#
                + #"<path d="M4 8a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2"/>"#
                + #"<circle cx="13" cy="7" r="1" fill="currentColor"/><rect x="8" y="2" width="14" height="14" rx="2"/>"#
        case .pause:
            #"<rect x="14" y="3" width="5" height="18" rx="1"/><rect x="5" y="3" width="5" height="18" rx="1"/>"#
        case .play:
            #"<path d="M5 5a2 2 0 0 1 3.008-1.728l11.997 6.998a2 2 0 0 1 .003 3.458l-12 7A2 2 0 0 1 5 19z"/>"#
        case .laser:
            #"<path d="M11.017 2.814a1 1 0 0 1 1.966 0l1.051 5.558a2 2 0 0 0 1.594 1.594l5.558 1.051a1 1 0 0 1 0 1.966l-5.558 1.051a2 2 0 0 0-1.594 1.594l-1.051 5.558a1 1 0 0 1-1.966 0l-1.051-5.558a2 2 0 0 0-1.594-1.594l-5.558-1.051a1 1 0 0 1 0-1.966l5.558-1.051a2 2 0 0 0 1.594-1.594z"/>"#
                + #"<path d="M20 2v4"/><path d="M22 4h-4"/><circle cx="4" cy="20" r="2"/>"#
        case .pointer:
            #"<path d="M4.037 4.688a.495.495 0 0 1 .651-.651l16 6.5a.5.5 0 0 1-.063.947l-6.124 1.58a2 2 0 0 0-1.438 1.435l-1.579 6.126a.5.5 0 0 1-.947.063z"/>"#
        case .micOff:
            #"<path d="M12 19v3"/><path d="M15 9.34V5a3 3 0 0 0-5.68-1.33"/>"#
                + #"<path d="M16.95 16.95A7 7 0 0 1 5 12v-2"/><path d="M18.89 13.23A7 7 0 0 0 19 12v-2"/>"#
                + #"<path d="m2 2 20 20"/><path d="M9 9v3a3 3 0 0 0 5.12 2.12"/>"#
        case .appWindow:
            #"<rect x="2" y="4" width="20" height="16" rx="2"/><path d="M10 4v4"/><path d="M2 8h20"/>"#
                + #"<path d="M6 4v4"/>"#
        case .scan:
            #"<path d="M3 7V5a2 2 0 0 1 2-2h2"/><path d="M17 3h2a2 2 0 0 1 2 2v2"/>"#
                + #"<path d="M21 17v2a2 2 0 0 1-2 2h-2"/><path d="M7 21H5a2 2 0 0 1-2-2v-2"/>"#
        case .clipboardCheck:
            #"<rect width="8" height="4" x="8" y="2" rx="1" ry="1"/>"#
                + #"<path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"/>"#
                + #"<path d="m9 14 2 2 4-4"/>"#
        case .palette:
            #"<path d="M12 22a1 1 0 0 1 0-20 10 9 0 0 1 10 9 5 5 0 0 1-5 5h-2.25a1.75 1.75 0 0 0-1.4 2.8l.3.4a1.75 1.75 0 0 1-1.4 2.8z"/>"#
                + #"<circle cx="13.5" cy="6.5" r=".5"/><circle cx="17.5" cy="10.5" r=".5"/>"#
                + #"<circle cx="6.5" cy="12.5" r=".5"/><circle cx="8.5" cy="7.5" r=".5"/>"#
        case .squareDashed:
            #"<path d="M5 3a2 2 0 0 0-2 2"/><path d="M19 3a2 2 0 0 1 2 2"/><path d="M21 19a2 2 0 0 1-2 2"/>"#
                + #"<path d="M5 21a2 2 0 0 1-2-2"/><path d="M9 3h1"/><path d="M9 21h1"/><path d="M14 3h1"/>"#
                + #"<path d="M14 21h1"/><path d="M3 9v1"/><path d="M21 9v1"/><path d="M3 14v1"/><path d="M21 14v1"/>"#
        case .accessibility:
            #"<circle cx="16" cy="4" r="1"/><path d="m18 19 1-7-6 1"/><path d="m5 8 3-3 5.5 3-2.36 3.5"/>"#
                + #"<path d="M4.24 14.5a5 5 0 0 0 6.88 6"/><path d="M13.76 17.5a5 5 0 0 0-6.88-6"/>"#
        case .clock:
            #"<path d="M12 6v6l4 2"/><circle cx="12" cy="12" r="10"/>"#
        case .left:
            #"<path d="m15 18-6-6 6-6"/>"#
        case .right:
            #"<path d="m9 18 6-6-6-6"/>"#
        case .document:
            #"<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z"/><path d="M14 2v4a2 2 0 0 0 2 2h4"/>"#
                + #"<path d="M10 9H8"/><path d="M16 13H8"/><path d="M16 17H8"/>"#
        case .rotate:
            #"<path d="M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/>"#
        }
    }

    @MainActor
    func image(_ color: NSColor, stroke: CGFloat = 2) -> NSImage {
        guard let rgb = color.usingColorSpace(.sRGB) else {
            preconditionFailure("Theme colors convert to sRGB")
        }
        let hex = String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                         Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" "#
            + #"stroke="\#(hex)" stroke-opacity="\#(rgb.alphaComponent)" stroke-width="\#(stroke)" stroke-linecap="round" "#
            + #"stroke-linejoin="round">\#(shapes.replacingOccurrences(of: "currentColor", with: hex))</svg>"#
        guard let image = NSImage(data: Data(svg.utf8)) else {
            preconditionFailure("AppKit reads the built-in SVG glyphs")
        }
        return image
    }

    private struct Look: Hashable {
        let glyph: Glyph
        let color: NSColor
        let stroke: CGFloat
    }

    @MainActor private static var parsed: [Look: NSImage] = [:]

    @MainActor
    private func parsedImage(_ color: NSColor, stroke: CGFloat) -> NSImage {
        let look = Look(glyph: self, color: color, stroke: stroke)
        if let ready = Self.parsed[look] { return ready }
        let made = image(color, stroke: stroke)
        Self.parsed[look] = made
        return made
    }

    @MainActor
    func draw(in rect: CGRect, color: NSColor, stroke: CGFloat = 2) {
        parsedImage(color, stroke: stroke).draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                                                 respectFlipped: true, hints: nil)
    }
}
