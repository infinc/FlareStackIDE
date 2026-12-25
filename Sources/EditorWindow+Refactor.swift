import AppKit

extension EditorWindowController {
    func renameFile(_ url: URL) {
        let folder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        guard let answer = askName(title: "\(folder ? "フォルダ" : "ファイル")名を変更", initial: url.lastPathComponent, button: "変更", refactor: true),
              answer.name != url.lastPathComponent else { return }
        let caseOnly = answer.name.lowercased() == url.lastPathComponent.lowercased()
        guard let new = caseOnly ? url.deletingLastPathComponent().appendingPathComponent(answer.name) : destination(answer.name, in: url.deletingLastPathComponent()) else { return }
        relocate([(url, new)], title: "名前の変更", refactor: answer.refactor)
    }

    func moveFiles(_ urls: [URL], into folder: URL) {
        var moves: [(from: URL, to: URL)] = []
        for url in urls where url.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL {
            guard folder.standardizedFileURL.path != url.standardizedFileURL.path, !folder.standardizedFileURL.path.hasPrefix(url.standardizedFileURL.path + "/"),
                  let new = destination(url.lastPathComponent, in: folder) else { return }
            moves.append((url, new))
        }
        guard let first = moves.first else { return }
        let alert = NSAlert()
        alert.messageText = moves.count == 1 ? "「\(first.from.lastPathComponent)」を「\(folder.lastPathComponent)」へ移動します" : "\(moves.count) 件を「\(folder.lastPathComponent)」へ移動します"
        alert.informativeText = "参照している import やパスも新しい場所に合わせて更新（リファクタリング）しますか？"
        alert.addButton(withTitle: "リファクタリングして移動")
        alert.addButton(withTitle: "移動のみ")
        alert.addButton(withTitle: "キャンセル")
        let response = alert.runModal()
        guard response != .alertThirdButtonReturn else { return }
        relocate(moves, title: "移動", refactor: response == .alertFirstButtonReturn)
    }

