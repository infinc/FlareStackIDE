import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class NotebookSource: NotebookTextView {
    var onRun: ((Bool) -> Void)?
    var onFocus: (() -> Void)?
    var onEscape: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
        if [36, 76].contains(event.keyCode), !hasMarkedText() {
            if flags == .shift { return onRun?(true) ?? () }
            if flags == .control { return onRun?(false) ?? () }
        }
        if event.keyCode == 53, flags.isEmpty, !hasMarkedText(), let onEscape { return onEscape() }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, [36, 76].contains(event.keyCode), event.modifierFlags.intersection([.shift, .command, .control, .option]) == .command {
            onRun?(false)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func insertTab(_ sender: Any?) { insertText("    ", replacementRange: selectedRange()) }

    override func insertNewline(_ sender: Any?) {
        let text = string as NSString, line = text.substring(with: text.lineRange(for: NSRange(location: selectedRange().location, length: 0)))
        let head = String(line.prefix { $0 == " " || $0 == "\t" })
        let before = text.substring(with: NSRange(location: text.lineRange(for: NSRange(location: selectedRange().location, length: 0)).location,
                                                  length: selectedRange().location - text.lineRange(for: NSRange(location: selectedRange().location, length: 0)).location))
        let open = before.trimmingCharacters(in: .whitespaces).hasSuffix(":")
        insertText("\n" + String(head.prefix(before.count)) + (open ? "    " : ""), replacementRange: selectedRange())
    }
}

final class CellView: NSView, NSTextViewDelegate {
    let key: UUID
    private(set) var kind: NotebookCell.Kind
    private weak var owner: NotebookView?
    let source = NotebookSource.make(editable: true)
    private let rendered = NotebookTextView.make(editable: false)
    private let run = NSButton()
    private let count = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let outputs = NSStackView()
    private let frameView = NSView()
    private var shown: [NotebookOutput] = []
    private var colorWork: DispatchWorkItem?
    private var editing = false
    private var click: NSClickGestureRecognizer?

    init(cell: NotebookCell, owner: NotebookView) {
        key = cell.key
        kind = cell.kind
        self.owner = owner
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        source.allowsUndo = owner.session.document.format == 4
        source.delegate = self
        source.string = cell.source
        source.onRun = { [weak self] advance in self.map { $0.owner?.runCell($0.key, advance: advance) } }
        source.onFocus = { [weak self] in self.map { $0.owner?.focus($0.key) } }
        run.isBordered = false
        run.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: L("セルを実行"))
        run.toolTip = "セルを実行（⇧Return）"
        run.target = self
        run.action = #selector(runClicked)
        count.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.alignment = .center
        status.font = .systemFont(ofSize: 10)
        outputs.orientation = .vertical
        outputs.alignment = .leading
        outputs.spacing = 4
        frameView.wantsLayer = true
        frameView.layer?.cornerRadius = 5
        frameView.layer?.borderWidth = 1
        let body = NSStackView(views: [frameView, status, outputs])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 3
        let side = NSStackView(views: [run, count])
        side.orientation = .vertical
        side.spacing = 2
        [body, side].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        frameView.translatesAutoresizingMaskIntoConstraints = false
        [source, rendered].forEach(frameView.addSubview)
        for view in [source, rendered] {
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: frameView.leadingAnchor), view.trailingAnchor.constraint(equalTo: frameView.trailingAnchor),
                view.topAnchor.constraint(equalTo: frameView.topAnchor),
            ])
        }
        sourceBottom = source.bottomAnchor.constraint(equalTo: frameView.bottomAnchor)
        renderedBottom = rendered.bottomAnchor.constraint(equalTo: frameView.bottomAnchor)
        NSLayoutConstraint.activate([
            side.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6), side.topAnchor.constraint(equalTo: topAnchor, constant: 7), side.widthAnchor.constraint(equalToConstant: 44),
            body.leadingAnchor.constraint(equalTo: side.trailingAnchor, constant: 4), body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            body.topAnchor.constraint(equalTo: topAnchor, constant: 4), body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            bottomAnchor.constraint(greaterThanOrEqualTo: side.bottomAnchor, constant: 4),
            frameView.widthAnchor.constraint(equalTo: body.widthAnchor), outputs.widthAnchor.constraint(equalTo: body.widthAnchor),
        ])
        let click = NSClickGestureRecognizer(target: self, action: #selector(editRendered))
        click.numberOfClicksRequired = 2
        rendered.addGestureRecognizer(click)
        self.click = click
        source.onEscape = { [weak self] in self?.endEditing() }
        editing = kind != .markdown || cell.source.isEmpty
        applySettings()
        update(cell)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var sourceBottom: NSLayoutConstraint!
    private var renderedBottom: NSLayoutConstraint!

    private func showMode() {
        source.isHidden = !editing
        rendered.isHidden = editing
        sourceBottom.isActive = false
        renderedBottom.isActive = false
        (editing ? sourceBottom : renderedBottom)?.isActive = true
        if !editing {
            rendered.textStorage?.setAttributedString(renderMarkdown(source.string, size: Settings.fontSize, color: Settings.foreground))
            rendered.invalidateIntrinsicContentSize()
        }
        needsLayout = true
    }

    @objc private func editRendered() { beginEditing() }

    func beginEditing() {
        editing = true
        showMode()
        window?.makeFirstResponder(source)
    }

    func endEditing() {
        guard kind == .markdown, editing, !source.string.isEmpty else { return }
        editing = false
        showMode()
        if window?.firstResponder === source { window?.makeFirstResponder(owner?.container) }
    }

    @objc private func runClicked() { owner?.runCell(key, advance: false) }

    func applySettings() {
        source.font = Settings.font
        source.textColor = Settings.foreground
        source.insertionPointColor = Settings.foreground
        frameView.layer?.backgroundColor = Settings.foreground.withAlphaComponent(kind == .markdown ? 0 : 0.045).cgColor
        source.invalidateIntrinsicContentSize()
        showMode()
        shown = []
        outputs.arrangedSubviews.forEach { $0.removeFromSuperview() }
        colorLater()
    }

    func highlight(_ on: Bool) {
        frameView.layer?.borderColor = (on ? Settings.accent ?? .controlAccentColor : NSColor.separatorColor.withAlphaComponent(kind == .markdown ? 0 : 0.5)).cgColor
    }

    func update(_ cell: NotebookCell) {
        kind = cell.kind
        if source.string != cell.source {
            source.string = cell.source
            source.invalidateIntrinsicContentSize()
            showMode()
            colorLater()
        }
        run.isHidden = kind != .code
        updateMark()
        count.stringValue = kind == .code ? "[\(cell.count.map(String.init) ?? " ")]" : kind == .raw ? "raw" : ""
        guard cell.outputs != shown else { return }
        let views = outputs.arrangedSubviews
        var same = 0
        while same < min(shown.count, cell.outputs.count), shown[same] == cell.outputs[same], same < views.count { same += 1 }
        views[min(same, views.count)...].forEach { $0.removeFromSuperview() }
        for output in cell.outputs[same...] {
            let group = NSStackView(views: NotebookRender.of(output).map(NotebookOutputView.make))
            group.orientation = .vertical
            group.alignment = .leading
            group.spacing = 2
            outputs.addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo: outputs.widthAnchor).isActive = true
            for view in group.arrangedSubviews {
                if view is NSImageView {
                    view.widthAnchor.constraint(lessThanOrEqualTo: group.widthAnchor).isActive = true
                } else {
                    view.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
                }
            }
        }
        shown = cell.outputs
    }

    func updateMark() {
        guard let session = owner?.session else { return }
        let mark = session.marks[key]
        let text: String, color: NSColor
        switch mark {
        case .queued?: (text, color) = ("待機中", .secondaryLabelColor)
        case .running?: (text, color) = (session.edited(key) ? "実行中（実行した後に変更あり）" : "実行中…", .systemBlue)
        case .failed?: (text, color) = ("エラーで終了", .systemRed)
        case .interrupted?: (text, color) = ("中断しました", .systemOrange)
        case nil: (text, color) = (session.edited(key) ? "実行した後に変更あり" : "", .secondaryLabelColor)
        }
        status.stringValue = text
        status.textColor = color
        status.isHidden = text.isEmpty
        source.isEditable = !session.store.conflict
    }

    func textDidChange(_ notification: Notification) {
        owner?.session.setSource(key, source.string)
        colorLater()
    }

    private func colorLater() {
        guard kind == .code else { return }
        colorWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.color() }
        colorWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    private func color() {
        guard let owner, let layout = source.layoutManager else { return }
        let text = source.string, file = owner.languageFile
        guard let highlighter = PluginStore.makeHighlighter(for: file) else { return }
        highlighter.spans(text, file: file, visible: nil) { [weak self] spans in
            guard let self, self.source.string == text else { return }
            let all = NSRange(location: 0, length: (text as NSString).length)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            for span in spans where NSMaxRange(span.range) <= all.length { layout.addTemporaryAttribute(.foregroundColor, value: span.color, forCharacterRange: span.range) }
        }
    }
}
