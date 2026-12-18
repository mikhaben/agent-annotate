import AppKit

enum Theme {
    static let accent = srgb(0x3EF0B1)
    static let accentHover = srgb(0x5AF4BF)
    static let onAccent = srgb(0x04130D)
    static let glow = srgb(0x3EF0B1, 0.3)

    static let ink = srgb(0xF4F4F1)
    static let inkSoft = srgb(0xA4A4AA)
    static let inkFaint = srgb(0x6E6E75)

    static let pane = srgb(0x0A0A0B)
    static let sidebar = srgb(0x0F0F11)
    static let card = srgb(0x17171A)
    static let tile = srgb(0x232327)
    static let tileHover = srgb(0x2C2C31)
    static let field = srgb(0x0A0A0B)
    static let popover = srgb(0x1C1C20)
    static let scrim = srgb(0x000000, 0.62)
    static let dockBackground = srgb(0x17171A, 0.82)

    static let navHover = srgb(0xFFFFFF, 0.04)
    static let cardRing = srgb(0xFFFFFF, 0.05)
    static let sidebarLine = srgb(0xFFFFFF, 0.06)
    static let selectionRing = srgb(0xFFFFFF, 0.08)
    static let popoverRing = srgb(0xFFFFFF, 0.1)

    static let attention = srgb(0xFF6B4A)
    static let attentionInk = srgb(0xFF8E75)
    static let recording = srgb(0xFF5F57)
    static let attentionFill = srgb(0xFF6B4A, 0.12)

    static let controlRadius: CGFloat = 10
    static let tileRadius: CGFloat = 14
    static let popoverRadius: CGFloat = 16
    static let cardRadius: CGFloat = 20
    static let dialogRadius: CGFloat = 24

    static let textSize: CGFloat = 14.5
    static let controlHeight: CGFloat = 34

    static func font(_ size: CGFloat = textSize, _ weight: NSFont.Weight = .medium) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func srgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension NSColor {
    func faded(_ opacity: CGFloat) -> NSColor { withAlphaComponent(alphaComponent * opacity) }
}

extension NSRect {
    @MainActor
    func fill(_ color: NSColor, radius: CGFloat, ring: NSColor? = nil, ringWidth: CGFloat = 1) {
        color.setFill()
        NSBezierPath(roundedRect: self, xRadius: radius, yRadius: radius).fill()
        guard let ring else { return }
        let path = NSBezierPath(roundedRect: insetBy(dx: ringWidth / 2, dy: ringWidth / 2),
                                xRadius: radius - ringWidth / 2, yRadius: radius - ringWidth / 2)
        path.lineWidth = ringWidth
        ring.setStroke()
        path.stroke()
    }
}