    func relocate(_ moves: [(from: URL, to: URL)], title: String, refactor: Bool) {
        if let error = saveAll() { return showError(error) }
        let base = baseDirectory
        guard refactor else {
            let steps = moves.map { RefactorTransaction.Move(from: $0.from.path, to: $0.to.path) }
            return perform(RefactorTransaction(title: title, moves: steps))
        }
        let progress = Toasts.progress("参照を調べています…", in: window)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let plan = Refactor.plan(in: base, moves: moves)
            DispatchQueue.main.async {
                progress?.dismiss()
                guard let self, let window = self.window else { return }
                guard !plan.moves.isEmpty else { return self.showMessage("プロジェクトの外のファイルは変更できません。") }
                guard !plan.edited.isEmpty || !plan.reviews.isEmpty else { return self.run(plan, title: title) }
                let sheet = RefactorSheet(plan: plan, title: title)
                sheet.onOpen = { [weak self] in self?.openLocation($0, line: $1, column: nil) }
                sheet.onRun = { [weak self] in self?.run($0, title: title) }
                sheet.show(over: window)
            }
        }
    }

    private func run(_ plan: RefactorPlan, title: String) {
        if let error = saveAll() { return showError(error) }
        do { perform(try plan.transaction(title: title), edited: plan.edited.count) } catch { showError(error) }
    }

    private func perform(_ transaction: RefactorTransaction, edited: Int = 0) {
        execute(transaction, done: "\(transaction.title)が完了しました", message: edited > 0 ? "\(edited) 件のファイルで参照を更新しました。" : nil)
    }

    @discardableResult
    func perform(_ edit: WorkspaceEdit, done: String) -> Bool {
        if let error = saveAll() { showError(error); return false }
        do {
            return perform(try edit.plan { [documents] in documents.existing($0)?.format.encoding }, done: done)
        } catch { showError(error); return false }
    }

    @discardableResult
    func perform(_ plan: EditPlan, done: String) -> Bool {
        guard !plan.items.isEmpty else {
            Toasts.post("変更できる箇所がありませんでした", in: window)
            return false
        }
        if let error = saveAll() { showError(error); return false }
        return execute(plan.transaction, done: done, message: "\(plan.items.count) ファイル・\(plan.count) 箇所")
    }

    @discardableResult
    private func execute(_ transaction: RefactorTransaction, done: String, message: String?) -> Bool {
        let project = baseDirectory.path
        do { try RefactorHistory.reserve(project) } catch { showError(error); return false }
        do { try transaction.run() } catch {
            RefactorHistory.cancel(project)
            reloadExternal(Set(transaction.writes.map(\.path)))
            reloadTree()
            showError(error)
            return false
        }
        RefactorHistory.add(transaction, project: project)
        settle(transaction)
        Toasts.post(done, message: message, actions: [("元に戻す", { [weak self] in
            self?.undoRefactor(transaction)
        })], in: window)
        return true
    }

    private func settle(_ transaction: RefactorTransaction) {
        guard !transaction.moves.isEmpty else {
            reloadExternal(Set(transaction.writes.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path }))
            refreshGit()
            return
        }
        let base = baseDirectory.path, real = ProjectFiles.root(baseDirectory).path
        let moves = transaction.moves.map { move -> (URL, URL) in
            let place = { (path: String) in URL(fileURLWithPath: path.hasPrefix(real + "/") ? base + path.dropFirst(real.count) : path) }
            return (place(move.from), place(move.to))
        }
        reopenTabs { url in moves.reduce(url) { Self.moved($0, from: $1.0, to: $1.1) ?? $0 } }
        reloadTree()
        let folders = Set(moves.map { $0.1.deletingLastPathComponent().standardizedFileURL.path })
        for node in (0..<outline.numberOfRows).compactMap({ outline.item(atRow: $0) as? FileNode }) where folders.contains(node.url.standardizedFileURL.path) { outline.expandItem(node) }
        refreshGit()
        NotificationCenter.default.post(name: .projectRefactored, object: self)
    }

    func undoRefactor(_ transaction: RefactorTransaction) {
        if let error = saveAll() { return showError(error) }
        do {
            let inverse = try RefactorHistory.undo(transaction, project: baseDirectory.path)
            settle(inverse)
            Toasts.post("\(transaction.title)を元に戻しました", in: window)
        } catch { showError(error) }
    }

    var refactorCommands: [PaletteCommand] {
        guard let last = RefactorHistory.last(baseDirectory.path) else { return [] }
        return [PaletteCommand(id: "refactor.undo", title: "直前の一括変更を元に戻す", detail: last.title) { [weak self] in self?.undoRefactor(last) }]
    }
}

extension Notification.Name {
    static let projectRefactored = Notification.Name("FlareStackIDE.projectRefactored")
}

enum RefactorRecovery {
    static func offer() {
        for item in RefactorTransaction.interrupted() {
            let alert = NSAlert()
            alert.messageText = "途中で終わったリファクタリングがあります"
            alert.informativeText = "\(item.journal.moves.count) 件の移動と \(item.journal.items.count) 件の書き換えを、始める前の状態に戻せます。"
            alert.addButton(withTitle: "元に戻す")
            alert.addButton(withTitle: "後で決める")
            alert.addButton(withTitle: "今のままにする")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                let left = RefactorTransaction.revert(item.journal, item.folder)
                if left.isEmpty { try? FileManager.default.removeItem(at: item.folder) } else { RecoverySheet.present(item.journal, item.folder) }
            case .alertThirdButtonReturn: try? FileManager.default.removeItem(at: item.folder)
            default: continue
            }
        }
    }
}

final class RefactorSheet: NSObject {
    private var plan: RefactorPlan
    private let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    private let diff = NSTextView.scrollableTextView()
    private let summary = NSTextField(labelWithString: "")
    private var chosen: Set<Int> = []
    private static var open: [RefactorSheet] = []
    var onOpen: ((URL, Int) -> Void)?
    var onRun: ((RefactorPlan) -> Void)?

