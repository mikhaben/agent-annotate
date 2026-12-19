import AppKit

enum ModelChoice {
    static func value(_ provider: Provider, _ model: String) -> String { "\(provider.rawValue)|\(model)" }

    static func parse(_ value: String) -> (provider: Provider, model: String)? {
        let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let provider = Provider(rawValue: parts[0]) else { return nil }
        return (provider, parts[1])
    }

    static func groups(_ providers: [Provider]) -> [DropdownGroup] {
        providers.map { provider in
            DropdownGroup(title: provider.name, options: provider.textModels.map {
                DropdownOption(value: value(provider, $0.id), label: $0.name)
            })
        }
    }
}

final class ChainView: NSView {
    static let line = Theme.srgb(0x2C2C31)

    override func draw(_ dirtyRect: NSRect) {
        CGRect(x: 21, y: 22, width: 2, height: max(0, bounds.height - 44)).fill(Self.line, radius: 0)
    }
}

@MainActor
func chainEnd(_ glyph: Glyph, _ title: String) -> NSView {
    let node = Surface(fill: Theme.pane, radius: 22, ring: ChainView.line)
    node.ringWidth = 2
    let icon = GlyphView(glyph, color: Theme.ink)
    node.addSubview(icon)
    NSLayoutConstraint.activate([
        node.widthAnchor.constraint(equalToConstant: 44),
        node.heightAnchor.constraint(equalToConstant: 44),
        icon.centerXAnchor.constraint(equalTo: node.centerXAnchor),
        icon.centerYAnchor.constraint(equalTo: node.centerYAnchor),
    ])
    return stack([node, text(title, weight: .semibold, color: Theme.inkFaint)], spacing: 12)
}

final class InstructionButton: HoverControl {
    var instruction = "" { didSet { needsDisplay = true; setAccessibilityValue(instruction) } }

    init(_ label: String) {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(label)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        heightAnchor.constraint(equalToConstant: Theme.controlHeight).isActive = true
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        if hovering { bounds.fill(Theme.tile, radius: Theme.controlRadius) }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Theme.font(Theme.textSize, .semibold), .foregroundColor: Theme.ink, .paragraphStyle: style,
        ]
        let pencil: CGFloat = hovering ? 14 + 8 : 0
        let height = instruction.size(withAttributes: attributes).height
        instruction.draw(in: CGRect(x: 10, y: (bounds.height - height) / 2, width: bounds.width - 20 - pencil,
                                    height: height), withAttributes: attributes)
        if hovering {
            Glyph.pencil.draw(in: CGRect(x: bounds.maxX - 10 - 14, y: (bounds.height - 14) / 2, width: 14, height: 14),
                              color: Theme.ink.faded(0.6))
        }
    }
}

final class TransformationRow: NSView {
    let number = text("", size: 13, weight: .heavy, color: Theme.onAccent)
    let card = Surface(fill: Theme.card, radius: Theme.cardRadius, ring: Theme.cardRing)
    let instruction: InstructionButton
    let model: Dropdown
    let up: TileButton
    let down: TileButton
    let delete: TileButton
    private let actions: NSStackView
    private(set) var broken = false

    init(index: Int, page: TransformationsPage) {
        instruction = InstructionButton("Edit transformation \(index + 1)")
        model = Dropdown("Model for transformation \(index + 1)", width: 170)
        up = TileButton("Run earlier", glyph: .up, style: .icon) { [weak page] in page?.move(index, by: -1) }
        down = TileButton("Run later", glyph: .down, style: .icon) { [weak page] in page?.move(index, by: 1) }
        delete = TileButton("Delete transformation \(index + 1)", glyph: .trash, style: .danger) { [weak page] in
            page?.delete(index)
        }
        actions = stack([up, down, delete], spacing: 2)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("transformation \(index + 1)")
        instruction.onPress = { [weak page] in page?.edit(index) }
        model.picked = { [weak page] value in page?.choose(value, at: index) }
        actions.alphaValue = 0.6
        let badge = Surface(fill: Theme.accent, radius: 15)
        badge.addSubview(number)
        number.translatesAutoresizingMaskIntoConstraints = false
        number.alignment = .center
        number.stringValue = "\(index + 1)"
        let slot = NSView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        slot.addSubview(badge)
        pin(stack([instruction, model, actions], spacing: 8), inside: card,
            insets: NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8))
        addSubview(slot)
        addSubview(card)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 30),
            badge.heightAnchor.constraint(equalToConstant: 30),
            badge.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
            number.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            number.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            slot.leadingAnchor.constraint(equalTo: leadingAnchor),
            slot.widthAnchor.constraint(equalToConstant: 44),
            slot.topAnchor.constraint(equalTo: topAnchor),
            slot.bottomAnchor.constraint(equalTo: bottomAnchor),
            card.leadingAnchor.constraint(equalTo: slot.trailingAnchor, constant: 10),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func update(_ item: Transformation, groups: [DropdownGroup], problem: String?, first: Bool, last: Bool) {
        let runnable = problem == nil
        instruction.instruction = NoteTransformer.oneLine(item.instruction)
        model.groups = groups
        model.placeholder = problem ?? ""
        model.selection = runnable ? item.provider.map { ModelChoice.value($0, item.model) } : nil
        broken = !runnable
        card.ring = runnable ? Theme.cardRing : Theme.attention
        card.ringWidth = runnable ? 1 : 2
        up.isEnabled = !first
        down.isEnabled = !last
        setAccessibilityLabel(problem.map { "Transformation \(item.providerName): \($0)" })
    }

    override func updateTrackingAreas() {
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                       owner: self))
        super.updateTrackingAreas()
        if !Pointer.isOver(self) { actions.alphaValue = 0.6 }
    }

    override func mouseEntered(with event: NSEvent) { actions.alphaValue = 1 }
    override func mouseExited(with event: NSEvent) { actions.alphaValue = 0.6 }
}

