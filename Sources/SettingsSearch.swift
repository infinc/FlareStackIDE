import AppKit

enum SettingsIndex {
    struct Entry {
        let title: String
        let tab: String
        let anchor: String
        var keywords = ""
        var plugin: String?
        var key: String?
    }

    static func currentValue(_ entry: Entry) -> String? {
        guard let key = entry.key, let value = UserDefaults.standard.object(forKey: key) else { return nil }
        switch value {
        case let flag as Bool where CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(): return flag ? "オン" : "オフ"
        case let number as NSNumber: return NumberFormatter.localizedString(from: number, number: .decimal)
        case let text as String: return text.isEmpty ? "（空）" : text
        default: return "変更あり"
        }
    }

    static func identifier(_ anchor: String) -> NSUserInterfaceItemIdentifier { .init("setting." + anchor) }

    static let core: [Entry] = [
        Entry(title: "背景色の場所", tab: "背景色", anchor: "場所", keywords: "背景 色 カラー テーマ エディタ ツリー ターミナル background color theme surface"),
        Entry(title: "背景色", tab: "背景色", anchor: "色", keywords: "RGB 16進数 hex color background"),
        Entry(title: "背景色をシステム既定に戻す", tab: "背景色", anchor: "システム既定に戻す", keywords: "リセット reset default"),
        Entry(title: "全画面のとき壁紙を背景に表示する", tab: "背景色", anchor: "全画面のとき壁紙を背景に表示する", keywords: "フルスクリーン 透明化 デスクトップ 背景 full screen wallpaper transparency", key: "Surface.FullScreenWallpaper"),
        Entry(title: "全画面の背景の画像を選ぶ", tab: "背景色", anchor: "画像を選ぶ…", keywords: "壁紙 写真 全画面 フルスクリーン wallpaper image picture photo full screen"),
        Entry(title: "アクセント色を使う", tab: "背景色", anchor: "アクセント色を使う", keywords: "アクセント 強調 色 ボタン accent highlight color", key: "Accent.Enabled"),
        Entry(title: "アクセント色をテーマに合わせる", tab: "背景色", anchor: "テーマに合わせる", keywords: "アクセント テーマ accent theme"),
        Entry(title: "フォント", tab: "フォント", anchor: "フォント", keywords: "書体 等幅 font typeface", key: "Editor.Font"),
        Entry(title: "フォントサイズ", tab: "フォント", anchor: "フォントサイズ", keywords: "文字の大きさ pt size", key: "Editor.FontSize"),
        Entry(title: "文字色", tab: "フォント", anchor: "文字色", keywords: "文字 色 foreground text color", key: "Editor.Foreground"),
        Entry(title: "行間", tab: "フォント", anchor: "行間", keywords: "行の高さ line spacing height", key: "Editor.LineSpacing"),
        Entry(title: "行を折り返す", tab: "フォント", anchor: "行を折り返す", keywords: "折り返し wrap", key: "Editor.Wrap"),
        Entry(title: "通知の表示時間", tab: "通知", anchor: "表示時間", keywords: "トースト 秒 toast notification duration", key: "Toast.Duration"),
        Entry(title: "通知の大きさ", tab: "通知", anchor: "大きさ", keywords: "トースト toast notification size", key: "Toast.Size"),
        Entry(title: "テスト通知を表示", tab: "通知", anchor: "テスト通知を表示", keywords: "トースト toast test"),
        Entry(title: "クラッシュの自動報告", tab: "通知", anchor: "クラッシュ報告", keywords: "クラッシュ 報告 Issue GitHub crash report", key: "CrashReport.Auto"),
        Entry(title: "ターミナルのカーソルの形", tab: "ターミナル", anchor: "カーソルの形", keywords: "四角 棒線 cursor terminal", key: "Terminal.CursorBar"),
        Entry(title: "ターミナルのカーソルを点滅させる", tab: "ターミナル", anchor: "カーソルを点滅させる", keywords: "点滅 cursor blink terminal", key: "Terminal.CursorBlink"),
        Entry(title: "上のバーの太さ", tab: "大タブ", anchor: "上のバーの太さ", keywords: "大タブ 高さ ツールバー toolbar height", key: "BigTab.Height"),
        Entry(title: "左のアイコン列の幅", tab: "大タブ", anchor: "左のアイコン列の幅", keywords: "大タブ アイコン 幅 サイドバー sidebar width", key: "BigTab.Width"),
        Entry(title: "ボタンの配置を元に戻す", tab: "大タブ", anchor: "ボタンの配置", keywords: "大タブ アイコン 並び 移動 リセット button layout reset"),
        Entry(title: "表示の言語", tab: "言語", anchor: "表示の言語", keywords: "English 英語 日本語 language"),
        Entry(title: "すべて初期値に戻す", tab: "", anchor: "すべて初期値に戻す", keywords: "リセット reset"),
    ]

    static var plugins: [Entry] {
        PluginStore.installedIDs.compactMap(PluginStore.installed).flatMap { info -> [Entry] in
            let settings = info.settings ?? []
            var entries = settings.map {
                Entry(title: $0.title, tab: info.name, anchor: "plugin.\(info.id).\($0.key)", keywords: "\(info.id) \(info.name)", plugin: info.id, key: "Plugin.\(info.id).\($0.key)")
            }
            if settings.isEmpty, NativePlugins.plugin(info.id) is PluginSettingsProviding {
                entries.append(Entry(title: "\(info.name) の設定", tab: info.name, anchor: "", keywords: info.id, plugin: info.id))
            }
            return entries
        }
    }

