import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class AgentButton: NSButton {
    private var handler: () -> Void = {}

    convenience init(_ title: String, primary: Bool = false, handler: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.handler = handler
        bezelStyle = .rounded
        controlSize = .small
        font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: primary ? .semibold : .regular)
        if primary { bezelColor = .controlAccentColor }
        target = self
        action = #selector(clicked)
    }

    @objc private func clicked() { handler() }
}

final class AgentText: NSTextView {
    private let storage = NSTextStorage()

    init(_ text: NSAttributedString = NSAttributedString()) {
        let layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 20), textContainer: container)
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        textContainerInset = .zero
        isEditable = false
        isSelectable = true
        drawsBackground = false
        isVerticallyResizable = false
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        set(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ text: NSAttributedString) {
        storage.setAttributedString(text)
        invalidateIntrinsicContentSize()
    }

    func append(_ text: String) {
        storage.append(NSAttributedString(string: text, attributes: Self.plain()))
        invalidateIntrinsicContentSize()
    }

    static func plain(_ size: CGFloat = NSFont.systemFontSize, color: NSColor = .labelColor, mono: Bool = false) -> [NSAttributedString.Key: Any] {
        [.font: mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size), .foregroundColor: color]
    }

    static func make(_ text: String, size: CGFloat = NSFont.systemFontSize, color: NSColor = .labelColor, mono: Bool = false) -> AgentText {
        AgentText(NSAttributedString(string: text, attributes: plain(size, color: color, mono: mono)))
    }

    override var intrinsicContentSize: NSSize {
        guard let layoutManager, let textContainer else { return super.intrinsicContentSize }
        layoutManager.ensureLayout(for: textContainer)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(layoutManager.usedRect(for: textContainer).height))
    }

    override func setFrameSize(_ size: NSSize) {
        let changed = size.width != frame.width
        super.setFrameSize(size)
        if changed { invalidateIntrinsicContentSize() }
    }
}

class AgentColumn: NSStackView {
    init(spacing: CGFloat = 8) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        self.spacing = spacing
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func add(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor, constant: -(edgeInsets.left + edgeInsets.right)).isActive = true
    }
}

final class AgentCard: AgentColumn {
    enum Tone { case plain, message, warning }
    private let tone: Tone

    init(_ title: String?, symbol: String = "", tone: Tone = .plain) {
        self.tone = tone
        super.init()
        edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = tone == .message ? 0 : 1
        guard let title else { return }
        let label = NSTextField(wrappingLabelWithString: L(title))
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = tone == .warning ? .systemOrange : .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [icon, label])
        row.spacing = 6
        add(row)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = (tone == .message ? NSColor.controlAccentColor.withAlphaComponent(0.13) : NSColor.labelColor.withAlphaComponent(0.04)).cgColor
        layer?.borderColor = (tone == .warning ? NSColor.systemOrange.withAlphaComponent(0.7) : NSColor.separatorColor).cgColor
    }

    func note(_ text: String, color: NSColor = .secondaryLabelColor) { add(AgentText.make(L(text), size: 11, color: color)) }
    func buttons(_ views: [NSView]) { add(AgentFlow(views)) }
}

final class AgentFlow: NSView {
    private let items: [NSView]
    private var height: CGFloat = 0

    init(_ items: [NSView]) {
        self.items = items
        super.init(frame: .zero)
        items.forEach(addSubview)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func arrange(_ width: CGFloat) -> CGFloat {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for item in items {
            var size = item.fittingSize
            size.width = min(size.width, max(width, 40))
            if x > 0, x + size.width > width {
                x = 0
                y += line + 6
                line = 0
            }
            item.frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
            x += size.width + 6
            line = max(line, size.height)
        }
        return y + line
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: arrange(bounds.width > 0 ? bounds.width : 240)) }
    override func layout() {
        super.layout()
        let new = arrange(bounds.width)
        if new != height {
            height = new
            invalidateIntrinsicContentSize()
        }
    }
}

final class AgentDiffRow: AgentColumn {
    private let old: String
    private let new: String
    private let toggle = NSButton()
    private let counts = NSTextField(labelWithString: "")
    private var diff: NSScrollView?
    let check: NSButton?
    static let maxLines = 2000

