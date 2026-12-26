import AppKit

enum SettingImpact {
    static var answer: ((String) -> Bool)?

    static func confirm(_ title: String, _ detail: String) -> Bool {
        if let answer { return answer(title) }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "変更する")
        alert.addButton(withTitle: "キャンセル")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func autosave(_ on: Bool, scope: String) -> Bool {
        confirm(on ? L("自動保存をオンにしますか？") : L("自動保存をオフにしますか？"),
                (on ? L("編集した内容を、確認なしでファイルへ書き込みます。") : L("⌘S を押すまでファイルへ書き込みません。")) + "\n" + L("対象: \(scope)"))
    }

    static func format(scope: String) -> Bool {
        confirm(L("保存するときに本文を整形しますか？"), L("⌘S を押すたびに、行末の空白や最終行の改行が変わります。") + "\n" + L("対象: \(scope)"))
    }
}

final class ScopedSettingsView: NSView {
    private struct Row {
        let id: String
        let popup: NSPopUpButton
        let choices: [Any?]
    }

    private let project: Project?
    private let language = NSPopUpButton()
    private var rows: [Row] = []
    private let autosave = NSPopUpButton()

    init(project: Project?) {
        self.project = project
        super.init(frame: .zero)
        language.addItems(withTitles: [L("すべての言語")] + LanguageID.all)
        language.target = self
        language.action = #selector(load)
        let yesNo: [(String, Any?)] = [(L("指定しない"), nil), (L("する"), true), (L("しない"), false)]
        let items: [(String, String, [(String, Any?)])] = [
            (ScopedSettings.indentStyle.id, L("字下げの種類"), [(L("指定しない"), nil), (L("タブ"), "tab"), (L("空白"), "space")]),
            (ScopedSettings.indentSize.id, L("字下げの幅"), [(L("指定しない"), nil)] + [1, 2, 3, 4, 6, 8].map { (size: Int) -> (String, Any?) in ("\(size)", size) }),
            (ScopedSettings.trim.id, L("⌘S で行末の空白を消す"), yesNo),
            (ScopedSettings.finalNewline.id, L("⌘S で最終行に改行を足す"), yesNo),
            (ScopedSettings.wrap.id, L("行の折り返し"), yesNo),
        ]
        var grid: [[NSView]] = [[NSTextField(labelWithString: L("言語")), language]]
        for (id, title, choices) in items {
            let popup = NSPopUpButton()
            popup.addItems(withTitles: choices.map(\.0))
            popup.target = self
            popup.action = #selector(changed(_:))
            rows.append(Row(id: id, popup: popup, choices: choices.map(\.1)))
            grid.append([NSTextField(labelWithString: title), popup])
        }
        if project != nil {
            autosave.addItems(withTitles: [L("アプリの設定に従う"), L("オン"), L("オフ")])
            autosave.target = self
            autosave.action = #selector(autosaveChanged)
            grid.append([NSTextField(labelWithString: L("自動保存（自分だけ）")), autosave])
        }
        let table = NSGridView(views: grid)
        table.rowSpacing = 8
        table.columnSpacing = 10
        table.rowAlignment = .firstBaseline
        table.column(at: 0).xPlacement = .trailing
        let note = NSTextField(wrappingLabelWithString: project == nil
            ? L("プロジェクトの設定と .editorconfig に同じ項目があれば、そちらを優先します。")
            : L("\(ProjectSettings.relativePath) に保存し、ほかの人と共有できます。.editorconfig に同じ項目があれば、そちらを優先します。"))
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 400
        let stack = NSStackView(views: [table, note])
        if project != nil {
            let open = NSButton(title: L("settings.json を開く"), target: self, action: #selector(openFile))
            open.bezelStyle = .rounded
            stack.addArrangedSubview(open)
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: 460),
        ])
        setFrameSize(fittingSize)
        NotificationCenter.default.addObserver(self, selector: #selector(load), name: .scopedSettingsChanged, object: nil)
        load()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var chosen: String? { language.indexOfSelectedItem > 0 ? language.titleOfSelectedItem : nil }

    private var scope: String {
        let place = project.map { L("プロジェクト「\($0.name)」") } ?? L("すべてのプロジェクト")
        return chosen.map { place + " / " + $0 } ?? place
    }

    private func saved(_ id: String) -> Any? {
        if let project {
            let settings = ProjectSettings.of(project.url)
            return chosen.map { settings.languages[$0]?[id] } ?? settings.values[id]
        }
        if let chosen { return ScopedSettings.appLanguages[chosen]?[id] }
        return appKey(id).flatMap(UserDefaults.standard.object)
    }

    private func appKey(_ id: String) -> String? {
        [ScopedSettings.indentStyle.id: ScopedSettings.indentStyle.appKey, ScopedSettings.indentSize.id: ScopedSettings.indentSize.appKey,
         ScopedSettings.trim.id: ScopedSettings.trim.appKey, ScopedSettings.finalNewline.id: ScopedSettings.finalNewline.appKey,
         ScopedSettings.wrap.id: ScopedSettings.wrap.appKey][id]
    }

    @objc private func load() {
        let writable = project.map { ProjectSettings.of($0.url).writable } ?? true
        for row in rows {
            let value = saved(row.id) as? NSObject
            row.popup.selectItem(at: row.choices.firstIndex { ($0 as? NSObject) == value } ?? 0)
            row.popup.isEnabled = writable
        }
        guard let project else { return }
        let own = PersonalSettings.value(ScopedSettings.autosave.id, root: project.url) as? Bool
        autosave.selectItem(at: own.map { $0 ? 1 : 2 } ?? 0)
    }

    private func editor() -> EditorWindowController? {
        NSApp.windows.compactMap { $0.windowController as? EditorWindowController }.first { $0.projectDirectory?.standardizedFileURL == project?.url.standardizedFileURL }
    }

    @objc private func changed(_ sender: NSPopUpButton) {
        guard let row = rows.first(where: { $0.popup === sender }), row.choices.indices.contains(sender.indexOfSelectedItem) else { return }
        let value = row.choices[sender.indexOfSelectedItem]
        if [ScopedSettings.trim.id, ScopedSettings.finalNewline.id].contains(row.id), value as? Bool == true, !SettingImpact.format(scope: scope) { return load() }
        if let project {
            let settings = ProjectSettings.of(project.url)
            do {
                try settings.set(row.id, value, language: chosen, unsaved: editor()?.documents.existing(settings.url)?.dirty == true)
            } catch {
                Toasts.post(L("設定を変更できませんでした"), message: error.localizedDescription, in: window)
            }
        } else {
            if let chosen { ScopedSettings.appLanguages[chosen, default: [:]][row.id] = value } else if let key = appKey(row.id) { UserDefaults.standard.set(value, forKey: key) }
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }
        load()
    }

    @objc private func autosaveChanged() {
        guard let project else { return }
        let value: Bool? = autosave.indexOfSelectedItem == 0 ? nil : autosave.indexOfSelectedItem == 1
        let now = ScopedSettings.value(ScopedSettings.autosave, file: nil, root: project.url)
        let next = value ?? Settings.autosaveEnabled
        if now != next, !SettingImpact.autosave(next, scope: L("プロジェクト「\(project.name)」")) { return load() }
        PersonalSettings.set(ScopedSettings.autosave.id, value, root: project.url)
    }

    @objc private func openFile() {
        guard let project, let editor = editor() else { return }
        let settings = ProjectSettings.of(project.url)
        if !FileManager.default.fileExists(atPath: settings.url.path) {
            do {
                try FileManager.default.createDirectory(at: settings.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("{\n  \"schemaVersion\" : \(ProjectSettings.schemaVersion)\n}\n".utf8).write(to: settings.url, options: .withoutOverwriting)
            } catch { return editor.showError(error) }
        }
        editor.open(settings.url)
        editor.window?.makeKeyAndOrderFront(nil)
    }
}

extension EditorWindowController {
    private static var told: Set<String> = []

    func checkProjectSettings() {
        guard let root = projectDirectory else { return }
        let settings = ProjectSettings.of(root)
        settings.refresh()
        for problem in settings.problems where Self.told.insert(root.path + problem).inserted {
            Toasts.post(L("プロジェクトの設定を確認してください"), message: problem, in: window)
        }
        guard settings.asksFormat, Self.told.insert(root.path + "#format").inserted else { return }
        Toasts.post(L("このプロジェクトの整形の設定を使いますか？"),
                    message: L("⌘S を押すたびに、行末の空白や最終行の改行が変わります。") + "\n" + L("対象: \(scopeName)"),
                    actions: [(L("使う"), { settings.formatAllowed = true }), (L("使わない"), { settings.formatAllowed = false })], in: window)
    }

    private var scopeName: String { L("プロジェクト「\(project.name)」") }

    var autosaveOn: Bool { ScopedSettings.value(ScopedSettings.autosave, file: nil, root: projectDirectory) }

    @objc func scopedSettingsChanged(_ notification: Notification) {
        guard let path = notification.object as? String, path == projectDirectory?.standardizedFileURL.path else { return }
        applyScoped()
        startAutosave()
        updateCloud()
    }

    func applyScoped() {
        textView.applyScoped(for: current?.url, root: projectDirectory, scroll: editorScroll)
        splitPanes.forEach { $0.applyScoped() }
    }
}

extension NSTextView {
    func applyScoped(for file: URL?, root: URL?, scroll: NSScrollView) {
        applyEditorConfig(for: file, root: root)
        CodeView.setWrap(self, scroll: scroll, ScopedSettings.value(ScopedSettings.wrap, file: file, root: root))
    }
}