@MainActor
final class TransformationsPage: SettingsPage {
    let view: NSView
    let add: TileButton
    private(set) var rows: [TransformationRow] = []
    private let needsKey: SettingsRow
    private let unreadable: SettingsRow
    private let chain = ChainView()
    private let list = column([], spacing: 10)
    private unowned let app: AnnotateApp

    init(app: AnnotateApp) {
        self.app = app
        needsKey = SettingsRow(glyph: .key, title: "Transformations need a provider key.", trailing: [
            TileButton("Open Providers", style: .primary) { [weak app] in app?.settings?.show(.providers) },
        ])
        unreadable = SettingsRow(glyph: .alert, title: AnnotateApp.unreadableTransformations, trailing: [
            TileButton("Delete all", style: .remove) { [weak app] in app?.deleteAllTransformations() },
        ])
        let add = TileButton("Add transformation", glyph: .plus) {}
        self.add = add
        let addRow = NSView()
        addRow.translatesAutoresizingMaskIntoConstraints = false
        add.translatesAutoresizingMaskIntoConstraints = false
        addRow.addSubview(add)
        NSLayoutConstraint.activate([
            add.leadingAnchor.constraint(equalTo: addRow.leadingAnchor, constant: 54),
            add.topAnchor.constraint(equalTo: addRow.topAnchor),
            add.bottomAnchor.constraint(equalTo: addRow.bottomAnchor),
        ])
        chain.translatesAutoresizingMaskIntoConstraints = false
        pin(column([chainEnd(.mic, "Spoken notes"), list, addRow, chainEnd(.copy, "Copy")], spacing: 10), inside: chain)
        view = page("Transformations", [unreadable, needsKey, chain])
        add.onPress = { [weak self] in self?.edit(nil) }
    }

    func refresh() {
        let items = app.transformations
        let providers = app.textProviders
        let blocked = app.transformationsUnreadable
        unreadable.isHidden = !blocked
        needsKey.isHidden = blocked || !providers.isEmpty
        chain.isHidden = blocked || (providers.isEmpty && items.isEmpty)
        add.isEnabled = !providers.isEmpty
        list.isHidden = items.isEmpty
        while rows.count > items.count { list.removeView(rows.removeLast()) }
        while rows.count < items.count {
            let row = TransformationRow(index: rows.count, page: self)
            rows.append(row)
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        let groups = ModelChoice.groups(providers)
        for (index, item) in items.enumerated() {
            rows[index].update(item, groups: groups, problem: app.transformProblem(item), first: index == 0,
                               last: index == items.count - 1)
        }
    }

    func edit(_ index: Int?) {
        let items = app.transformations
        let providers = app.textProviders
        let item: Transformation
        if let index, items.indices.contains(index) {
            item = items[index]
        } else {
            guard let provider = providers.contains(.openai) ? .openai : providers.first,
                  let model = provider == .openai ? "gpt-6-luna" : provider.textModels.first?.id else { return }
            item = Transformation(instruction: "", provider: provider, model: model)
        }
        let dialog = InstructionDialog(title: index == nil ? "Add transformation" : "Edit transformation", item: item,
                                       groups: ModelChoice.groups(providers), problem: app.transformProblem(item))
        dialog.saved = { [weak self] saved in
            guard let self else { return }
            var items = app.transformations
            if let index, items.indices.contains(index) { items[index] = saved } else { items.append(saved) }
            app.settings?.dismissDialog()
            app.setTransformations(items)
        }
        dialog.cancelled = { [weak app] in app?.settings?.dismissDialog() }
        app.settings?.present(dialog)
    }

    func move(_ index: Int, by offset: Int) {
        var items = app.transformations
        let target = index + offset
        guard items.indices.contains(index), items.indices.contains(target) else { return }
        items.swapAt(index, target)
        app.setTransformations(items)
    }

    func delete(_ index: Int) {
        var items = app.transformations
        guard items.indices.contains(index) else { return }
        let removed = items.remove(at: index)
        app.setTransformations(items)
        app.settings?.toast.show("Deleted “\(NoteTransformer.oneLine(removed.instruction))”") { [weak app] in
            guard let app else { return }
            var items = app.transformations
            items.insert(removed, at: min(index, items.count))
            app.setTransformations(items)
        }
    }

    func choose(_ value: String, at index: Int) {
        var items = app.transformations
        guard items.indices.contains(index), let choice = ModelChoice.parse(value) else { return }
        items[index].provider = choice.provider
        items[index].model = choice.model
        app.setTransformations(items)
    }
}

final class InstructionText: NSTextView {
    var focusChanged: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusChanged?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { focusChanged?(false) }
        return accepted
    }
}

