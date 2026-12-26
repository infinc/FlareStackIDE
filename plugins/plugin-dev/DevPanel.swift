import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class DevPanel: NSObject, WindowAddon, CommandProviding, NSTableViewDataSource, NSTableViewDelegate {
    struct Row {
        let file: String
        let line: Int
        let error: Bool
        let message: String
    }

    private weak var editor: EditorWindowController?
    private var button: ToolStripButton!
    private var feed: FeedView?
    private var autoButton: NSButton?
    private let summary = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let log = NSTextView()
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var watched: (folder: URL, digest: String)?
    private var busy = false
    private var submitting = false
    private(set) var rows: [Row] = []

    init(editor: EditorWindowController) {
        self.editor = editor
        super.init()
        button = ToolStripButton(symbol: "wrench.and.screwdriver", tip: "プラグイン開発", target: self, action: #selector(toggleFeed))
        editor.addStripButton(button, id: "plugin-dev")
        observers.append(NotificationCenter.default.addObserver(forName: .pluginDevLog, object: nil, queue: .main) { [weak self] _ in self?.showLog() })
    }

    func detach() {
        timer?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let feed { editor?.removeFeed(feed) }
        feed = nil
        button.removeFromSuperview()
    }

    var commands: [PaletteCommand] {
        guard editor != nil else { return [] }
        return [
            PaletteCommand(id: "plugin-dev.new", title: "プラグイン開発: 新規作成") { [weak self] in self?.create() },
            PaletteCommand(id: "plugin-dev.build", title: "プラグイン開発: ビルドして反映") { [weak self] in self?.buildClicked() },
            PaletteCommand(id: "plugin-dev.check", title: "プラグイン開発: 検証") { [weak self] in self?.checkClicked() },
            PaletteCommand(id: "plugin-dev.submit", title: "プラグイン開発: 申請") { [weak self] in self?.submitClicked() },
        ]
    }

    static func pluginFolder(file: URL?, project: URL?) -> URL? {
        let has = { (url: URL) in FileManager.default.fileExists(atPath: url.appendingPathComponent("plugin.json").path) }
        if let file {
            var current = file.deletingLastPathComponent().standardizedFileURL
            for _ in 0..<6 where current.path != "/" {
                if has(current) { return current }
                if current == project?.standardizedFileURL { break }
                current = current.deletingLastPathComponent()
            }
        }
        return project.flatMap { has($0) ? $0 : nil }
    }

    private var folder: URL? { editor.flatMap { Self.pluginFolder(file: $0.fileURL, project: $0.projectDirectory) } }

    private func requireFolder() -> URL? {
        if let folder { return folder }
        Toasts.post("プラグインのフォルダを開いてください", message: "plugin.json のあるフォルダを開くか、新規作成を使います",
                    actions: [("新規作成", { [weak self] in self?.create() })], in: editor?.window)
        return nil
    }

    private func makeFeed() -> FeedView {
        if let feed { return feed }
        summary.font = .systemFont(ofSize: 11, weight: .medium)
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summary.stringValue = L("「ビルドして反映」で試せます")
        table.addTableColumn(NSTableColumn(identifier: .init("issue")))
        table.headerView = nil
        table.rowHeight = 34
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        let list = NSScrollView()
        list.documentView = table
        list.hasVerticalScroller = true
        log.isEditable = false
        log.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        log.textContainerInset = NSSize(width: 6, height: 6)
        log.isVerticallyResizable = true
        log.autoresizingMask = [.width]
        let output = NSScrollView()
        output.documentView = log
        output.hasVerticalScroller = true
        let left = NSStackView(views: [summary, list])
        left.orientation = .vertical
        left.alignment = .leading
        left.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 0, right: 0)
        list.widthAnchor.constraint(equalTo: left.widthAnchor, constant: -6).isActive = true
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(left)
        split.addArrangedSubview(output)
        left.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        left.widthAnchor.constraint(lessThanOrEqualTo: split.widthAnchor, multiplier: 0.7).isActive = true
        DispatchQueue.main.async { [weak split] in
            guard let split else { return }
            split.window?.contentView?.layoutSubtreeIfNeeded()
            if split.bounds.width > 0 { split.setPosition(split.bounds.width / 2, ofDividerAt: 0) }
        }

        let auto = FeedView.barButton(symbol: "bolt", tip: "保存で自動反映", target: self, action: #selector(toggleAuto))
        autoButton = auto
        let made = FeedView(title: "プラグイン開発", content: split, extras: [
            FeedView.barButton(symbol: "plus.square", tip: "新規作成", target: self, action: #selector(create)),
            FeedView.barButton(symbol: "hammer", tip: "ビルドして反映", target: self, action: #selector(buildClicked)),
            auto,
            FeedView.barButton(symbol: "checkmark.seal", tip: "検証", target: self, action: #selector(checkClicked)),
            FeedView.barButton(symbol: "paperplane", tip: "申請", target: self, action: #selector(submitClicked)),
            FeedView.barButton(symbol: "eject", tip: "開発版を外す", target: self, action: #selector(detachClicked)),
            FeedView.barButton(symbol: "trash", tip: "ログを消す", target: self, action: #selector(clearLog)),
        ])
        made.onRemove = { [weak self, weak made] in if let made { self?.editor?.hideBottom(made) } }
        editor?.addFeed(made, button: button)
        feed = made
        showLog()
        return made
    }

    @objc private func toggleFeed() { editor?.toggleBottom(makeFeed()) }

    private func present() {
        let feed = makeFeed()
        if feed.isHidden { editor?.showBottom(feed) }
    }

    private func show(_ message: String, _ rows: [Row], color: NSColor = .labelColor) {
        summary.stringValue = L(message)
        summary.textColor = color
        summary.toolTip = summary.stringValue
        self.rows = rows
        table.reloadData()
    }

    private func showLog() {
        guard feed != nil else { return }
        let format = DateFormatter()
        format.dateFormat = "HH:mm:ss"
        let text = NSMutableAttributedString()
        for entry in PluginDevLog.entries.suffix(500) {
            text.append(NSAttributedString(string: "\(format.string(from: entry.date)) [\(entry.id)] \(entry.text)\n", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: entry.error ? NSColor.systemRed : NSColor.textColor,
            ]))
        }
        log.textStorage?.setAttributedString(text)
        log.scrollToEndOfDocument(nil)
    }

    @objc private func clearLog() { PluginDevLog.clear() }

    @objc private func create() {
        let kind = NSPopUpButton()
        kind.addItems(withTitles: DevTemplate.allCases.map { L($0.title) })
        let name = NSTextField(string: ""), id = NSTextField(string: ""), author = NSTextField(string: "")
        name.placeholderString = "My Plugin"
        id.placeholderString = L("空欄なら名前から作ります")
        author.placeholderString = L("公開されます")
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: L("種類")), kind], [NSTextField(labelWithString: L("名前")), name],
            [NSTextField(labelWithString: "id"), id], [NSTextField(labelWithString: L("作者名")), author],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        [kind, name, id, author].forEach { $0.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
        let alert = NSAlert()
        alert.messageText = "プラグインを新しく作ります"
        alert.informativeText = "次の画面で、作る場所を選びます"
        alert.accessoryView = grid
        alert.addButton(withTitle: "場所を選ぶ")
        alert.addButton(withTitle: "キャンセル")
        alert.window.initialFirstResponder = name
        guard alert.runModal() == .alertFirstButtonReturn, let template = DevTemplate(rawValue: kind.indexOfSelectedItem) else { return }
        let title = name.stringValue.trimmingCharacters(in: .whitespaces)
        let typed = id.stringValue.trimmingCharacters(in: .whitespaces)
        let identifier = typed.isEmpty ? DevTemplate.suggestedID(title) : typed
        guard !title.isEmpty, PluginLint.isValidID(identifier) else {
            Toasts.post("プラグインを作れません", message: "名前を入れ、id は半角の英小文字・数字・ハイフンで書いてください", in: editor?.window)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("ここに作る")
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let target = parent.appendingPathComponent(identifier)
        do {
            guard !FileManager.default.fileExists(atPath: target.path) else { throw DevSubmit.failure("同じ名前のフォルダがあります: \(identifier)") }
            let writer = author.stringValue.trimmingCharacters(in: .whitespaces)
            try template.write(to: target, id: identifier, name: title, author: writer.isEmpty ? title : writer)
            NSApp.delegate?.application?(NSApp, open: [target])
        } catch {
            Toasts.post("プラグインを作れません", message: error.localizedDescription, in: editor?.window)
        }
    }

    private func relative(_ path: String, _ folder: URL) -> String {
        path.hasPrefix(folder.path + "/") ? String(path.dropFirst(folder.path.count + 1)) : path
    }

    private func rows(_ issues: [PluginLint.Issue], _ folder: URL) -> [Row] {
        issues.sorted { ($0.level == .error ? 0 : 1) < ($1.level == .error ? 0 : 1) }.map {
            Row(file: folder.appendingPathComponent($0.file).path, line: $0.line, error: $0.level == .error, message: $0.message)
        }
    }

    @objc private func buildClicked() {
        guard let folder = requireFolder() else { return }
        if let error = editor?.saveAll() { editor?.showError(error); return }
        present()
        build(folder)
    }

    private func build(_ folder: URL) {
        guard !busy else { return }
        busy = true
        let digest = PluginLint.digest(PluginLint.collect(folder).files)
        show("ビルドしています…", [])
        let kit = PluginStore.folder("plugin-dev")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try DevBuilder.build(folder, kit: kit) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .failure(let error):
                    self.busy = false
                    self.watched = self.watched == nil ? nil : (folder, digest)
                    self.showFailure(error, folder)
                case .success(let output):
                    self.apply(output, folder)
                }
            }
        }
    }

    private func apply(_ output: DevBuilder.Output, _ folder: URL) {
        PluginDev.apply(source: folder, built: output.folder, sourceDigest: output.digest) { [weak self] outcome in
            DevBuilder.discard(output)
            guard let self else { return }
            self.busy = false
            if self.watched != nil { self.watched = (folder, output.digest) }
            let report = PluginLint.check(PluginLint.collect(folder).files)
            let rows = self.rows(report.issues, folder)
            switch outcome {
            case .applied:
                let host = report.native ? "　·　" + L(PluginLint.availability(report.requirement?.version ?? 1)) : ""
                self.show(L("反映しました") + host, rows, color: .systemGreen)
                PluginDevLog.add(report.id, L("反映しました"))
            case .restartNeeded(let message):
                self.show(message, rows, color: .systemOrange)
                Toasts.post("再起動が必要です", message: message, actions: [("再起動", { Updater.relaunch() })], in: self.editor?.window)
            case .cancelled:
                self.show("反映をやめました", rows)
                self.stopAuto()
            case .failed(let message):
                self.show(message, rows, color: .systemRed)
                PluginDevLog.add(report.id, message, error: true)
            }
        }
    }

    @objc private func toggleAuto() {
        if watched != nil { return stopAuto() }
        guard let folder = requireFolder() else { return }
        guard let record = PluginDev.storedRecord(PluginLint.check(PluginLint.collect(folder).files).id), record.scope == .folder,
              record.source == PluginDev.canonical(folder) else {
            Toasts.post("先にフォルダを許可してください", message: "「ビルドして反映」で「このフォルダの今後のビルドも許可」を選ぶと使えます", in: editor?.window)
            return
        }
        watched = (folder, record.sourceDigest)
        autoButton?.contentTintColor = .controlAccentColor
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
    }

    private func stopAuto() {
        timer?.invalidate()
        timer = nil
        watched = nil
        autoButton?.contentTintColor = nil
    }

    private func poll() {
        guard let watched, !busy else { return }
        guard FileManager.default.fileExists(atPath: watched.folder.path) else { return stopAuto() }
        if PluginLint.digest(PluginLint.collect(watched.folder).files) != watched.digest { build(watched.folder) }
    }

    private func check(_ folder: URL) -> (report: PluginLint.Report, files: [PluginLint.File]) {
        let (files, collected) = PluginLint.collect(folder)
        let published = Dictionary(PluginStore.remote.map { ($0.id, $0.version) }, uniquingKeysWith: { a, _ in a })
        return (PluginLint.check(files, published: published, collected: collected), files)
    }

    private func inspect(_ folder: URL, then done: @escaping (PluginLint.Report, [PluginLint.File]) -> Void) {
        let (report, files) = check(folder)
        guard report.errors.isEmpty else { return showCheck(report, folder) }
        guard !busy else { return }
        busy = true
        show("ビルドできるか確かめています…", [])
        let kit = PluginStore.folder("plugin-dev")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { DevBuilder.discard(try DevBuilder.build(folder, kit: kit)) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if case .failure(let error) = result { return self.showFailure(error, folder, "申請できません（ビルドに失敗しました）") }
                let (latest, current) = self.check(folder)
                self.showCheck(latest, folder)
                guard latest.errors.isEmpty else { return }
                let sources = { (list: [PluginLint.File]) in list.filter { $0.path != "plugin.json" }.sorted { $0.path < $1.path }.map(\.data) }
                guard sources(current) == sources(files) else { return self.show("確かめている間にファイルが変わりました。もう一度押してください", [], color: .systemOrange) }
                done(latest, current)
            }
        }
    }

    private func showFailure(_ error: Error, _ folder: URL, _ title: String? = nil) {
        let failure = error as? DevBuilder.Failure
        let message = failure?.message ?? error.localizedDescription
        let rows = (failure?.diagnostics ?? []).map { Row(file: $0.file, line: $0.line, error: $0.error, message: $0.message) }
        show(title ?? message, rows, color: .systemRed)
        PluginDevLog.add(folder.lastPathComponent, failure?.log.isEmpty == false ? failure!.log : message, error: true)
    }

    private func showCheck(_ report: PluginLint.Report, _ folder: URL) {
        let count = report.errors.isEmpty ? L("申請できます（エラー 0 件、警告 \(report.warnings.count) 件）")
            : L("エラー \(report.errors.count) 件、警告 \(report.warnings.count) 件")
        let host = report.native ? "　·　" + L(PluginLint.availability(report.requirement?.version ?? 1)) : ""
        var rows = rows(report.issues, folder)
        rows.append(Row(file: "", line: 1, error: false, message: PluginLint.notice))
        if let cause = report.requirement, cause.version > 1 {
            rows.append(Row(file: folder.appendingPathComponent(cause.file).path, line: cause.line, error: false, message: "必要な本体の版を決めているのは \(cause.name) です"))
        }
        show(count + host, rows, color: report.errors.isEmpty ? .systemGreen : .systemRed)
    }

    @objc private func checkClicked() {
        guard let folder = requireFolder() else { return }
        if let error = editor?.saveAll() { editor?.showError(error); return }
        present()
        inspect(folder) { _, _ in }
    }

    @objc private func detachClicked() {
        guard let folder = requireFolder() else { return }
        stopAuto()
        let id = PluginLint.check(PluginLint.collect(folder).files).id
        PluginDev.detach(id) { [weak self] outcome in
            switch outcome {
            case .failed(let message), .restartNeeded(let message): self?.show(message, [], color: .systemOrange)
            default: self?.show("開発版を外しました", [])
            }
        }
    }

    @objc private func submitClicked() {
        guard !submitting, let folder = requireFolder() else { return }
        if let error = editor?.saveAll() { editor?.showError(error); return }
        present()
        inspect(folder) { [weak self] report, files in self?.submit(report, files) }
    }

    private func submit(_ report: PluginLint.Report, _ files: [PluginLint.File]) {
        guard !submitting else { return }
        let submission: DevSubmission
        do { submission = try DevSubmission(files: files) } catch { return show(error.localizedDescription, [], color: .systemRed) }
        submitting = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let token = GitHub.token()
            Task { @MainActor in
                guard let self else { return }
                defer { self.submitting = false }
                guard let token else {
                    Toasts.post("GitHub と連携していません", message: "設定の GitHub で連携してから申請してください", in: self.editor?.window)
                    return
                }
                let client = DevSubmit(token: token)
                do {
                    let account = try await client.account()
                    guard self.confirm(submission, account: account, warnings: report.warnings.count) else { return }
                    let url = try await client.submit(submission, account: account) { text in
                        DispatchQueue.main.async { self.summary.stringValue = L(text) }
                    }
                    self.show("申請しました。確認と公開は管理者が行います", [], color: .systemGreen)
                    Toasts.post("申請しました", message: url.absoluteString, actions: [("Pull Request を開く", { NSWorkspace.shared.open(url) })], in: self.editor?.window)
                } catch {
                    self.show(error.localizedDescription, [], color: .systemRed)
                    Toasts.post("申請できませんでした", message: error.localizedDescription, in: self.editor?.window)
                }
            }
        }
    }

    private func confirm(_ submission: DevSubmission, account: String, warnings: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = "\(submission.name) v\(submission.version) を申請しますか？"
        alert.informativeText = [
            "送り先: \(DevSubmission.owner)/\(DevSubmission.repository) の Pull Request",
            "GitHub アカウント: \(account)",
            "次の \(submission.files.count) ファイルの内容とアカウント名が公開されます。個人情報や秘密の値がないか確かめてください。",
            "検証の警告: \(warnings) 件",
        ].joined(separator: "\n")
        let preview = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 280))
        preview.string = submission.title + "\n\n" + submission.body + "\n\n" + submission.preview
        preview.isEditable = false
        preview.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        let scroll = NSScrollView(frame: preview.frame)
        scroll.documentView = preview
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        alert.accessoryView = scroll
        alert.addButton(withTitle: "公開して申請する")
        alert.addButton(withTitle: "キャンセル")
        alert.buttons[0].keyEquivalent = ""
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func rowClicked() { openRow(table.clickedRow) }

    func openRow(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        let row = rows[index]
        guard !row.file.isEmpty, FileManager.default.fileExists(atPath: row.file) else { return }
        editor?.openLocation(URL(fileURLWithPath: row.file), line: row.line, column: nil)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row]
        let message = NSTextField(labelWithString: L(item.message))
        message.font = .systemFont(ofSize: 11)
        message.textColor = item.error ? .systemRed : .labelColor
        message.lineBreakMode = .byTruncatingTail
        message.toolTip = message.stringValue
        let place = NSTextField(labelWithString: item.file.isEmpty ? "" : "\((item.file as NSString).lastPathComponent):\(item.line)")
        place.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        place.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [message, place])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        return stack
    }
}