    init(plan: RefactorPlan, title: String) {
        self.plan = plan
        super.init()
        let heading = NSTextField(labelWithString: "\(title)の確認")
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        (diff.documentView as? NSTextView)?.isEditable = false
        (diff.documentView as? NSTextView)?.textContainerInset = NSSize(width: 6, height: 6)
        diff.borderType = .bezelBorder
        let run = NSButton(title: "実行", target: self, action: #selector(runClicked))
        run.keyEquivalent = "\r"
        let cancel = NSButton(title: "キャンセル", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, run])
        var views: [NSView] = [heading, summary]
        if !plan.edited.isEmpty || plan.reviews.contains(where: { $0.choice != nil }) { views.append(diff) }
        let list = plan.reviews.isEmpty ? nil : reviewList()
        if let list {
            let label = NSTextField(labelWithString: "要確認 \(plan.reviews.count) 件（自動では変えません。押すとその行を開きます）")
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            views += [label, list]
        }
        let stack = NSStackView(views: views + [buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 16, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: 480), content.heightAnchor.constraint(greaterThanOrEqualToConstant: 260),
        ] + (views.filter { $0 is NSScrollView } + [buttons, summary]).map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36) })
        if views.contains(diff), let list { list.heightAnchor.constraint(equalTo: diff.heightAnchor, multiplier: 0.7).isActive = true }
        views.compactMap { $0 as? NSScrollView }.forEach {
            $0.setContentHuggingPriority(.init(1), for: .vertical)
            $0.heightAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        }
        sheet.contentView = content
        refresh()
    }

    private func reviewList() -> NSScrollView {
        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 8
        rows.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        rows.translatesAutoresizingMaskIntoConstraints = false
        for (k, item) in plan.reviews.prefix(300).enumerated() {
            let link = NSButton(title: "\(item.path):\(item.line)", target: self, action: #selector(openClicked(_:)))
            link.isBordered = false
            link.contentTintColor = .linkColor
            link.tag = k
            link.lineBreakMode = .byTruncatingMiddle
            let reason = NSTextField(labelWithString: item.reason)
            reason.textColor = .secondaryLabelColor
            let code = NSTextField(labelWithString: item.snippet)
            code.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            let row = NSStackView(views: [link, reason] + (item.snippet.isEmpty ? [] : [code]))
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 1
            for view in [link, reason, code] as [NSView] {
                (view as? NSTextField)?.lineBreakMode = .byTruncatingTail
                view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            if let choice = item.choice {
                let check = NSButton(checkboxWithTitle: choice.title, target: self, action: #selector(choiceClicked(_:)))
                check.tag = k
                row.addArrangedSubview(check)
            }
            rows.addArrangedSubview(row)
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = false
        let flipped = FlippedClip()
        scroll.contentView = flipped
        scroll.documentView = rows
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: flipped.topAnchor), rows.leadingAnchor.constraint(equalTo: flipped.leadingAnchor), rows.widthAnchor.constraint(equalTo: flipped.widthAnchor),
        ])
        return scroll
    }

    private var current: RefactorPlan {
        var result = plan
        chosen.sorted().forEach { result.accept($0) }
        return result
    }

    private func refresh() {
        let now = current, list = now.replacements()
        summary.stringValue = list.isEmpty ? "書き換えるファイルはありません。" : "\(list.count) ファイル・\(list.reduce(0) { $0 + $1.count }) 箇所を書き換えます。後から元に戻せます。"
        let text = NSMutableAttributedString()
        for line in ProjectSearch.diffPreview(list, name: { Refactor.relative($0, to: now.root) ?? $0.lastPathComponent }) {
            let color: NSColor = line.kind == .file ? .labelColor : line.kind == .removed ? .systemRed : .systemGreen
            text.append(NSAttributedString(string: line.text + "\n", attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: line.kind == .file ? .semibold : .regular), .foregroundColor: color]))
        }
        (diff.documentView as? NSTextView)?.textStorage?.setAttributedString(text)
    }

    func show(over window: NSWindow) {
        Self.open.append(self)
        window.beginSheet(sheet) { [weak self] response in
            guard let self else { return }
            Self.open.removeAll { $0 === self }
            if response == .OK { self.onRun?(self.current) }
        }
    }

    @objc private func openClicked(_ sender: NSButton) {
        guard plan.reviews.indices.contains(sender.tag) else { return }
        let item = plan.reviews[sender.tag]
        onOpen?(plan.root.appendingPathComponent(item.path), item.line)
    }

    @objc private func choiceClicked(_ sender: NSButton) {
        if sender.state == .on { chosen.insert(sender.tag) } else { chosen.remove(sender.tag) }
        refresh()
    }

    @objc private func runClicked() { sheet.sheetParent?.endSheet(sheet, returnCode: .OK) }
    @objc private func cancelClicked() { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
}