    static func search(_ query: String) -> [Entry] {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return [] }
        return (core + plugins).compactMap { entry -> (Entry, Int)? in
            let text = [entry.title, L10n.translate(entry.title), entry.tab, L10n.translate(entry.tab), entry.keywords].joined(separator: " ")
            return CommandPalette.score(text, words).map { (entry, $0 + (entry.plugin == nil ? 50 : 0)) }
        }.sorted { $0.1 > $1.1 }.prefix(30).map(\.0)
    }

    static func find(_ anchor: String, in root: NSView?) -> NSView? {
        guard let root, !anchor.isEmpty else { return nil }
        if root.identifier == identifier(anchor) { return root }
        return root.subviews.lazy.compactMap { find(anchor, in: $0) }.first
    }

    static func flash(_ view: NSView) {
        view.wantsLayer = true
        view.layer?.cornerRadius = 4
        view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.4
                view.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }

    static func openPlugin(_ entry: Entry, over window: NSWindow?) {
        guard let id = entry.plugin, let info = PluginStore.installed(id) else { return }
        Popups.show("plugin-settings-\(id)", title: "\(info.name) の設定", over: window) { PluginSettingsView(id: id) }
        DispatchQueue.main.async {
            for window in NSApp.windows where window.isVisible {
                if let view = find(entry.anchor, in: window.contentView) { return flash(view) }
            }
        }
    }
}

final class SettingsSearchBox: NSView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let field = NSSearchField()
    var onPick: ((SettingsIndex.Entry) -> Void)?
    private let list = NSTableView()
    private let scroll = NSScrollView()
    private var results: [SettingsIndex.Entry] = []
    private weak var overlayHost: NSView?

    init(overlayIn host: NSView) {
        overlayHost = host
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        field.placeholderString = "設定を検索"
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: topAnchor),
            field.bottomAnchor.constraint(equalTo: bottomAnchor),
            field.leadingAnchor.constraint(equalTo: leadingAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor),
            widthAnchor.constraint(equalToConstant: 220),
        ])

        for (id, width) in [("title", 260.0), ("tab", 150.0), ("value", 170.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.width = width
            list.addTableColumn(column)
        }
        list.headerView = nil
        list.rowHeight = 24
        list.dataSource = self
        list.delegate = self
        list.target = self
        list.action = #selector(rowClicked)
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 6
        scroll.isHidden = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(scroll, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: host.topAnchor, constant: 44),
            scroll.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 24),
            scroll.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -24),
            scroll.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -52),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func controlTextDidChange(_ obj: Notification) {
        results = SettingsIndex.search(field.stringValue)
        list.reloadData()
        scroll.isHidden = field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        if !results.isEmpty { list.selectRowIndexes([0], byExtendingSelection: false) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): pick(list.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)): clear()
        default: return false
        }
        return true
    }

    private func move(_ step: Int) {
        guard !results.isEmpty else { return }
        let row = min(max(list.selectedRow + step, 0), results.count - 1)
        list.selectRowIndexes([row], byExtendingSelection: false)
        list.scrollRowToVisible(row)
    }

    @objc private func rowClicked() { pick(list.clickedRow) }

    private func pick(_ row: Int) {
        guard results.indices.contains(row) else { return }
        let entry = results[row]
        clear()
        onPick?(entry)
    }

    private func clear() {
        field.stringValue = ""
        results = []
        list.reloadData()
        scroll.isHidden = true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard results.indices.contains(row) else { return nil }
        let entry = results[row]
        if tableColumn?.identifier.rawValue == "value" { return valueCell(entry, row: row) }
        let isTab = tableColumn?.identifier.rawValue == "tab"
        let label = NSTextField(labelWithString: isTab ? (entry.plugin == nil ? entry.tab : "プラグイン > \(entry.tab)") : entry.title)
        label.lineBreakMode = .byTruncatingTail
        if isTab { label.textColor = .secondaryLabelColor }
        return label
    }

    private func valueCell(_ entry: SettingsIndex.Entry, row: Int) -> NSView? {
        guard let value = SettingsIndex.currentValue(entry) else {
            guard entry.key != nil else { return nil }
            let label = NSTextField(labelWithString: "既定")
            label.textColor = .tertiaryLabelColor
            return label
        }
        let label = NSTextField(labelWithString: value)
        label.lineBreakMode = .byTruncatingTail
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let reset = NSButton(image: NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "既定に戻す")!,
                             target: self, action: #selector(resetClicked(_:)))
        reset.isBordered = false
        reset.toolTip = "既定に戻す"
        reset.tag = row
        let stack = NSStackView(views: [label, reset])
        stack.spacing = 4
        return stack
    }

    @objc private func resetClicked(_ sender: NSButton) {
        guard results.indices.contains(sender.tag), let key = results[sender.tag].key else { return }
        Settings.reset(key)
        list.reloadData(forRowIndexes: [sender.tag], columnIndexes: IndexSet(integersIn: 0..<list.numberOfColumns))
    }
}
