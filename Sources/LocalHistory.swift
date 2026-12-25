import AppKit
import CryptoKit

enum LocalHistory {
    struct Entry {
        let file: URL
        let date: Date
        let size: Int
    }

    static let entriesKey = "LocalHistory.MaxEntries"
    static let bytesKey = "LocalHistory.MaxBytes"
    static let mergeKey = "LocalHistory.MergeSeconds"
    static let entriesRange = 1...1000
    static let megabytesRange = 1...50
    static let mergeRange = 0...3600

    static var maxEntries: Int { stored(entriesKey, 50, entriesRange) }
    static var maxBytes: Int { stored(bytesKey, 2, megabytesRange) * 1_000_000 }
    static var mergeInterval: TimeInterval { TimeInterval(stored(mergeKey, 30, mergeRange)) }

    private static func stored(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
        guard UserDefaults.standard.object(forKey: key) != nil else { return fallback }
        return min(max(UserDefaults.standard.integer(forKey: key), range.lowerBound), range.upperBound)
    }
    private static let enabledKey = "LocalHistory.Projects"
    private static let queue = DispatchQueue(label: "FlareStackIDE.LocalHistory", qos: .utility)
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return f
    }()

    static var directoryOverride: URL?
    static let totalKey = "LocalHistory.MaxTotalMB"
    static var maxTotalBytes: Int { stored(totalKey, 500, 10...100_000) * 1_000_000 }
    private static var lastPrune: [String: Date] = [:]

    static var directory: URL {
        directoryOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName).appendingPathComponent("History")
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func standard(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }

    private static var enabledProjects: [String] { UserDefaults.standard.stringArray(forKey: enabledKey) ?? [] }

    static func isEnabled(_ project: String) -> Bool { enabledProjects.contains(standard(project)) }

    static func setEnabled(_ project: String, _ on: Bool) {
        var list = enabledProjects.filter { $0 != standard(project) }
        if on { list.append(standard(project)) }
        UserDefaults.standard.set(list, forKey: enabledKey)
    }

    private static func owner(of url: URL) -> String? {
        let path = url.standardizedFileURL.path
        return enabledProjects.filter { path == $0 || path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    static func isTracked(_ url: URL) -> Bool { owner(of: url) != nil }

    private static func projectFolder(_ project: String) -> URL { directory.appendingPathComponent(hash(standard(project))) }

    private static func folder(for url: URL, project: String) -> URL {
        let path = url.standardizedFileURL.path
        let relative = path == project ? url.lastPathComponent : String(path.dropFirst(project.count + 1))
        return projectFolder(project).appendingPathComponent(hash(relative))
    }

    private static var mergeStarts: [String: Date] = [:]

    static func record(_ url: URL, data: Data, merge: Bool = true, previous: Data? = nil) {
        guard data.count <= maxBytes, let project = owner(of: url) else { return }
        let target = folder(for: url, project: project)
        queue.async {
            let fm = FileManager.default
            let key = target.path
            let pathFile = target.appendingPathComponent("path.txt")
            if !fm.fileExists(atPath: pathFile.path) {
                try? fm.createDirectory(at: target, withIntermediateDirectories: true)
                try? Data(project.utf8).write(to: projectFolder(project).appendingPathComponent("project.txt"))
                try? Data(url.standardizedFileURL.path.utf8).write(to: pathFile)
            }
            var existing = snapshots(in: target)
            let now = stamp.date(from: stamp.string(from: Date())) ?? Date()
            if existing.isEmpty, let previous, previous != data, previous.count <= maxBytes {
                try? previous.write(to: target.appendingPathComponent(stamp.string(from: now.addingTimeInterval(-0.001)) + ".snap"))
                existing = snapshots(in: target)
                mergeStarts[key] = nil
            }
            if let last = existing.first {
                if last.size == data.count, (try? Data(contentsOf: last.file)) == data { return }
                if merge, let start = mergeStarts[key], now.timeIntervalSince(start) < mergeInterval, last.date >= start {
                    try? fm.removeItem(at: last.file)
                } else {
                    mergeStarts[key] = now
                }
            } else {
                mergeStarts[key] = now
            }
            if !merge { mergeStarts[key] = nil }
            try? data.write(to: target.appendingPathComponent(stamp.string(from: now) + ".snap"), options: .atomic)
            if existing.count >= maxEntries {
                for old in snapshots(in: target).dropFirst(maxEntries) { try? fm.removeItem(at: old.file) }
            }
            let folder = projectFolder(project)
            if lastPrune[folder.path].map({ Date().timeIntervalSince($0) > 60 }) ?? true {
                lastPrune[folder.path] = Date()
                prune(folder, limit: maxTotalBytes)
            }
        }
    }

    @discardableResult
    static func prune(_ project: URL, limit: Int) -> Int {
        let fm = FileManager.default
        var removed = 0
        var kept: [(entry: Entry, newest: Bool)] = []
        let folders = (try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            for file in files where file.pathExtension == "snap" {
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size == 0 || stamp.date(from: file.deletingPathExtension().lastPathComponent) == nil {
                    try? fm.removeItem(at: file)
                    removed += 1
                }
            }
            let valid = snapshots(in: folder)
            if valid.isEmpty {
                try? fm.removeItem(at: folder)
                continue
            }
            for (index, entry) in valid.enumerated() { kept.append((entry, index == 0)) }
        }
        var total = kept.reduce(0) { $0 + $1.entry.size }
        for item in kept.filter({ !$0.newest }).sorted(by: { $0.entry.date < $1.entry.date }) where total > limit {
            try? fm.removeItem(at: item.entry.file)
            total -= item.entry.size
            removed += 1
        }
        return removed
    }

    static func pruneAll() {
        queue.async {
            let projects = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for project in projects { prune(project, limit: maxTotalBytes) }
        }
    }

    private static func snapshots(in folder: URL) -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.pathExtension == "snap" }.compactMap { file in
            guard let date = stamp.date(from: file.deletingPathExtension().lastPathComponent) else { return nil }
            return Entry(file: file, date: date, size: (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }.sorted { $0.date > $1.date }
    }

    static func entries(for url: URL) -> [Entry] {
        guard let project = owner(of: url) else { return [] }
        return queue.sync { snapshots(in: folder(for: url, project: project)) }
    }

    static func usage(of project: String) -> Int64 {
        let folder = projectFolder(project)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL] ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static func show(_ url: URL, editor: EditorWindowController) {
        LocalHistoryWindow.show(url, over: editor.window) { [weak editor] data in editor?.restoreHistory(data, to: url) }
    }

    static func clear(_ project: String) {
        queue.sync { _ = try? FileManager.default.removeItem(at: projectFolder(project)) }
    }
}

final class LocalHistoryWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private static var open: [LocalHistoryWindow] = []
    private let url: URL
    private let onRestore: (Data) -> Void
    private let panel: NSPanel
    private let table = NSTableView()
    private let preview = NSTextView()
    private let restore = NSButton(title: "この版に戻す", target: nil, action: nil)
    private var entries: [LocalHistory.Entry] = []
    private let relative: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()

    static func show(_ url: URL, over parent: NSWindow?, onRestore: @escaping (Data) -> Void) {
        let window = LocalHistoryWindow(url: url, onRestore: onRestore)
        open.append(window)
        window.present(over: parent)
    }

    private init(url: URL, onRestore: @escaping (Data) -> Void) {
        self.url = url
        self.onRestore = onRestore
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480), styleMask: [.titled, .closable, .resizable],
                        backing: .buffered, defer: false)
        super.init()
        panel.title = "ローカル履歴 — \(url.lastPathComponent)"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 520, height: 320)
        NotificationCenter.default.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: panel)
        build()
        reload()
    }

    private func build() {
        let column = NSTableColumn(identifier: .init("date"))
        column.title = "保存した日時"
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 34
        table.style = .inset
        let list = NSScrollView()
        list.documentView = table
        list.hasVerticalScroller = true
        list.translatesAutoresizingMaskIntoConstraints = false
        preview.isEditable = false
        preview.isRichText = false
        preview.font = Settings.font
        preview.textContainerInset = NSSize(width: 6, height: 6)
        preview.isHorizontallyResizable = true
        preview.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        preview.textContainer?.widthTracksTextView = false
        preview.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let text = NSScrollView()
        text.documentView = preview
        text.hasVerticalScroller = true
        text.hasHorizontalScroller = true
        text.borderType = .bezelBorder
        text.translatesAutoresizingMaskIntoConstraints = false
        restore.bezelStyle = .rounded
        restore.target = self
        restore.action = #selector(restoreClicked)
        restore.isEnabled = false
        restore.translatesAutoresizingMaskIntoConstraints = false
        let note = NSTextField(labelWithString: "戻す前の内容も履歴に残ります")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        [list, text, restore, note].forEach(content.addSubview)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            list.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            list.widthAnchor.constraint(equalToConstant: 230),
            list.bottomAnchor.constraint(equalTo: restore.topAnchor, constant: -10),
            text.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            text.leadingAnchor.constraint(equalTo: list.trailingAnchor, constant: 10),
            text.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            text.bottomAnchor.constraint(equalTo: list.bottomAnchor),
            restore.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            restore.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            note.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            note.centerYAnchor.constraint(equalTo: restore.centerYAnchor),
        ])
        panel.contentView = content
    }

    private func present(over parent: NSWindow?) {
        panel.paint(.feed)
        if let parent {
            let frame = parent.frame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func reload() {
        entries = LocalHistory.entries(for: url)
        table.reloadData()
        if entries.isEmpty {
            preview.string = "まだ履歴はありません。ファイルを保存すると、ここに版が並びます。"
        } else {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    @objc private func closed() {
        NotificationCenter.default.removeObserver(self)
        Self.open.removeAll { $0 === self }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        let title = NSTextField(labelWithString: relative.string(from: entry.date))
        title.font = .systemFont(ofSize: 12, weight: .medium)
        let detail = NSTextField(labelWithString: ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
        detail.font = .systemFont(ofSize: 10)
        detail.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [title, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        return stack
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        restore.isEnabled = entries.indices.contains(row)
        guard entries.indices.contains(row), let data = try? Data(contentsOf: entries[row].file) else { return }
        preview.string = TextFile.read(data)?.text ?? "（テキストとして表示できません）"
        preview.font = Settings.font
    }

    @objc private func restoreClicked() {
        let row = table.selectedRow
        guard entries.indices.contains(row), let data = try? Data(contentsOf: entries[row].file) else { return }
        onRestore(data)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.reload() }
    }
}

final class ProjectSettingsView: NSView {
    private let project: Project
    private let history = NSButton(checkboxWithTitle: "ローカル履歴を保存する", target: nil, action: nil)
    private let usage = NSTextField(labelWithString: "")
    private let clear = NSButton(title: "履歴を削除…", target: nil, action: nil)
    private let note = NSTextField(wrappingLabelWithString: "")
    private let entries = ProjectSettingsView.numberField()
    private let merge = ProjectSettingsView.numberField()
    private let megabytes = ProjectSettingsView.numberField()

    private static func numberField() -> NSTextField {
        let field = NSTextField(string: "")
        field.alignment = .right
        field.controlSize = .small
        field.font = .systemFont(ofSize: 11)
        let formatter = NumberFormatter()
        formatter.allowsFloats = false
        formatter.minimum = 0
        field.formatter = formatter
        field.widthAnchor.constraint(equalToConstant: 56).isActive = true
        return field
    }

    private static func limitRow(_ title: String, _ field: NSTextField, _ unit: String) -> [NSView] {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        let suffix = NSTextField(labelWithString: unit)
        suffix.font = .systemFont(ofSize: 11)
        suffix.textColor = .secondaryLabelColor
        return [label, field, suffix]
    }

    init(project: Project) {
        self.project = project
        super.init(frame: NSRect(x: 0, y: 0, width: 460, height: 250))
        let title = NSTextField(labelWithString: project.name)
        title.font = .systemFont(ofSize: 15, weight: .bold)
        let path = NSTextField(labelWithString: project.path)
        path.font = .systemFont(ofSize: 11)
        path.textColor = .secondaryLabelColor
        path.lineBreakMode = .byTruncatingMiddle
        let section = NSTextField(labelWithString: "ローカル履歴")
        section.font = .systemFont(ofSize: 12, weight: .semibold)
        history.target = self
        history.action = #selector(historyChanged)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 400
        usage.font = .systemFont(ofSize: 11)
        usage.textColor = .secondaryLabelColor
        clear.bezelStyle = .rounded
        clear.controlSize = .small
        clear.target = self
        clear.action = #selector(clearClicked)
        let usageRow = NSStackView(views: [usage, clear])
        usageRow.spacing = 10
        for field in [entries, merge, megabytes] {
            field.target = self
            field.action = #selector(limitsChanged)
        }
        let limits = NSGridView(views: [Self.limitRow("1ファイルあたり", entries, "件まで"),
                                         Self.limitRow("まとめる間隔", merge, "秒"),
                                         Self.limitRow("対象のファイル", megabytes, "MB 以下")])
        limits.rowSpacing = 6
        limits.columnSpacing = 6
        limits.rowAlignment = .firstBaseline
        limits.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        limits.setContentHuggingPriority(.defaultHigh, for: .vertical)
        let pluginSection = NSTextField(labelWithString: "このプロジェクトで使うプラグイン")
        pluginSection.font = .systemFont(ofSize: 12, weight: .semibold)
        let pluginNote = NSTextField(wrappingLabelWithString: "外したプラグインは、このプロジェクトのウィンドウには付きません（ビューア・色付けは対象外）。")
        pluginNote.font = .systemFont(ofSize: 11)
        pluginNote.textColor = .secondaryLabelColor
        pluginNote.preferredMaxLayoutWidth = 400
        let editor = NSButton(title: "エディタの設定…", target: self, action: #selector(editorClicked))
        editor.bezelStyle = .rounded
        let stack = NSStackView(views: [title, path, editor, section, history, note, limits, usageRow, pluginSection, pluginNote, pluginList()])
        stack.setCustomSpacing(18, after: usageRow)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(12, after: path)
        stack.setCustomSpacing(18, after: editor)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 460),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        load()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func editorClicked() {
        let project = project
        Popups.show("scoped-settings-\(project.path)", title: "エディタの設定", over: window) { ScopedSettingsView(project: project) }
    }

    private func pluginList() -> NSView {
        let off = NativePlugins.disabled(in: project.url)
        let infos = PluginStore.installedIDs.compactMap(PluginStore.installed).filter(\.isNative)
        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 4
        rows.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        for info in infos {
            let box = NSButton(checkboxWithTitle: info.name, target: self, action: #selector(pluginToggled(_:)))
            box.identifier = NSUserInterfaceItemIdentifier(info.id)
            box.state = off.contains(info.id) ? .off : .on
            box.controlSize = .small
            rows.addArrangedSubview(box)
        }
        if infos.isEmpty {
            let none = NSTextField(labelWithString: "インストール済みの Swift プラグインはありません。")
            none.font = .systemFont(ofSize: 11)
            none.textColor = .secondaryLabelColor
            rows.addArrangedSubview(none)
        }
        let document = FlippedView()
        rows.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(rows)
        document.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: document.topAnchor),
            rows.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            rows.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            scroll.widthAnchor.constraint(equalToConstant: 412),
            scroll.heightAnchor.constraint(equalToConstant: min(CGFloat(max(infos.count, 1)) * 22 + 14, 180)),
        ])
        return scroll
    }

    @objc private func pluginToggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        NativePlugins.setEnabled(id, sender.state == .on, in: project.url)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(load), name: NSWindow.didBecomeKeyNotification, object: window)
    }

    @objc private func load() {
        history.state = LocalHistory.isEnabled(project.path) ? .on : .off
        note.stringValue = "保存のたびにファイルの版を残し、タブやディレクトリの右クリック「ローカル履歴…」から戻せます。Git を使っていないプロジェクトでも使えます（\(Int(LocalHistory.mergeInterval)) 秒以内の保存は1つにまとめ、1ファイルあたり最新 \(LocalHistory.maxEntries) 件まで）。"
        entries.integerValue = LocalHistory.maxEntries
        merge.integerValue = Int(LocalHistory.mergeInterval)
        megabytes.integerValue = LocalHistory.maxBytes / 1_000_000
        let bytes = LocalHistory.usage(of: project.path)
        usage.stringValue = "使用量: \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        clear.isEnabled = bytes > 0
    }

    @objc private func limitsChanged() {
        let defaults = UserDefaults.standard
        defaults.set(min(max(entries.integerValue, LocalHistory.entriesRange.lowerBound), LocalHistory.entriesRange.upperBound), forKey: LocalHistory.entriesKey)
        defaults.set(min(max(merge.integerValue, LocalHistory.mergeRange.lowerBound), LocalHistory.mergeRange.upperBound), forKey: LocalHistory.mergeKey)
        defaults.set(min(max(megabytes.integerValue, LocalHistory.megabytesRange.lowerBound), LocalHistory.megabytesRange.upperBound), forKey: LocalHistory.bytesKey)
        load()
    }

    @objc private func historyChanged() {
        LocalHistory.setEnabled(project.path, history.state == .on)
        load()
    }

    @objc private func clearClicked() {
        let alert = NSAlert()
        alert.messageText = "「\(project.name)」のローカル履歴を削除しますか？"
        alert.informativeText = "保存してある版がすべて消え、元に戻せません。"
        alert.addButton(withTitle: "削除")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        LocalHistory.clear(project.path)
        load()
    }
}
