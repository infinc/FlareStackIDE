import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class NotebookFlipped: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
}

final class NotebookView: NSObject, EditorExtension, NotebookObserver {
    private static let live = NSHashTable<NotebookView>.weakObjects()
    let bar = NSView()
    let floating = false
    let corner = FloatCorner.bottomRight
    let session: NotebookSession
    let container = NotebookFlipped()
    private let scroll = NSScrollView()
    private let document = NotebookFlipped()
    private let stack = NSStackView()
    private let banner = NSStackView()
    private let state = NSTextField(labelWithString: "")
    private let kinds = NSPopUpButton()
    private var bannerKind = ""
    private var views: [UUID: CellView] = [:]
    private(set) var focused: UUID?
    private var removed: (cell: NotebookCell, index: Int)?
    var body: NSView { container }

    static func current(in window: NSWindow?) -> NotebookView? {
        let views = live.allObjects.filter { $0.container.window === window && window != nil }
        guard let responder = window?.firstResponder as? NSView else { return views.first }
        return views.first { responder.isDescendant(of: $0.container) } ?? views.first
    }

    init(session: NotebookSession) {
        self.session = session
        super.init()
        Self.live.add(self)
        buildBar()
        buildBody()
        session.observe(self)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .settingsChanged, object: nil)
        focused = session.document.cells.first?.key
        notebookReloaded()
        applySettings()
    }

    deinit { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NotebookSession.sweep() } }

    var languageFile: URL {
        let extensions = ["python": "py", "julia": "jl", "r": "r", "javascript": "js", "typescript": "ts", "ruby": "rb", "bash": "sh", "rust": "rs", "go": "go", "c++": "cpp"]
        return URL(fileURLWithPath: "/cell." + (extensions[session.document.language.lowercased()] ?? "py"))
    }

    private func button(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let made = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: L(tip)) ?? NSImage(), target: self, action: action)
        made.isBordered = false
        made.toolTip = tip
        return made
    }

    private func buildBar() {
        kinds.controlSize = .small
        kinds.font = .systemFont(ofSize: 11)
        kinds.addItems(withTitles: ["コード", "Markdown", "Raw"])
        kinds.target = self
        kinds.action = #selector(kindChanged)
        kinds.toolTip = "セルの種類"
        state.font = .systemFont(ofSize: 11)
        state.textColor = .secondaryLabelColor
        state.lineBreakMode = .byTruncatingTail
        state.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let items: [NSView] = [
            button("plus", "下にセルを追加", #selector(addCell)), button("arrow.up", "セルを上へ", #selector(moveUp)), button("arrow.down", "セルを下へ", #selector(moveDown)),
            button("trash", "セルを削除", #selector(removeCell)), kinds,
            button("play", "選んだセルを実行", #selector(runFocused)), button("forward.end", "すべてのセルを実行", #selector(runAll)),
            button("stop", "中断", #selector(interrupt)), button("arrow.clockwise", "カーネルを再起動", #selector(restart)), button("eraser", "出力をすべて消す", #selector(clearOutputs)), state,
        ]
        let row = NSStackView(views: items)
        row.spacing = 9
        row.translatesAutoresizingMaskIntoConstraints = false
        let line = HairlineView()
        bar.addSubview(row)
        bar.addSubview(line)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12), row.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: bar.leadingAnchor), line.trailingAnchor.constraint(equalTo: bar.trailingAnchor), line.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
    }

    private func buildBody() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 120, right: 0)
        banner.spacing = 8
        banner.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        banner.wantsLayer = true
        banner.isHidden = true
        document.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let outer = NSStackView(views: [banner, scroll])
        outer.orientation = .vertical
        outer.spacing = 0
        outer.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(outer)
        NSLayoutConstraint.activate([
            outer.leadingAnchor.constraint(equalTo: container.leadingAnchor), outer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            outer.topAnchor.constraint(equalTo: container.topAnchor), outer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            banner.widthAnchor.constraint(equalTo: outer.widthAnchor), scroll.widthAnchor.constraint(equalTo: outer.widthAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor), stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor), stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
    }

    func update(text: String) { session.diskChanged() }

    @objc private func settingsChanged() { applySettings() }

    func applySettings() {
        bar.paint(.midTab)
        container.paint(.editor)
        scroll.drawsBackground = false
        for cell in session.document.cells {
            views[cell.key]?.applySettings()
            views[cell.key]?.update(cell)
        }
        focusShown()
    }

    // MARK: 監視

    func notebookReloaded() {
        let cells = session.document.cells, keys = Set(cells.map(\.key))
        for (key, view) in views where !keys.contains(key) {
            view.removeFromSuperview()
            views[key] = nil
        }
        for (index, cell) in cells.enumerated() {
            let made = views[cell.key] == nil
            let view = views[cell.key] ?? CellView(cell: cell, owner: self)
            views[cell.key] = view
            if !made { view.update(cell) }
            if stack.arrangedSubviews.count <= index || stack.arrangedSubviews[index] !== view {
                stack.insertArrangedSubview(view, at: min(index, stack.arrangedSubviews.count))
                view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
        if focused.map(keys.contains) != true { focused = cells.first?.key }
        focusShown()
        notebookState()
    }

    func notebookCells(_ keys: Set<UUID>) {
        for cell in session.document.cells where keys.contains(cell.key) { views[cell.key]?.update(cell) }
    }

    func notebookState() {
        views.values.forEach { $0.updateMark() }
        let text: String
        switch session.state {
        case .none: text = "カーネル: 未起動"
        case .starting: text = "カーネル: 起動中…"
        case .idle: text = "カーネル: 待機"
        case .busy: text = "カーネル: 実行中"
        case .stopping: text = "カーネル: 停止中…"
        case .dead: text = "カーネル: 異常終了"
        case .missing: text = "カーネル: ipykernel がありません"
        case .failed: text = "カーネル: 起動できませんでした"
        }
        state.stringValue = text
        showBanner()
    }

    private func showBanner() {
        var kind = "", message = "", color = NSColor.systemOrange, actions: [(String, Selector)] = []
        if session.store.conflict {
            kind = "conflict"
            message = "ディスクの内容が外で変わったため、自動保存を止めています。" + (session.saveError.map { "\n" + $0 } ?? "")
            actions = [("自分の版を別名で保存…", #selector(saveElsewhere)), ("ディスクの版を読み込む", #selector(takeDisk)), ("自分の版で上書き", #selector(takeMine))]
        } else if let error = session.saveError {
            kind = "save"
            message = "保存できませんでした: \(error)"
            color = .systemRed
            actions = [("もう一度保存", #selector(saveAgain))]
        } else if case .missing(let python) = session.state {
            kind = "missing"
            message = "この Python に ipykernel がありません。\n\(python) -m pip install ipykernel"
            actions = [("インストールする", #selector(install)), ("コマンドをコピー", #selector(copyInstall))]
        } else if case .failed(let reason) = session.state {
            kind = "failed"
            message = "カーネルを起動できませんでした: \(reason.suffix(600))"
            color = .systemRed
            actions = [("再起動", #selector(restart))]
        } else if session.state == .dead {
            kind = "dead"
            message = session.notice ?? "カーネルが終了しました。"
            color = .systemRed
            actions = [("再起動", #selector(restart))]
        } else if session.stuck {
            kind = "stuck"
            message = "中断に応答しません。再起動すると変数などの状態は失われます。"
            actions = [("再起動", #selector(restart))]
        } else if let notice = session.notice {
            kind = "notice"
            message = notice
        }
        let next = kind + message
        guard next != bannerKind else { return }
        bannerKind = next
        banner.arrangedSubviews.forEach { $0.removeFromSuperview() }
        banner.isHidden = kind.isEmpty
        guard !kind.isEmpty else { return }
        banner.layer?.backgroundColor = color.withAlphaComponent(0.16).cgColor
        let label = NSTextField(wrappingLabelWithString: message)
        label.font = .systemFont(ofSize: 11)
        label.textColor = Settings.foreground
        label.isSelectable = true
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        banner.addArrangedSubview(label)
        for (title, action) in actions {
            let made = NSButton(title: title, target: self, action: action)
            made.controlSize = .small
            made.bezelStyle = .rounded
            made.font = .systemFont(ofSize: 11)
            banner.addArrangedSubview(made)
        }
    }

    // MARK: 操作

    func focus(_ key: UUID) {
        focused = key
        focusShown()
    }

    private func focusShown() {
        for (key, view) in views { view.highlight(key == focused) }
        if let cell = session.document.cells.first(where: { $0.key == focused }) { kinds.selectItem(at: [.code: 0, .markdown: 1, .raw: 2][cell.kind] ?? 0) }
    }

    private var index: Int { focused.flatMap(session.document.index) ?? session.document.cells.count - 1 }

    private func select(_ key: UUID, edit: Bool) {
        focus(key)
        guard let view = views[key] else { return }
        container.layoutSubtreeIfNeeded()
        view.scrollToVisible(NSRect(x: 0, y: 0, width: 10, height: min(view.bounds.height, 120)))
        if edit { view.beginEditing() }
    }

    func runCell(_ key: UUID, advance: Bool) {
        guard let at = session.document.index(key) else { return }
        if session.document.cells[at].kind == .markdown { views[key]?.endEditing() } else { session.run([key]) }
        guard advance else { return }
        if at + 1 < session.document.cells.count {
            let next = session.document.cells[at + 1]
            select(next.key, edit: next.kind != .markdown)
        } else {
            select(session.insert(.code, at: at + 1), edit: true)
        }
    }

    @objc func runFocused() { focused.map { runCell($0, advance: false) } }
    @objc func runAll() { session.run(session.document.cells.filter { $0.kind == .code }.map(\.key)) }
    @objc func interrupt() { session.interrupt() }
    @objc func restart() { session.restart() }
    @objc func clearOutputs() { session.clearOutputs() }
    @objc func addCell() { select(session.insert(.code, at: index + 1), edit: true) }
    @objc private func moveUp() { focused.map { session.move($0, by: -1) } }
    @objc private func moveDown() { focused.map { session.move($0, by: 1) } }

    @objc private func removeCell() {
        guard let focused, let gone = session.remove(focused) else { return }
        Toasts.post("セルを削除しました", actions: [("元に戻す", { [weak session] in session?.restore(gone.0, at: gone.1) })], in: container.window)
    }

    @objc private func kindChanged() {
        guard let focused else { return }
        session.setKind(focused, [.code, .markdown, .raw][kinds.indexOfSelectedItem])
        guard let at = session.document.index(focused) else { return }
        views[focused]?.removeFromSuperview()
        views[focused] = nil
        _ = at
        notebookReloaded()
    }

    @objc private func saveAgain() { session.flush() }
    @objc private func takeDisk() { session.resolveWithDisk() }
    @objc private func takeMine() { session.resolveWithMine() }

    @objc private func saveElsewhere() {
        guard let window = container.window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = session.url.deletingPathExtension().lastPathComponent + "-2.ipynb"
        panel.directoryURL = session.url.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do { try self.session.resolveBySaving(to: url) } catch { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    private var python: String? { if case .missing(let python) = session.state { return python } else { return nil } }

    @objc private func copyInstall() {
        guard let python else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("'\(python.replacingOccurrences(of: "'", with: "'\\''"))' -m pip install ipykernel", forType: .string)
    }

    @objc private func install() {
        guard let python else { return }
        let window = container.window
        Toasts.post("ipykernel をインストールしています…", in: window)
        DispatchQueue.global().async { [weak self] in
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = ["-m", "pip", "install", "ipykernel"]
            process.environment = LoginShell.environment
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            var text = ""
            do {
                try process.run()
                text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile().suffix(1200), as: UTF8.self)
                process.waitUntilExit()
            } catch { text = error.localizedDescription }
            let ok = text.isEmpty == false && !process.isRunning && process.terminationReason == .exit && process.terminationStatus == 0
            DispatchQueue.main.async {
                if ok {
                    Toasts.post("ipykernel をインストールしました", in: window)
                    self?.session.restart()
                } else {
                    Toasts.notice("ipykernel をインストールできませんでした", message: text, in: window)
                }
            }
        }
    }
}