final class InstructionDialog: NSView, NSTextViewDelegate {
    let textView = InstructionText()
    let model = Dropdown("Model")
    let save: TileButton
    let cancel: TileButton
    var saved: ((Transformation) -> Void)?
    var cancelled: (() -> Void)?
    private let placeholder = text("Correct spelling", color: Theme.inkFaint)
    private let field = Surface(fill: Theme.field, radius: Theme.tileRadius)
    private let item: Transformation

    init(title: String, item: Transformation, groups: [DropdownGroup], problem: String?) {
        self.item = item
        var send: (() -> Void)?
        save = TileButton("Save", style: .primary) { send?() }
        cancel = TileButton("Cancel") { }
        super.init(frame: .zero)
        send = { [weak self] in self?.commit() }
        cancel.onPress = { [weak self] in self?.cancelled?() }
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("instruction dialog")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)

        let heading = NSTextField(labelWithAttributedString: NSAttributedString(string: title, attributes: [
            .font: Theme.font(18, .medium), .foregroundColor: Theme.ink, .kern: -0.63,
        ]))
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 22.5
        style.maximumLineHeight = 22.5
        textView.string = item.instruction
        textView.font = Theme.font()
        textView.textColor = Theme.ink
        textView.insertionPointColor = Theme.ink
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.defaultParagraphStyle = style
        textView.typingAttributes = [.font: Theme.font(), .foregroundColor: Theme.ink, .paragraphStyle: style]
        textView.textContainerInset = NSSize(width: 11, height: 14)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = .width
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("Instruction")
        textView.delegate = self
        textView.focusChanged = { [weak self] focused in
            self?.field.ring = focused ? Theme.glow : nil
        }
        field.ringWidth = 3
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = textView
        pin(scroll, inside: field, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0))
        field.addSubview(placeholder)
        placeholder.translatesAutoresizingMaskIntoConstraints = false

        model.groups = groups
        model.selection = problem == nil ? item.provider.map { ModelChoice.value($0, item.model) } : nil
        model.placeholder = problem ?? ""
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = stack([model, spacer, cancel, save], spacing: 8)
        let card = Surface(fill: Theme.card, radius: Theme.dialogRadius, ring: Theme.popoverRing)
        card.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
            shadow.shadowBlurRadius = 50
            shadow.shadowOffset = NSSize(width: 0, height: -24)
            return shadow
        }()
        pin(column([heading, field, footer], spacing: 16), inside: card,
            insets: NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24))
        addSubview(card)
        NSLayoutConstraint.activate([
            field.heightAnchor.constraint(equalToConstant: 260),
            placeholder.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 16),
            placeholder.topAnchor.constraint(equalTo: field.topAnchor, constant: 14 + 2),
            card.widthAnchor.constraint(equalToConstant: 600),
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        update()
    }

    required init?(coder: NSCoder) { nil }

    var instruction: String { textView.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    override func draw(_ dirtyRect: NSRect) { bounds.fill(Theme.scrim, radius: 0) }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? self }
    override func mouseDown(with event: NSEvent) {}

    func textDidChange(_ notification: Notification) { update() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)) else { return false }
        cancelled?()
        return true
    }

    override func cancelOperation(_ sender: Any?) { cancelled?() }

    func type(_ string: String) {
        textView.string = string
        update()
    }

    func commit() {
        guard !instruction.isEmpty else { return }
        var result = item
        result.instruction = instruction
        if let value = model.selection, let choice = ModelChoice.parse(value) {
            result.provider = choice.provider
            result.model = choice.model
        }
        saved?(result)
    }

    private func update() {
        placeholder.isHidden = !textView.string.isEmpty
        save.isEnabled = !instruction.isEmpty
    }
}
