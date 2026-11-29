import AppKit

final class ShortcutsWindow: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    struct Row {
        let title: String
        let keys: String
        let source: String
        let perform: (() -> Void)?
    }

    static let shared = ShortcutsWindow()
    private static let keyMarks = CharacterSet(charactersIn: "⌘⌥⌃⇧↩⇥")
    private static let functionKey = try! NSRegularExpression(pattern: #"(^|[^A-Za-z])F\d{1,2}\b"#)

    private let field = NSSearchField()
    private let table = NSTableView()
    private var all: [Row] = []
    private var shown: [Row] = []

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "キーボードショートカット"
        window.minSize = NSSize(width: 440, height: 300)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    static func isShortcut(_ detail: String) -> Bool {
        guard !detail.isEmpty else { return false }
        if detail.unicodeScalars.contains(where: keyMarks.contains) { return true }
        return functionKey.firstMatch(in: detail, range: NSRange(location: 0, length: (detail as NSString).length)) != nil
    }

    static func rows(from commands: [PaletteCommand]) -> [Row] {
        var seen: Set<String> = []
        var rows: [Row] = []
        if let palette = CommandPalette.menuItem {
            rows.append(Row(title: "コマンドパレット", keys: CommandPalette.shortcutLabel(palette), source: "メニュー", perform: nil))
        }
        rows.append(Row(title: "プロジェクト内を検索", keys: "⇧ を2回", source: appName, perform: nil))
        rows.append(Row(title: "ターミナル: スクロールバックを検索", keys: "⌘F（Enter で前、⇧Enter で次）", source: appName, perform: nil))
        rows.append(Row(title: "ターミナル: path:line のファイルを開く", keys: "⌘クリック", source: appName, perform: nil))
        for command in commands where isShortcut(command.detail) && seen.insert(command.id).inserted {
            rows.append(Row(title: command.title, keys: command.detail, source: source(command.id), perform: command.perform))
        }
        return rows
    }

    private static func source(_ id: String) -> String {
        if id.hasPrefix("menu.") { return "メニュー" }
        let prefix = String(id.prefix { $0 != "." })
        return PluginStore.installed(prefix)?.name ?? appName
    }

    func show(commands: [PaletteCommand]) {
        all = Self.rows(from: commands)
        filter()
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeFirstResponder(field)
    }

    private func build() {
        guard let content = window?.contentView else { return }
        field.placeholderString = "操作・キー・プラグインで絞り込む"
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false

        for (id, title, width) in [("title", "操作", 300.0), ("keys", "キー", 150.0), ("source", "場所", 130.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            column.minWidth = 80
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 24
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(rowDoubleClicked)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let hint = NSTextField(labelWithString: "行をダブルクリックすると実行します。プラグインのキーは、インストールして編集画面で使えるものだけを表示します")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.translatesAutoresizingMaskIntoConstraints = false

        [field, scroll, hint].forEach(content.addSubview)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            hint.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            hint.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            hint.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
    }

    private func filter() {
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            shown = all
        } else {
            shown = all.compactMap { row -> (Row, Int)? in
                let text = [row.title, L10n.translate(row.title), row.keys, row.source].joined(separator: " ")
                return CommandPalette.score(text, query).map { (row, $0) }
            }.sorted { $0.1 > $1.1 }.map(\.0)
        }
        table.reloadData()
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    @objc private func rowDoubleClicked() {
        guard shown.indices.contains(table.clickedRow), let perform = shown[table.clickedRow].perform else { return }
        perform()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue, shown.indices.contains(row) else { return nil }
        let item = shown[row]
        let label = NSTextField(labelWithString: id == "keys" ? item.keys : id == "source" ? item.source : item.title)
        label.lineBreakMode = .byTruncatingTail
        if id == "keys" { label.font = .monospacedSystemFont(ofSize: 12, weight: .medium) }
        if id == "source" { label.textColor = .secondaryLabelColor }
        return label
    }
}

extension EditorWindowController {
    @objc func showShortcuts(_ sender: Any?) {
        ShortcutsWindow.shared.show(commands: paletteCommands)
    }
}
