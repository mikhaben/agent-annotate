@testable import AgentAnnotateKit
import AppKit

extension AnnotateApp {
    static func exportSelection(_ directory: String) throws {
        let display = DisplayArea(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), name: "Built-in Display", topInset: 24)
        let notes = WindowChoice(id: 1, owner: 1, frame: CGRect(x: 90, y: 300, width: 640, height: 440), app: "Notes")
        let mail = WindowChoice(id: 2, owner: 2, frame: CGRect(x: 620, y: 190, width: 980, height: 560), app: "Mail")
        let region = CGRect(x: 420, y: 330, width: 560, height: 320)
        let last = Pick(target: .display(1, region: region), frame: region, mode: .region, label: "Region")
        let scenes: [(String, PickMode, CGPoint, Pick?, [CGPoint])] = [
            ("window", .window, CGPoint(x: 300, y: 500), nil, []),
            ("window-edge", .window, CGPoint(x: 1300, y: 500), nil, []),
            ("window-last-used", .window, CGPoint(x: 1300, y: 100), notes.pick, []),
            ("region", .region, CGPoint(x: 300, y: 500), nil, []),
            ("region-last-used", .region, CGPoint(x: 300, y: 500), last, []),
            ("region-drag", .region, CGPoint(x: 300, y: 700), nil, [CGPoint(x: 300, y: 700), CGPoint(x: 940, y: 300)]),
            ("region-drag-corner", .region, CGPoint(x: 900, y: 500), nil, [CGPoint(x: 900, y: 500), CGPoint(x: 1438, y: 3)]),
            ("screen", .screen, CGPoint(x: 300, y: 500), nil, []),
            ("started-window", .window, CGPoint(x: 300, y: 500), nil, []),
            ("started", .region, CGPoint(x: 300, y: 700), nil, [CGPoint(x: 300, y: 700), CGPoint(x: 940, y: 300)]),
        ]
        for (name, mode, pointer, last, drag) in scenes {
            let overlay = SelectionOverlay(mode: mode, displays: [display], windows: [notes, mail], pointer: pointer, dims: true,
                                           present: { _, _ in }, setCursor: { _ in })
            overlay.open(last: last)
            if let first = drag.first, let end = drag.last {
                overlay.press(at: first)
                overlay.move(to: end, square: false)
            }
            var bar: NSView?
            if drag.isEmpty {
                let picker = PickerDock(select: { _ in }, setVideo: { _ in }, toggleVoice: {}, cancel: {})
                picker.update(mode: mode, recordsVideo: false, recordsVoice: true, voiceAvailable: true, notice: nil)
                bar = picker.view
            }
            var view = overlay.panes[0].view
            if name.hasPrefix("started") {
                let frame = overlay.drag?.rect ?? overlay.lit?.frame ?? .zero
                bar = nil
                let dim = DimPanel(taking: overlay.handOver(), corner: mode == .window ? notes.pick.target.corner : 0) { _, _ in }
                dim.show(around: frame, look: .armed, dims: true)
                view = dim.panes[0].view
            }
            try compose(view, bar: bar, windows: [mail, notes], to: directory + "/overlay-\(name).png")
        }
    }

    private static func compose(_ view: SpotlightView, bar: NSView?, windows: [WindowChoice], to path: String) throws {
        let size = view.bounds.size
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw VoiceFailure(message: "Could not make an overlay bitmap")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSGradient(starting: Theme.srgb(0x5C8A86), ending: Theme.srgb(0xB58D63))?.draw(in: view.bounds, angle: 60)
        Theme.srgb(0xFFFFFF, 0.5).setFill()
        CGRect(x: 0, y: size.height - 24, width: size.width, height: 24).fill()
        for window in windows {
            window.frame.fill(Theme.srgb(window.app == "Notes" ? 0xFFFEFA : 0xE4E8EF), radius: 12)
            for (index, color) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
                CGRect(x: window.frame.minX + 14 + CGFloat(index) * 20, y: window.frame.maxY - 26, width: 12, height: 12)
                    .fill(Theme.srgb(UInt32(color)), radius: 6)
            }
            (window.app as NSString).draw(at: CGPoint(x: window.frame.minX + 40, y: window.frame.maxY - 80), withAttributes: [
                .font: NSFont.systemFont(ofSize: 28, weight: .bold), .foregroundColor: Theme.srgb(0x2A2A2E),
            ])
        }
        view.layer?.render(in: context.cgContext)
        if let bar {
            let fit = bar.fittingSize
            bar.frame = CGRect(origin: .zero, size: fit)
            bar.layoutSubtreeIfNeeded()
            guard let picture = bar.bitmapImageRepForCachingDisplay(in: bar.bounds) else {
                throw VoiceFailure(message: "Could not draw the bar")
            }
            bar.cacheDisplay(in: bar.bounds, to: picture)
            picture.draw(in: CGRect(x: ((size.width - fit.width) / 2).rounded(), y: 26, width: fit.width, height: fit.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw VoiceFailure(message: "Could not write the overlay picture")
        }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
