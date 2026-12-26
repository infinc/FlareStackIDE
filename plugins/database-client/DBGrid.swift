import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class DBGridTable: NSTableView {
    var onCopy: (() -> Void)?
    @objc func copy(_ sender: Any?) { onCopy?() }
}

final class DBGrid: NSScrollView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextViewDelegate {
    let table = DBGridTable()
    private(set) var result = DBResult()
    private var titles: [String] = []
    var changed: (Int, Int) -> String?? = { _, _ in nil }
    var canEdit: (Int, Int) -> Bool = { _, _ in false }
    var onEdit: ((Int, Int, String??) -> Void)?
    private var popover: NSPopover?
    private let editor = NSTextView()
    private let nullBox = NSButton(checkboxWithTitle: "NULL", target: nil, action: nil)
    private var editing: (row: Int, column: Int)?

    init() {
        super.init(frame: .zero)
        table.dataSource = self
        table.delegate = self
        table.style = .plain
        table.gridStyleMask = [.solidHorizontalGridLineMask, .solidVerticalGridLineMask]
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsMultipleSelection = true
        table.target = self
        table.doubleAction = #selector(openCell)
        table.onCopy = { [weak self] in self?.copyRows() }
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        documentView = table
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        paint()
    }

    required init?(coder: NSCoder) { fatalError() }

    func paint() {
        table.backgroundColor = Settings.background
        backgroundColor = Settings.background
        table.reloadData()
    }

    func show(_ result: DBResult, types: [String] = []) {
        popover?.close()
        let next = result.columns.enumerated().map { $1.name + "\u{0}" + (types[safe: $0] ?? "") }
        self.result = result
        if next != titles {
            titles = next
            table.tableColumns.forEach(table.removeTableColumn)
            for (index, column) in result.columns.enumerated() {
                let made = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
                made.title = column.name
                made.headerToolTip = types[safe: index]
                let sample = result.rows.prefix(200).map { (String(($0[safe: index]?.display ?? "").prefix(80)) as NSString).size(withAttributes: [.font: Settings.font]).width }.max() ?? 0
                made.width = min(max((column.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).width + 24, sample + 16, 60), 360)
                table.addTableColumn(made)
            }
        }
        table.reloadData()
        if !result.rows.isEmpty { table.scrollRowToVisible(0) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { result.rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { ceil(Settings.fontSize * 1.6) }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, let index = Int(id.rawValue), let value = result.rows[safe: row]?[safe: index] else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField ?? {
            let field = NSTextField(labelWithString: "")
            field.identifier = id
            field.lineBreakMode = .byTruncatingTail
            return field
        }()
        let edit = changed(row, index), shown = edit.map { $0.map(DBValue.text) ?? .null } ?? value
        cell.font = Settings.font.withSize(max(Settings.fontSize - 1, 10))
        cell.stringValue = String(shown.display.prefix(1000)).replacingOccurrences(of: "\n", with: "⏎")
        cell.textColor = shown == .null ? Settings.foreground.withAlphaComponent(0.4) : Settings.foreground
        cell.alignment = result.columns[index].numeric ? .right : .left
        cell.drawsBackground = edit != nil
        cell.backgroundColor = (Settings.accent ?? .controlAccentColor).withAlphaComponent(0.3)
        cell.toolTip = shown.display.count > 40 ? String(shown.display.prefix(2000)) : nil
        return cell
    }

    private var clicked: (Int, Int)? {
        let row = table.clickedRow, column = table.clickedColumn
        guard result.rows.indices.contains(row), let id = table.tableColumns[safe: column].flatMap({ Int($0.identifier.rawValue) }) else { return nil }
        return (row, id)
    }

    @objc private func openCell() {
        guard let (row, column) = clicked else { return }
        open(row, column)
    }

    func open(_ row: Int, _ column: Int) {
        let editable = canEdit(row, column), value = changed(row, column) ?? result.rows[row][column].string
        editing = (row, column)
        editor.string = String((value ?? "").prefix(1_000_000))
        editor.isEditable = editable
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.allowsUndo = true
        editor.delegate = self
        editor.font = Settings.font
        editor.textContainerInset = NSSize(width: 4, height: 4)
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        nullBox.state = value == nil ? .on : .off
        nullBox.isEnabled = editable
        let scroll = NSScrollView()
        scroll.documentView = editor
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        editor.frame = NSRect(x: 0, y: 0, width: 340, height: 100)
        let apply = NSButton(title: "変更する", target: self, action: #selector(applyCell)), close = NSButton(title: editable ? "キャンセル" : "閉じる", target: self, action: #selector(closeCell))
        apply.keyEquivalent = "\r"
        apply.keyEquivalentModifierMask = .command
        apply.isHidden = !editable
        let bar = NSStackView(views: [nullBox, NSView(), close, apply]), all = NSStackView(views: [scroll, bar])
        all.orientation = .vertical
        all.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalToConstant: 360), scroll.heightAnchor.constraint(equalToConstant: 130), bar.widthAnchor.constraint(equalTo: scroll.widthAnchor)])
        let controller = NSViewController()
        controller.view = all
        popover?.close()
        let made = NSPopover()
        made.contentViewController = controller
        made.behavior = .transient
        popover = made
        let shown = table.tableColumns.firstIndex { $0.identifier.rawValue == String(column) } ?? 0
        made.show(relativeTo: table.frameOfCell(atColumn: shown, row: row), of: table, preferredEdge: .maxY)
        editor.window?.makeFirstResponder(editor)
    }

    func textDidChange(_ notification: Notification) { nullBox.state = .off }

    @objc private func applyCell() {
        guard let (row, column) = editing else { return }
        let value: String? = nullBox.state == .on ? nil : editor.string
        popover?.close()
        onEdit?(row, column, .some(value))
    }

    @objc private func closeCell() { popover?.close() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let (row, column) = clicked else { return }
        func add(_ title: String, _ action: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: #selector(runItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            menu.addItem(item)
        }
        add(canEdit(row, column) ? "値を編集…" : "値を表示…") { [weak self] in self?.open(row, column) }
        add("値をコピー") { [weak self] in
            guard let self else { return }
            self.put((self.changed(row, column) ?? self.result.rows[row][column].string) ?? "")
        }
        add("選んだ行をコピー") { [weak self] in self?.copyRows() }
        if canEdit(row, column) {
            menu.addItem(.separator())
            add("NULL にする") { [weak self] in self?.onEdit?(row, column, .some(nil)) }
            if changed(row, column) != nil { add("元の値に戻す") { [weak self] in self?.onEdit?(row, column, nil) } }
        }
    }

    @objc private func runItem(_ sender: NSMenuItem) { (sender.representedObject as? () -> Void)?() }

    private func put(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func copyRows() {
        let rows = table.selectedRowIndexes.compactMap { result.rows[safe: $0] }
        guard !rows.isEmpty else { return }
        put(([result.columns.map(\.name)] + rows.map { $0.map { $0.string ?? "" } }).map { $0.joined(separator: "\t") }.joined(separator: "\n"))
    }
}
