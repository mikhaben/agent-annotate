import AppKit
import QuartzCore

@MainActor
enum Motion {
    static let quick = 0.14
    static let standard = 0.2
    static let shade = 0.18
    static let slide = 0.16
    static let bar = 0.12
    static let curve = CAMediaTimingFunction(name: .easeOut)
    static var reduced: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func still<Value>(_ changes: () -> Value) -> Value {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        return changes()
    }

    static func animate(_ duration: Double, _ changes: () -> Void, done: (@MainActor @Sendable () -> Void)? = nil) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(curve)
        CATransaction.setDisableActions(duration == 0)
        if let done { CATransaction.setCompletionBlock { MainActor.assumeIsolated { done() } } }
        changes()
        CATransaction.commit()
    }

    static func fade(_ layer: CALayer, from: Float, to: Float, over duration: Double = standard,
                     timing: CAMediaTimingFunction = curve, done: (@MainActor @Sendable () -> Void)? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let done { CATransaction.setCompletionBlock { MainActor.assumeIsolated { done() } } }
        layer.opacity = to
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = duration
        fade.timingFunction = timing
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
        rise.timingFunction = curve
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
            context.timingFunction = curve
            panel.animator().alphaValue = alpha
        }, completionHandler: { MainActor.assumeIsolated { done?() } })
    }

    static func crossfade(_ view: NSView) {
        guard animates(view) else { return }
        let change = CATransition()
        change.type = .fade
        change.duration = bar
        view.layer?.add(change, forKey: "look")
    }

    static func dissolve(_ panel: NSPanel, over duration: Double = quick) {
        guard let content = panel.contentView else { return }
        panel.contentView = nil
        guard panel.isVisible, panel.alphaValue > 0 else { return }
        let leaving = OverlayPanel(frame: panel.frame)
        leaving.allowsKey = false
        leaving.ignoresMouseEvents = true
        leaving.level = panel.level
        leaving.alphaValue = panel.alphaValue
        leaving.contentView = content
        leaving.order(.below, relativeTo: panel.windowNumber)
        fade(leaving, to: 0, over: duration) { leaving.orderOut(nil) }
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
