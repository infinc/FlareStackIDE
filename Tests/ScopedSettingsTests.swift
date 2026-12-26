import AppKit

func scopedSettingsTests() {
    NativePlugins.enabled = false
    _ = NSApplication.shared
    let defaults = UserDefaults.standard
    let names = ["Editor.IndentStyle", "Editor.IndentSize", "Base.TrimTrailingWhitespace", "Base.InsertFinalNewline", "Editor.Wrap", "Base.Autosave",
                 "Base.AutosaveInterval", ScopedSettings.languagesKey]
    let saved = names.map { ($0, defaults.object(forKey: $0)) }
    names.forEach { defaults.removeObject(forKey: $0) }
    defer { saved.forEach { defaults.set($0.1, forKey: $0.0) } }

    func project(_ body: (URL, (String) throws -> Void) throws -> Void) throws {
        let root = try temporaryFolder().resolvingSymlinksInPath()
        defer {
            for prefix in ["Project.Settings.", "Project.Format."] { defaults.removeObject(forKey: prefix + root.standardizedFileURL.path) }
            try? FileManager.default.removeItem(at: root)
        }
        try body(root) { text in
            try writeFiles([ProjectSettings.relativePath: text], in: root)
            ProjectSettings.of(root).refresh()
        }
    }

    suite("設定: 優先順") {
        for mask in 0..<32 {
            try project { root, write in
                let on = { (bit: Int) in mask & (1 << bit) != 0 }
                let file = root.appendingPathComponent("a.py")
                if on(0) { try writeFiles([".editorconfig": "root=true\n[*]\nindent_size=1\ntrim_trailing_whitespace=true\n"], in: root) }
                var parts = ["\"schemaVersion\":1"]
                if on(1) { parts.append("\"languages\":{\"python\":{\"indentSize\":2,\"wrap\":true}}") }
                if on(2) { parts.append("\"indentSize\":3,\"wrap\":false") }
                try write("{" + parts.joined(separator: ",") + "}")
                ScopedSettings.appLanguages = on(3) ? ["python": ["indentSize": 5, "wrap": true]] : [:]
                defaults.set(on(4) ? 6 : nil, forKey: "Editor.IndentSize")
                defaults.set(on(4) ? true : nil, forKey: "Editor.Wrap")
                let size = on(0) ? 1 : on(1) ? 2 : on(2) ? 3 : on(3) ? 5 : on(4) ? 6 : 4
                check(ScopedSettings.value(ScopedSettings.indentSize, file: file, root: root), size, "字下げの幅 \(mask)")
                let wrap = on(1) ? true : on(2) ? false : on(3) || on(4)
                check(ScopedSettings.value(ScopedSettings.wrap, file: file, root: root), wrap, "折り返し \(mask)")
                check(ScopedSettings.value(ScopedSettings.trim, file: file, root: root), on(0), "空白 \(mask)")
            }
        }
        names.forEach { defaults.removeObject(forKey: $0) }
        try project { root, write in
            let file = root.appendingPathComponent("a.py")
            try writeFiles([".editorconfig": "root=true\n[*]\nindent_style=tab\nindent_size=8\ninsert_final_newline=true\n"], in: root)
            try write(#"{"schemaVersion":1,"ignoreEditorConfig":["indent"],"indentStyle":"space","indentSize":2,"insertFinalNewline":false}"#)
            check(ScopedSettings.indentUnit(file: file, root: root), "  ", "書いた項目だけ .editorconfig より優先")
            check(ScopedSettings.value(ScopedSettings.finalNewline, file: file, root: root), true)
            check(ScopedSettings.indentUnit(file: file, root: nil), "\t")
            defaults.set(true, forKey: "Base.Autosave")
            check(ScopedSettings.resolve(ScopedSettings.autosave, file: file, root: root).source, .app)
            PersonalSettings.set("autosave", false, root: root)
            check(ScopedSettings.value(ScopedSettings.autosave, file: file, root: root), false, "自分用の自動保存")
            check(ScopedSettings.value(ScopedSettings.autosave, file: file, root: nil), true)
        }
        names.forEach { defaults.removeObject(forKey: $0) }
        check(ScopedSettings.indentUnit(file: URL(fileURLWithPath: "/nonexistent-fs/a.py"), root: nil) == nil, "指定がなければ今と同じ")
    }

    suite("設定: ファイルの検証") {
        try project { root, write in
            let file = root.appendingPathComponent("a.tsx"), settings = ProjectSettings.of(root)
            let size = { ScopedSettings.value(ScopedSettings.indentSize, file: file, root: root) }
            try write(#"{"schemaVersion":1,"indentSize":2,"indentStyle":"space","unknown":{"a":[1]},"folders":{},"autosave":false,"languages":{"typescriptreact":{"indentSize":99}}}"#)
            check(size(), 2, "範囲外は1つ下の層")
            check(settings.problems.count, 2)
            check(settings.problems.first?.contains("typescriptreact.indentSize") == true && settings.problems.first?.contains("autosave") == true, "項目名を知らせる")
            for bad in ["true", "\"2\"", "2.5", "0", "17", "null", "[]"] {
                try write("{\"schemaVersion\":1,\"indentSize\":\(bad)}")
                check(size(), 4, "使えない値 \(bad)")
            }
            try write(#"{"schemaVersion":1,"indentSize":3}"#)
            try write(#"{"schemaVersion":1,"indentSize":"#)
            check(size(), 3, "壊れた JSON は直前の値")
            check(!settings.writable)
            do { try settings.set("indentSize", 2); check(false) } catch { check(try String(contentsOf: settings.url, encoding: .utf8), #"{"schemaVersion":1,"indentSize":"#, "壊れたファイルを書き換えない") }
            try write(#"{"indentSize":7}"#)
            check(size(), 3, "schemaVersion がなければ読まない")
            try write(#"{"schemaVersion":2,"indentSize":8,"future":1}"#)
            check(size(), 8, "新しい版の知っている項目")
            check(!settings.writable, "新しい版は書き換えない")
            try writeFiles(["sub/.flarestack/settings.json": #"{"schemaVersion":1,"indentSize":1}"#], in: root)
            check(ScopedSettings.value(ScopedSettings.indentSize, file: root.appendingPathComponent("sub/a.py"), root: root), 8, "サブフォルダは読まない")
            try FileManager.default.removeItem(at: settings.url)
            settings.refresh()
            check(size(), 4, "消したら元に戻る")
            check(settings.writable)
        }
    }

    suite("設定: 書き込み") {
        try project { root, write in
            let settings = ProjectSettings.of(root)
            var events: [[String]] = []
            let token = NotificationCenter.default.addObserver(forName: .scopedSettingsChanged, object: nil, queue: nil) { events.append($0.userInfo?["keys"] as? [String] ?? []) }
            defer { NotificationCenter.default.removeObserver(token) }
            let object = { try JSONSerialization.jsonObject(with: Data(contentsOf: settings.url)) as? [String: Any] ?? [:] }
            try settings.set("indentSize", 2)
            check(try object() as NSDictionary, ["schemaVersion": 1, "indentSize": 2] as NSDictionary, "新しく作る")
            check(events.count, 1, "変更を1回知らせる")
            try writeFiles([ProjectSettings.relativePath: #"{"schemaVersion":1,"indentSize":5,"keep":"x"}"#], in: root)
            try settings.set("indentSize", 6, language: "go")
            check(try object() as NSDictionary, ["schemaVersion": 1, "indentSize": 5, "keep": "x", "languages": ["go": ["indentSize": 6]]] as NSDictionary,
                  "外部の変更と未知のキーを残し、1項目だけ当てる")
            try settings.set("indentSize", nil, language: "go")
            check(try object()["languages"] == nil, "空の層を残さない")
            do { try settings.set("indentSize", 1, unsaved: true); check(false) } catch { check(try object()["indentSize"] as? Int, 5, "未保存なら書かない") }
        }
        try project { root, write in
            let file = root.appendingPathComponent("a.py"), settings = ProjectSettings.of(root)
            try write(#"{"schemaVersion":1,"languages":{"python":{"trimTrailingWhitespace":true}}}"#)
            let trims = { ScopedSettings.value(ScopedSettings.trim, file: file, root: root) }
            check(settings.asksFormat && !trims(), "他人の整形は確認するまで使わない")
            settings.formatAllowed = false
            check(!settings.asksFormat && !trims())
            settings.formatAllowed = true
            check(!settings.asksFormat && trims())
        }
    }

    suite("設定: 画面への反映") {
        try project { root, write in
            try writeFiles(["a.py": "x = 1  \n", "b.go": "b"], in: root)
            let editor = EditorWindowController(project: Project(name: "t", path: root.path))
            editor.open(root.appendingPathComponent("a.py"))
            editor.openInNewSplit(root.appendingPathComponent("b.go"))
            guard let pane = editor.splitPane else { return check(false) }
            let wraps = { [editor.textView, pane.textView].map { $0.textContainer?.widthTracksTextView ?? false } }
            check(wraps(), [false, false])
            let settings = ProjectSettings.of(root)
            try settings.set("wrap", true, language: "python")
            check(wraps(), [true, false], "言語別の折り返し")
            try settings.set("indentStyle", "space")
            try settings.set("indentSize", 3, language: "go")
            check(editor.textView.editorConfigIndent, "    ")
            check(pane.textView.editorConfigIndent, "   ")
            check(editor.textView.string, "x = 1  \n", "本文は書き換えない")
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
            check(wraps(), [true, false], "アプリの設定の変更後も保つ")
            editor.open(settings.url)
            check(wraps(), [false, false], "別の言語に切り替え")
            defaults.set(0.0, forKey: "Base.AutosaveInterval")
            check(editor.current?.savesNow(), true)
            PersonalSettings.set("autosave", false, root: root)
            check(editor.current?.savesNow(), false, "プロジェクトだけ自動保存を止める")

            let view = ScopedSettingsView(project: editor.project)
            let popups = subviews(of: NSPopUpButton.self, in: view)
            check(popups.count, 7)
            check(popups[2].itemTitles, [L("指定しない"), "1", "2", "3", "4", "6", "8"], "字下げの幅の表示")
            defer { SettingImpact.answer = nil }
            SettingImpact.answer = { _ in false }
            popups[3].selectItem(at: 1)
            _ = popups[3].sendAction(popups[3].action, to: popups[3].target)
            check(settings.values["trimTrailingWhitespace"] == nil && popups[3].indexOfSelectedItem == 0, "断ったら変えない")
            SettingImpact.answer = { _ in true }
            popups[3].selectItem(at: 1)
            _ = popups[3].sendAction(popups[3].action, to: popups[3].target)
            check(settings.values["trimTrailingWhitespace"] as? Bool, true)
            check(ScopedSettingsView(project: nil).fittingSize.height > 200, "アプリの設定")
            editor.window?.close()
        }
    }

    suite("設定: 書き出しと読み込み") {
        check(SettingsTransfer.isTransferable(ScopedSettings.languagesKey))
        check(!SettingsTransfer.isTransferable("Project.Settings./x") && !SettingsTransfer.isTransferable("Session.Good./x"), "プロジェクトの設定は含めない")
        let root: [String: Any] = ["Format": "\(appName).Settings", "FormatVersion": 1, "Defaults": [
            "Editor.Wrap": true, "Bogus": 1, ScopedSettings.languagesKey: ["python": ["indentSize": 2, "nope": 1, "wrap": "x"]],
        ] as [String: Any]]
        let read = try SettingsTransfer.read(PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0))
        check(read.skipped, 3, "使えない項目の件数")
        check(read.defaults[ScopedSettings.languagesKey] as? NSDictionary, ["python": ["indentSize": 2]] as NSDictionary)
        check(LanguageID.of(URL(fileURLWithPath: "/a/x.TSX")), "typescriptreact")
        check(LanguageID.of(URL(fileURLWithPath: "/a/Dockerfile")), "dockerfile")
        check(LanguageID.of(URL(fileURLWithPath: "/a/x.unknown")), "plaintext")
    }
}