private final class FlippedClip: NSClipView {
    override var isFlipped: Bool { true }
}

final class RecoverySheet: NSObject {
    private static var open: [RecoverySheet] = []
    private let journal: RefactorTransaction.Journal
    private let folder: URL
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 320), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private let rows = NSStackView()

    init(_ journal: RefactorTransaction.Journal, _ folder: URL) {
        self.journal = journal
        self.folder = folder
        super.init()
        panel.title = L("要復旧") + ": " + journal.title
        panel.isReleasedWhenClosed = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 10
        rows.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = rows
        panel.contentView = scroll
        refresh()
    }

    static func present(_ journal: RefactorTransaction.Journal, _ folder: URL) {
        let sheet = RecoverySheet(journal, folder)
        open.append(sheet)
        sheet.panel.center()
        sheet.panel.makeKeyAndOrderFront(nil)
    }

    private static func label(_ state: RefactorTransaction.ItemState) -> String {
        switch state {
        case .original: return "元に戻っています"
        case .pending: return "まだ戻していません"
        case .changed: return "ほかで変更されたため、上書きしません"
        case .missing: return "ファイルが見つかりません"
        }
    }

    private func refresh() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, item) in journal.items.enumerated() {
            let state = RefactorTransaction.state(item, journal)
            let name = NSTextField(labelWithString: item.path)
            name.lineBreakMode = .byTruncatingMiddle
            name.font = .systemFont(ofSize: 12, weight: .semibold)
            let note = NSTextField(labelWithString: Self.label(state))
            note.textColor = state == .original ? .secondaryLabelColor : .systemOrange
            let buttons = [("再試行", #selector(retry), state == .pending), ("退避した内容を見る", #selector(show(_:)), true),
                           ("別名で横に書き出す", #selector(export(_:)), state != .original)].map { title, action, on -> NSButton in
                let button = NSButton(title: title, target: self, action: action)
                button.tag = index
                button.isEnabled = on
                return button
            }
            let line = NSStackView(views: [note] + buttons)
            let row = NSStackView(views: [name, line])
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 4
            rows.addArrangedSubview(row)
        }
        let finish = NSButton(title: "解決済みにして退避を消す", target: self, action: #selector(finish))
        rows.addArrangedSubview(finish)
        rows.layoutSubtreeIfNeeded()
        rows.frame.size = NSSize(width: max(rows.fittingSize.width, 600), height: rows.fittingSize.height)
    }

    @objc private func retry() {
        _ = RefactorTransaction.revert(journal, folder)
        refresh()
    }

    @objc private func show(_ sender: NSButton) {
        NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent(journal.items[sender.tag].backup)])
    }

    @objc private func export(_ sender: NSButton) {
        do {
            NSWorkspace.shared.activateFileViewerSelecting([try RefactorTransaction.export(journal.items[sender.tag], journal, folder)])
        } catch { NSAlert(error: error).runModal() }
        refresh()
    }

    @objc private func finish() {
        try? FileManager.default.removeItem(at: folder)
        panel.close()
        Self.open.removeAll { $0 === self }
    }
}