    init(_ path: String, tag: String? = nil, old: String?, new: String?, selectable: Bool = false, note: String? = nil) {
        self.old = old ?? ""
        self.new = new ?? ""
        check = selectable ? NSButton(checkboxWithTitle: "", target: nil, action: nil) : nil
        super.init(spacing: 4)
        check?.state = .on
        check?.setAccessibilityLabel(path)
        let name = NSTextField(labelWithAttributedString: NSAttributedString(string: path, attributes: AgentText.plain(12)))
        name.lineBreakMode = .byTruncatingMiddle
        name.toolTip = path
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        counts.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        counts.textColor = .secondaryLabelColor
        var views: [NSView] = check.map { [$0] } ?? []
        if let tag {
            let label = NSTextField(labelWithString: tag)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            views.append(label)
        }
        views += [name, counts]
        if old != nil || new != nil {
            toggle.title = L("差分")
            toggle.bezelStyle = .rounded
            toggle.controlSize = .mini
            toggle.font = .systemFont(ofSize: 10)
            toggle.setButtonType(.pushOnPushOff)
            toggle.target = self
            toggle.action = #selector(flip)
            views.append(toggle)
        }
        let row = NSStackView(views: views)
        row.spacing = 6
        add(row)
        if let note { add(AgentText.make(L(note), size: 11, color: .secondaryLabelColor)) }
        guard old != nil || new != nil else { return }
        load()
        if selectable {
            toggle.state = .on
            flip()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var lines: [(prefix: Character, text: String, kind: DiffRow.Kind)] = []
    private func load() {
        let old = self.old, new = self.new
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> (Int, Int, [(prefix: Character, text: String, kind: DiffRow.Kind)]) in
                let all = DiffModel.unified(DiffModel.rows(old: old, new: new))
                return (all.filter { $0.kind == .added }.count, all.filter { $0.kind == .removed }.count, AgentDiffRow.compact(all))
            }.value
            self?.counts.stringValue = "+\(result.0) −\(result.1)"
            self?.lines = result.2
            if self?.diff != nil { self?.fill() }
        }
    }

    nonisolated static func compact(_ all: [(prefix: Character, text: String, kind: DiffRow.Kind)], context: Int = 3) -> [(prefix: Character, text: String, kind: DiffRow.Kind)] {
        var keep = [Bool](repeating: false, count: all.count)
        for (index, line) in all.enumerated() where line.kind != .same {
            for near in max(0, index - context)...min(all.count - 1, index + context) { keep[near] = true }
        }
        var result: [(prefix: Character, text: String, kind: DiffRow.Kind)] = []
        for (index, line) in all.enumerated() {
            if keep[index] { result.append(line) } else if index == 0 || keep[index - 1] { result.append(("⋯", "", .same)) }
        }
        return result
    }

    @objc private func flip() {
        if let diff {
            diff.removeFromSuperview()
            self.diff = nil
            return
        }
        let scroll = NSTextView.scrollableTextView()
        guard let text = scroll.documentView as? NSTextView else { return }
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .lineBorder
        text.isEditable = false
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.isHorizontallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        add(scroll)
        diff = scroll
        fill()
    }

    private func fill() {
        guard let diff, let text = diff.documentView as? NSTextView else { return }
        let output = NSMutableAttributedString()
        for line in lines.prefix(Self.maxLines) {
            var attributes = AgentText.plain(11, color: line.kind == .same ? .secondaryLabelColor : .labelColor, mono: true)
            if line.kind != .same { attributes[.backgroundColor] = (line.kind == .removed ? NSColor.systemRed : .systemGreen).withAlphaComponent(0.18) }
            output.append(NSAttributedString(string: "\(line.prefix) \(line.text)\n", attributes: attributes))
        }
        if lines.count > Self.maxLines {
            output.append(NSAttributedString(string: L("長いため、残りの \(lines.count - Self.maxLines) 行は表示していません。"), attributes: AgentText.plain(11, color: .systemOrange)))
        }
        text.textStorage?.setAttributedString(output)
        let height = min(320, CGFloat(min(lines.count, Self.maxLines) + 2) * 15)
        diff.constraints.filter { $0.identifier == "height" }.forEach { $0.isActive = false }
        let constraint = diff.heightAnchor.constraint(equalToConstant: height)
        constraint.identifier = "height"
        constraint.isActive = true
    }
}

enum AgentCards {
    static func edits(_ edits: [AgentEdit], command: String?, finish: @escaping (AgentEditDecision) -> Void) -> AgentCard {
        let card = AgentCard("編集案の確認", symbol: "doc.badge.gearshape")
        if let command {
            card.note("次のコマンドの前に、編集案を決めてください。コマンドは反映後のファイルで動きます。")
            card.add(AgentText.make(command, size: 11, mono: true))
        } else { card.note("反映するまでファイルは変わりません。") }
        let rows = edits.map { AgentDiffRow($0.relative, tag: $0.isNew ? "新規" : nil, old: $0.isNew ? nil : $0.originalText, new: $0.proposedText, selectable: true) }
        rows.forEach(card.add)
        let chosen = { Set(zip(edits, rows).filter { $0.1.check?.state == .on }.map(\.0.relative)) }
        var buttons = [AgentButton(command == nil ? "選んだファイルを反映" : "反映して続ける", primary: true) { finish(.finish(chosen())) },
                       AgentButton(command == nil ? "すべて却下" : "却下して続ける") { finish(.finish([])) }]
        if command != nil { buttons.append(AgentButton("コマンドを中止") { finish(.abort) }) }
        card.buttons(buttons)
        return card
    }

