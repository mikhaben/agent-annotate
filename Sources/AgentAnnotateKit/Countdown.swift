import AppKit

@MainActor
final class Countdown {
    static let undo = Duration.seconds(5)

    private(set) var remaining: Int
    private(set) var held = false
    var changed: (() -> Void)?
    private let tick: Duration
    private let finished: () -> Void
    private var task: Task<Void, Never>?
    private var over = false

    init(_ window: Duration = Countdown.undo, finished: @escaping () -> Void) {
        let seconds = window / .seconds(1)
        remaining = max(1, Int(seconds.rounded(.up)))
        tick = window / remaining
        self.finished = finished
        run()
    }

    isolated deinit { task?.cancel() }

    private func run() {
        let tick = tick
        task = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: tick) } catch { return }
                guard let self, !Task.isCancelled else { return }
                if count() { return }
            }
        }
    }

    private func count() -> Bool {
        remaining -= 1
        guard remaining == 0 else {
            changed?()
            return false
        }
        over = true
        task = nil
        changed?()
        finished()
        return true
    }

    func hold(_ next: Bool) {
        guard next != held, !over else { return }
        held = next
        task?.cancel()
        task = nil
        if !next { run() }
    }

    func stop() {
        over = true
        task?.cancel()
        task = nil
        changed = nil
    }
}

final class CountdownLabel: NSTextField {
    private var countdown: Countdown?
    var ended: (() -> Void)?

    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        cell?.wraps = false
        font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        textColor = Theme.inkSoft
        alignment = .center
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(greaterThanOrEqualToConstant: 14).isActive = true
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
        setAccessibilityElement(false)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func follow(_ next: Countdown?) {
        if countdown !== next { release() }
        countdown = next
        isHidden = next == nil
        next?.changed = { [weak self] in self?.refresh() }
        refresh()
    }

    func release() {
        countdown?.changed = nil
        countdown?.hold(false)
        countdown = nil
    }

    private func refresh() {
        guard let countdown else { return }
        guard countdown.remaining > 0 else {
            ended?()
            return
        }
        stringValue = String(countdown.remaining)
    }

    func hold(_ on: Bool) { countdown?.hold(on) }

    var shown: String? { isHidden ? nil : stringValue }
}

final class HoverWatch: NSResponder {
    private let hovered: (Bool) -> Void

    init(_ view: NSView, hovered: @escaping (Bool) -> Void) {
        self.hovered = hovered
        super.init()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                            owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { hovered(true) }
    override func mouseExited(with event: NSEvent) { hovered(false) }
}
