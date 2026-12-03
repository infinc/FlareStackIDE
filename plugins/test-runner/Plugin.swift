import AppKit
@testable import FlareStackIDE

final class TestRunnerPlugin: NativePlugin {
    let id = "test-runner"
    func windowAddon(for editor: EditorWindowController) -> WindowAddon? { TestRunnerAddon(editor: editor) }
}

final class TestRunnerAddon: NSObject, WindowAddon, CommandProviding, NSTableViewDataSource, NSTableViewDelegate {
    private weak var editor: EditorWindowController?
    private var button: ToolStripButton!
    private var feed: FeedView?
    private let output = NSTextView()
    private let table = NSTableView()
    private let summary = NSTextField(labelWithString: "")
    private var process: Process?
    private var buffer = ""
    private var failures: [TestFailure] = []
    private var last: (framework: TestFramework, file: String?)?

    init(editor: EditorWindowController) {
        self.editor = editor
        super.init()
        button = ToolStripButton(symbol: "checkmark.diamond", tip: "テスト", target: self, action: #selector(toggleFeed))
        editor.addStripButton(button, id: "test-runner")
    }

    var commands: [PaletteCommand] {
        guard editor != nil else { return [] }
        var list = [PaletteCommand(id: "test.all", title: "テスト: すべて実行") { [weak self] in self?.run(file: nil) }]
        if editor?.fileURL != nil {
            list.append(PaletteCommand(id: "test.file", title: "テスト: このファイルを実行") { [weak self] in self?.runCurrentFile() })
        }
        if !failures.isEmpty {
            list.append(PaletteCommand(id: "test.next", title: "テスト: 次の失敗へ移動") { [weak self] in self?.nextFailure() })
        }
        return list
    }

    private var root: URL? { editor?.baseDirectory }

    private func makeFeed() -> FeedView {
        if let feed { return feed }
        output.isEditable = false
        output.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        output.textContainerInset = NSSize(width: 6, height: 6)
        output.isVerticallyResizable = true
        output.autoresizingMask = [.width]
        let outputScroll = NSScrollView()
        outputScroll.documentView = output
        outputScroll.hasVerticalScroller = true

        let column = NSTableColumn(identifier: .init("failure"))
        column.title = "失敗"
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 34
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(failureClicked)
        let tableScroll = NSScrollView()
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true

        summary.font = .systemFont(ofSize: 11, weight: .medium)
        summary.lineBreakMode = .byTruncatingTail
        let left = NSStackView(views: [summary, tableScroll])
        left.orientation = .vertical
        left.alignment = .leading
        left.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 0, right: 0)
        tableScroll.widthAnchor.constraint(equalTo: left.widthAnchor, constant: -6).isActive = true

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(left)
        split.addArrangedSubview(outputScroll)
        left.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        left.widthAnchor.constraint(lessThanOrEqualTo: split.widthAnchor, multiplier: 0.5).isActive = true

        let all = FeedView.barButton(symbol: "play.fill", tip: "すべて実行", target: self, action: #selector(runAll))
        let file = FeedView.barButton(symbol: "doc.text", tip: "このファイルを実行", target: self, action: #selector(runCurrentFile))
        let again = FeedView.barButton(symbol: "arrow.clockwise", tip: "再実行", target: self, action: #selector(rerun))
        let stop = FeedView.barButton(symbol: "stop.fill", tip: "停止", target: self, action: #selector(stop))
        let made = FeedView(title: "テスト", content: split, extras: [all, file, again, stop])
        made.onRemove = { [weak self, weak made] in
            guard let made else { return }
            self?.editor?.hideBottom(made)
        }
        editor?.addFeed(made, button: button)
        feed = made
        return made
    }

    @objc private func toggleFeed() {
        guard let editor else { return }
        let feed = makeFeed()
        if feed.isHidden && process == nil && last == nil { return run(file: nil) }
        editor.toggleBottom(feed)
    }

    @objc private func runAll() { run(file: nil) }

    @objc private func runCurrentFile() {
        guard let editor, let url = editor.fileURL else { return }
        run(file: editor.relativePath(url))
    }

    @objc private func rerun() { run(file: last?.file) }

    private func run(file: String?) {
        guard let editor, let root else { return }
        guard let framework = TestFramework.detect(in: root) else {
            _ = Toasts.post("テストの種類がわかりません", message: "Package.swift・go.mod・Cargo.toml・pytest の設定・package.json の test スクリプトのどれかが必要です", in: editor.window)
            return
        }
        if let error = editor.saveAll() { return editor.showError(error) }
        stopProcess()
        last = (framework, file)
        failures = []
        table.reloadData()
        buffer = ""
        let command = framework.command(file: file)
        let feed = makeFeed()
        feed.title = "テスト: \(framework.name)"
        output.string = "$ \(command)\n"
        summary.stringValue = L("実行中…")
        if feed.isHidden { editor.showBottom(feed) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = root
        var environment = ProcessInfo.processInfo.environment
        environment["NO_COLOR"] = "1"
        environment["TERM"] = "dumb"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { self?.append(text) }
        }
        process.terminationHandler = { [weak self, weak process] _ in
            let status = process?.terminationStatus ?? -1
            DispatchQueue.main.async {
                pipe.fileHandleForReading.readabilityHandler = nil
                if let rest = try? pipe.fileHandleForReading.readToEnd(), !rest.isEmpty { self?.append(String(decoding: rest, as: UTF8.self)) }
                self?.finish(status: status, process: process)
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            summary.stringValue = L("起動できませんでした")
            append(error.localizedDescription + "\n")
        }
    }

    private func append(_ text: String) {
        buffer += text
        let atEnd = output.visibleRect.maxY >= output.bounds.maxY - 20
        output.textStorage?.append(NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.textColor,
        ]))
        if atEnd { output.scrollToEndOfDocument(nil) }
    }

    private func finish(status: Int32, process finished: Process?) {
        guard let finished, finished === process else { return }
        process = nil
        guard let root else { return }
        failures = TestOutput.failures(in: buffer, root: root)
        table.reloadData()
        if status == 0 {
            summary.stringValue = L("すべて成功")
            summary.textColor = .systemGreen
        } else {
            summary.stringValue = failures.isEmpty ? L("失敗（終了コード \(status)）") : L("失敗 \(failures.count) 件")
            summary.textColor = .systemRed
        }
        if let feed, feed.isHidden || feed.window == nil {
            _ = Toasts.post(status == 0 ? "テストがすべて成功しました" : "テストが失敗しました", message: last?.framework.name,
                            actions: [("テストフィードを開く", { [weak self] in if let feed = self?.feed { self?.editor?.showBottom(feed) } })],
                            in: editor?.window)
        }
    }

    @objc private func stop() {
        guard process != nil else { return }
        stopProcess()
        summary.stringValue = L("停止しました")
        summary.textColor = .secondaryLabelColor
    }

    private func stopProcess() {
        guard let process else { return }
        self.process = nil
        if process.isRunning { process.terminate() }
    }

    private func open(_ failure: TestFailure) {
        editor?.openLocation(URL(fileURLWithPath: failure.file), line: failure.line, column: failure.column)
    }

    @objc private func failureClicked() {
        guard failures.indices.contains(table.clickedRow) else { return }
        open(failures[table.clickedRow])
    }

    private func nextFailure() {
        guard !failures.isEmpty else { return }
        let next = (table.selectedRow + 1) % failures.count
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
        open(failures[next])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { failures.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard failures.indices.contains(row), let root else { return nil }
        let failure = failures[row]
        let path = failure.file.hasPrefix(root.path + "/") ? String(failure.file.dropFirst(root.path.count + 1)) : failure.file
        let location = NSTextField(labelWithString: "\(path):\(failure.line)")
        location.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        location.lineBreakMode = .byTruncatingHead
        let message = NSTextField(labelWithString: failure.message)
        message.font = .systemFont(ofSize: 11)
        message.textColor = .secondaryLabelColor
        message.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [location, message])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        return stack
    }

    func detach() {
        stopProcess()
        if let feed { editor?.removeFeed(feed) }
        feed = nil
        button.removeFromSuperview()
    }
}

@_cdecl("flarestack_plugin_load")
public func flarestackPluginLoad() { NativePlugins.register(TestRunnerPlugin()) }
