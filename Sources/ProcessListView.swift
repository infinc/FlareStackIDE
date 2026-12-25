import AppKit

final class ProcessOpener: NSObject {
    @objc func showClicked(_ sender: Any?) {
        Popups.show("processes", title: "プロセスの一覧", over: NSApp.keyWindow) { ProcessListView() }
    }
}

final class ProcessListView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    static let opener = ProcessOpener()
    static var confirm: ((ProcessSnapshot) -> Bool)?

    private let kind = NSSegmentedControl(labels: [L("自分で実行したもの"), L("内部の処理")], trackingMode: .selectOne, target: nil, action: nil)
    private let table = NSTableView()
    private let log = NSTextView()
    private let stopButton = NSButton(title: L("停止"), target: nil, action: nil)
    private(set) var rows: [ProcessSnapshot] = []
    private var chosen: Int?
    private var timer: Timer?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 460))
        kind.selectedSegment = 0
        kind.target = self
        kind.action = #selector(reload)
        for (id, title, width) in [("title", L("名前"), 130), ("state", L("状態"), 130), ("time", L("時間"), 70), ("command", L("コマンド"), 280)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = CGFloat(width)
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 20
        table.style = .inset
        let list = NSScrollView(), output = NSTextView.scrollableTextView()
        list.documentView = table
        list.hasVerticalScroller = true
        list.borderType = .bezelBorder
        output.borderType = .bezelBorder
        output.documentView = log
        log.isEditable = false
        log.autoresizingMask = [.width]
        log.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        log.setAccessibilityLabel(L("ログ"))
        stopButton.bezelStyle = .rounded
        stopButton.target = self
        stopButton.action = #selector(stopClicked)
        let note = NSTextField(labelWithString: L("ログは保存も送信もしません。伏せ字にできない秘密が残ることがあります。"))
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        for view in [kind, list, output, stopButton, note] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 560), heightAnchor.constraint(greaterThanOrEqualToConstant: 380),
            kind.topAnchor.constraint(equalTo: topAnchor, constant: 14), kind.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stopButton.centerYAnchor.constraint(equalTo: kind.centerYAnchor), stopButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            list.topAnchor.constraint(equalTo: kind.bottomAnchor, constant: 10), list.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            list.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16), list.heightAnchor.constraint(equalTo: output.heightAnchor),
            output.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 10), output.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            output.trailingAnchor.constraint(equalTo: list.trailingAnchor), note.topAnchor.constraint(equalTo: output.bottomAnchor, constant: 8),
            note.leadingAnchor.constraint(equalTo: list.leadingAnchor), note.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .processesChanged, object: nil)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = window == nil ? nil : Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        guard rows.contains(where: { $0.ended == nil }) else { return }
        table.reloadData(forRowIndexes: IndexSet(rows.indices), columnIndexes: [2])
        showLog()
    }

    @objc func reload() {
        let wanted: ProcessKind = kind.selectedSegment == 0 ? .user : .background
        rows = ProcessCenter.shared.snapshots.filter { $0.kind == wanted }
        table.reloadData()
        if let index = rows.firstIndex(where: { $0.id == chosen }) { table.selectRowIndexes([index], byExtendingSelection: false) }
        update()
    }

    private var selected: ProcessSnapshot? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    private func update() {
        stopButton.isEnabled = selected?.state == .running
        showLog()
    }

    private func showLog() {
        let text = selected.map { ProcessCenter.shared.log($0.id) } ?? ""
        guard log.string != text else { return }
        let atEnd = log.visibleRect.maxY >= log.bounds.maxY - 20
        log.string = text
        if atEnd { log.scrollToEndOfDocument(nil) }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if let selected { chosen = selected.id }
        update()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    private func state(_ item: ProcessSnapshot) -> String {
        switch item.state {
        case .starting: return L("起動中")
        case .running: return L("実行中")
        case .stopping: return L("停止しています")
        case .ended(let end): return end.title
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row], text: String
        switch tableColumn?.identifier.rawValue {
        case "title": text = item.title
        case "state": text = state(item)
        case "time":
            let seconds = Int((item.ended ?? Date()).timeIntervalSince(item.started))
            text = String(format: "%d:%02d", seconds / 60, seconds % 60)
        default: text = item.command
        }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        return label
    }

    private func confirmed(_ item: ProcessSnapshot) -> Bool {
        if let confirm = Self.confirm { return confirm(item) }
        let alert = NSAlert()
        alert.messageText = L("「\(item.title)」を停止しますか？")
        alert.informativeText = L("実行中の処理と、そこから起動した処理を終了します。") + "\n" + item.command
        alert.addButton(withTitle: L("停止"))
        alert.addButton(withTitle: L("キャンセル"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func stopClicked() {
        guard let item = selected, item.state == .running, item.kind == .background || confirmed(item) else { return }
        ProcessCenter.shared.stop(item.id)
    }
}
