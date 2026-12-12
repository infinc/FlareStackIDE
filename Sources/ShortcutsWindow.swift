import AppKit

final class ShortcutsWindow: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    struct Row {
        let title: String
        let keys: String
        let source: String
        let perform: (() -> Void)?
        var menuTitle: String? = nil
        var assignable: (plugin: String, id: String)? = nil
    }

    static let shared = ShortcutsWindow()
    private static let keyMarks = CharacterSet(charactersIn: "⌘⌥⌃⇧↩⇥")
    private static let functionKey = try! NSRegularExpression(pattern: #"(^|[^A-Za-z])F\d{1,2}\b"#)

    private let field = NSSearchField()
    private let table = NSTableView()
    private var all: [Row] = []
    private var shown: [Row] = []
    private var commands: [PaletteCommand] = []
    private let showUnbound = NSButton(checkboxWithTitle: "キーのない操作も表示", target: nil, action: nil)
    private let change = NSButton(title: "キーを変更…", target: nil, action: nil)
    private let reset = NSButton(title: "既定に戻す", target: nil, action: nil)
    private let hint = NSTextField(labelWithString: "")
    private var monitor: Any?
    private var recording: Row?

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

    static func rows(from commands: [PaletteCommand], unbound: Bool = false) -> [Row] {
        var seen: Set<String> = []
        var rows: [Row] = []
        if let palette = CommandPalette.menuItem {
            rows.append(Row(title: "コマンドパレット", keys: CommandPalette.shortcutLabel(palette), source: "メニュー", perform: nil))
        }
        rows.append(Row(title: "プロジェクト内を検索", keys: "⇧ を2回", source: appName, perform: nil))
        rows.append(Row(title: "ターミナル: スクロールバックを検索", keys: "⌘F（Enter で前、⇧Enter で次）", source: appName, perform: nil))
        rows.append(Row(title: "ターミナル: path:line のファイルを開く", keys: "⌘クリック", source: appName, perform: nil))
        let menuTitles = Set(MenuKeys.items().map(\.title))
        for command in commands where (isShortcut(command.detail) || (unbound && command.id.hasPrefix("menu."))) && seen.insert(command.id).inserted {
            let title = command.id.hasPrefix("menu.") ? String(command.id.dropFirst(5)) : nil
            rows.append(Row(title: command.title, keys: command.detail, source: source(command.id), perform: command.perform,
                            menuTitle: title.flatMap { menuTitles.contains($0) ? $0 : nil }))
        }
        for action in KeyBindingAction.allCases {
            let label = KeyBindings.binding(for: action)?.label ?? "未設定"
            guard unbound || label != "未設定" else { continue }
            rows.append(Row(title: action.title, keys: label, source: appName, perform: nil, assignable: (KeyBindings.owner, action.rawValue)))
        }
        for (plugin, item) in PluginShortcuts.all() where plugin != KeyBindings.retiredPlugin && (unbound || item.label != "未設定") {
            let name = PluginStore.installed(plugin)?.name ?? appName
            rows.append(Row(title: item.title, keys: item.label, source: name, perform: nil, assignable: (plugin, item.id)))
        }
        return rows
    }

    private static func source(_ id: String) -> String {
        if id.hasPrefix("menu.") { return "メニュー" }
        let prefix = String(id.prefix { $0 != "." })
        return PluginStore.installed(prefix)?.name ?? appName
    }

    func show(commands: [PaletteCommand]) {
        MenuKeys.apply()
        self.commands = commands
        reload()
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

        showUnbound.target = self
        showUnbound.action = #selector(reload)
        change.target = self
        change.action = #selector(changeClicked)
        reset.target = self
        reset.action = #selector(resetClicked)
        [showUnbound, change, reset].forEach { $0.controlSize = .small }
        let buttons = NSStackView(views: [showUnbound, NSView(), change, reset])
        buttons.translatesAutoresizingMaskIntoConstraints = false
        setHint()
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.translatesAutoresizingMaskIntoConstraints = false

        [field, scroll, buttons, hint].forEach(content.addSubview)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            buttons.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            hint.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 6),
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

    @objc private func reload() {
        let selected = shown.indices.contains(table.selectedRow) ? shown[table.selectedRow].title : nil
        all = Self.rows(from: commands, unbound: showUnbound.state == .on)
        filter()
        if let selected, let index = shown.firstIndex(where: { $0.title == selected }) {
            table.selectRowIndexes([index], byExtendingSelection: false)
        }
        updateButtons()
    }

    private var selectedRow: Row? { shown.indices.contains(table.selectedRow) ? shown[table.selectedRow] : nil }

    private func setHint(_ text: String? = nil) {
        hint.stringValue = text ?? "ダブルクリックで実行、「キーを変更…」で割り当て直します。プラグインのキーは、インストールして編集画面で使えるものだけを表示します"
    }

    private func updateButtons() {
        let row = selectedRow
        change.isEnabled = row?.menuTitle != nil || row?.assignable != nil
        reset.isEnabled = row?.menuTitle.map(MenuKeys.isOverridden) == true || (row?.assignable != nil && row?.keys != "未設定")
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        stopRecording()
        updateButtons()
    }

    @objc private func changeClicked() {
        guard let row = selectedRow, row.menuTitle != nil || row.assignable != nil else { return }
        stopRecording()
        recording = row
        setHint("「\(L10n.translate(row.title))」に割り当てるキーを押してください（⌘・⌃・⌥ のどれかを含めるか、F1〜F15）。esc で取り消し")
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording != nil, event.window === self.window else { return event }
            self.record(event)
            return nil
        }
    }

    private func record(_ event: NSEvent) {
        guard let row = recording else { return }
        let flags = event.modifierFlags.intersection(KeyRecorder.mask)
        if event.keyCode == 53, flags.isEmpty { return stopRecording() }
        let name = KeyRecorder.keyName(event)
        guard KeyRecorder.accepts(event), let key = KeyRecorder.keyEquivalent(name) else { return NSSound.beep() }
        if let title = row.menuTitle {
            if let other = MenuKeys.conflict(key: key, modifiers: flags.rawValue, except: title) {
                NSSound.beep()
                return setHint("そのキーは「\(L10n.translate(other))」で使われています。別のキーを押してください")
            }
            MenuKeys.set(title, key: key, modifiers: flags.rawValue)
        } else if let target = row.assignable, target.plugin == KeyBindings.owner, let action = KeyBindingAction(rawValue: target.id) {
            if let other = KeyBindings.conflict(keyCode: event.keyCode, modifiers: flags.rawValue, except: action) {
                NSSound.beep()
                return setHint("そのキーは「\(L10n.translate(other.title))」で使われています。別のキーを押してください")
            }
            KeyBindings.assign(action, keyCode: event.keyCode, modifiers: flags.rawValue, key: name)
        } else if let target = row.assignable {
            PluginShortcuts.set(plugin: target.plugin, id: target.id, keyCode: event.keyCode, modifiers: flags.rawValue, key: name)
        }
        finishRecording()
    }

    @objc private func resetClicked() {
        guard let row = selectedRow else { return }
        stopRecording()
        if let title = row.menuTitle {
            MenuKeys.reset(title)
        } else if let target = row.assignable, target.plugin == KeyBindings.owner, let action = KeyBindingAction(rawValue: target.id) {
            KeyBindings.assign(action, keyCode: nil, modifiers: 0, key: "")
        } else if let target = row.assignable {
            PluginShortcuts.set(plugin: target.plugin, id: target.id, keyCode: nil, modifiers: 0, key: "")
        }
        finishRecording()
    }

    private func finishRecording() {
        stopRecording()
        if let editor = NSApp.orderedWindows.lazy.compactMap({ $0.windowController as? EditorWindowController }).first {
            commands = editor.paletteCommands
        }
        reload()
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        setHint()
    }

    func windowWillClose(_ notification: Notification) { stopRecording() }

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
