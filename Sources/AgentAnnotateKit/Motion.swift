import AppKit
import QuartzCore

@MainActor
enum Motion {
    static let quick = 0.14
    static let standard = 0.2
    static var reduced: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func still<Value>(_ changes: () -> Value) -> Value {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        return changes()
    }

    static func fade(_ layer: CALayer, from: Float, to: Float, over duration: Double = standard,
                     timing: CAMediaTimingFunctionName = .easeOut, done: (@MainActor @Sendable () -> Void)? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let done { CATransaction.setCompletionBlock { MainActor.assumeIsolated { done() } } }
        layer.opacity = to
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: timing)
        layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    static func animates(_ view: NSView) -> Bool { view.window?.isVisible == true }

    static func fade(_ view: NSView, to alpha: CGFloat, over duration: Double = quick,
                     done: (@MainActor @Sendable () -> Void)? = nil) {
        view.wantsLayer = true
        guard animates(view), let layer = view.layer else {
            view.alphaValue = alpha
            done?()
            return
        }
        let from = layer.animation(forKey: "fade") == nil ? Float(view.alphaValue) : layer.presentation()?.opacity ?? 1
        view.alphaValue = alpha
        fade(layer, from: from, to: Float(alpha), over: duration, done: done)
    }

    static func rise(_ view: NSView, by distance: CGFloat = 6) {
        guard animates(view), !reduced(), let layer = view.layer else { return }
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = -distance
        rise.toValue = 0
        rise.duration = standard
        rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(rise, forKey: "rise")
    }

    static func appear(_ view: NSView) {
        guard animates(view) else { return }
        view.alphaValue = 0
        fade(view, to: 1)
    }

    static func fade(_ panel: NSPanel, to alpha: CGFloat, over duration: Double = quick,
                     done: (@MainActor @Sendable () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = alpha
        }, completionHandler: { MainActor.assumeIsolated { done?() } })
    }

    static func dissolve(_ panel: NSPanel) {
        guard panel.isVisible, let content = panel.contentView,
              let picture = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: picture)
        let ghost = OverlayPanel(frame: panel.frame)
        ghost.allowsKey = false
        ghost.ignoresMouseEvents = true
        ghost.level = panel.level
        let view = NSView()
        view.wantsLayer = true
        view.layer?.contents = picture.cgImage
        ghost.contentView = view
        ghost.order(.below, relativeTo: panel.windowNumber)
        fade(ghost, to: 0) { ghost.orderOut(nil) }
    }
}

@MainActor
final class Fader {
    private let view: NSView
    private(set) var shown = false
    private var turn = 0
    var left: (() -> Void)?

    init(_ view: NSView) {
        self.view = view
        view.wantsLayer = true
        view.isHidden = true
    }

    func set(_ next: Bool) {
        guard next != shown else { return }
        shown = next
        turn += 1
        if next {
            if view.isHidden {
                view.isHidden = false
                view.alphaValue = Motion.animates(view) ? 0 : 1
                Motion.rise(view)
            }
            Motion.fade(view, to: 1)
            return
        }
        let turn = turn
        Motion.fade(view, to: 0) { [weak self] in
            guard let self, self.turn == turn else { return }
            view.isHidden = true
            left?()
        }
    }
}