    static func command(_ command: String, reason: String, finish: @escaping (Bool) -> Void) -> AgentCard {
        let card = AgentCard("コマンドの実行を確認", symbol: "terminal", tone: .warning)
        card.add(AgentText.make(command, size: 12, mono: true))
        if !reason.isEmpty { card.add(AgentText.make(reason, size: 12)) }
        card.note("差分の承認を通らずにファイルが変わることがあります。プロジェクトの外や通信にも影響する可能性があります。")
        card.buttons([AgentButton("このコマンドを実行") { finish(true) }, AgentButton("実行しない") { finish(false) }])
        return card
    }

    static func send(_ items: [AgentSendItem], destination: String, finish: @escaping (AgentSendDecision) -> Void) -> AgentCard {
        let card = AgentCard("送信するファイルの確認", symbol: "paperplane")
        card.note("送信先: \(destination)")
        var rows: [(name: String, send: NSButton, raw: NSButton?)] = []
        for item in items {
            let send = NSButton(checkboxWithTitle: "", target: nil, action: nil)
            send.attributedTitle = NSAttributedString(string: item.name, attributes: AgentText.plain(12))
            send.cell?.lineBreakMode = .byTruncatingMiddle
            send.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            send.state = .on
            send.toolTip = item.name
            card.add(send)
            card.note("行 \(item.lines) · \(ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file))")
            if item.ignored { card.note("Git の除外対象のファイルです。", color: .systemOrange) }
            var raw: NSButton?
            if item.redactions > 0 {
                card.note("秘密情報らしい値を \(item.redactions) か所伏せています。", color: .systemOrange)
                let button = NSButton(checkboxWithTitle: "伏せずに送る（誤検出のとき）", target: nil, action: nil)
                button.controlSize = .small
                button.font = .systemFont(ofSize: 11)
                button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                card.add(button)
                raw = button
            }
            rows.append((item.name, send, raw))
        }
        let decide = { (always: Bool) in
            let allowed = Set(rows.filter { $0.send.state == .on }.map(\.name))
            finish(AgentSendDecision(allowed: allowed, unredacted: Set(rows.filter { $0.raw?.state == .on }.map(\.name)), always: always))
        }
        card.buttons([AgentButton("選んだファイルを送る", primary: true) { decide(false) }, AgentButton("この会話では以後許可") { decide(true) },
                      AgentButton("送らない") { finish(AgentSendDecision(allowed: [])) }])
        return card
    }

    static func question(_ title: String, _ note: String, yes: String, no: String, finish: @escaping (Bool) -> Void) -> AgentCard {
        let card = AgentCard(title, symbol: "questionmark.circle")
        card.note(note)
        card.buttons([AgentButton(yes, primary: true) { finish(true) }, AgentButton(no) { finish(false) }])
        return card
    }

    static func applied(_ edits: [AgentEdit], undo: @escaping () -> Bool) -> AgentCard {
        let card = AgentCard("\(edits.count) ファイルに反映しました", symbol: "checkmark.circle")
        edits.forEach { card.add(AgentDiffRow($0.relative, tag: $0.isNew ? "新規" : nil, old: $0.isNew ? nil : $0.originalText, new: $0.proposedText)) }
        card.buttons([undoButton(undo)])
        return card
    }

    static func changes(_ changes: [AgentCommandChange], undo: @escaping () -> Bool) -> AgentCard {
        let card = AgentCard("コマンドによる変更（\(changes.count) ファイル）", symbol: "exclamationmark.triangle", tone: .warning)
        card.note("コマンドの実行中に変わったファイルです。差分の承認は通っていません。")
        func text(_ data: Data?) -> String? { data.map { TextFile.read($0)?.text ?? "" } }
        for change in changes.prefix(50) {
            card.add(AgentDiffRow(change.relative, tag: change.kind.rawValue, old: change.undoable ? text(change.before) : nil, new: change.undoable ? text(change.after) : nil,
                                  note: change.undoable ? nil : "取り消せません（バイナリか、大きすぎるファイル）"))
        }
        if changes.count > 50 { card.note("ほか \(changes.count - 50) ファイル") }
        card.note("プロジェクトの外と、build や node_modules などのフォルダの変更は表示できません。")
        if changes.contains(where: \.undoable) { card.buttons([undoButton(undo)]) }
        return card
    }

    private static func undoButton(_ undo: @escaping () -> Bool) -> AgentButton {
        weak var made: AgentButton?
        let button = AgentButton("元に戻す") {
            guard undo() else { return }
            made?.isEnabled = false
            made?.title = "元に戻しました"
        }
        made = button
        return button
    }
}
