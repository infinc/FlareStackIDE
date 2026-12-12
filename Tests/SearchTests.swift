import Foundation

func searchTests() {
    suite("設定の検索の現在値") {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: "Editor.Wrap"), defaults.object(forKey: "Editor.FontSize"))
        defer {
            defaults.set(saved.0, forKey: "Editor.Wrap")
            defaults.set(saved.1, forKey: "Editor.FontSize")
        }
        let wrap = SettingsIndex.core.first { $0.key == "Editor.Wrap" }!
        let size = SettingsIndex.core.first { $0.key == "Editor.FontSize" }!
        defaults.removeObject(forKey: "Editor.Wrap")
        check(SettingsIndex.currentValue(wrap), nil, "未設定は既定")
        defaults.set(true, forKey: "Editor.Wrap")
        check(SettingsIndex.currentValue(wrap), "オン", "真偽値")
        defaults.set(15.0, forKey: "Editor.FontSize")
        check(SettingsIndex.currentValue(size), "15", "数値")
        Settings.reset("Editor.FontSize")
        check(SettingsIndex.currentValue(size), nil, "既定に戻す")
        check(Settings.fontSize, 13, "既定の値に戻る")
    }
    suite("置換のプレビュー") {
        let regex = ProjectSearch.Options(regex: true, caseSensitive: true)
        check(ProjectSearch.preview("let fooBar = 1", query: #"(\w+)Bar"#, replacement: "$1Baz", options: regex), "let fooBaz = 1", "正規表現のグループ")
        check(ProjectSearch.preview("a.b a.b", query: "a.b", replacement: "$x", options: ProjectSearch.Options()), "$x $x", "正規表現でなければ $ はそのまま")
        check(ProjectSearch.preview("abc", query: "z", replacement: "y", options: regex), nil, "変わらなければ出さない")
        check(ProjectSearch.preview("Foo foo", query: "foo", replacement: "x", options: ProjectSearch.Options()), "x x", "大文字小文字を区別しない")
    }
    suite("ProjectSearch") {
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let a = base.appendingPathComponent("a.txt"), b = base.appendingPathComponent("b.txt")
        try "foo 1\n".write(to: a, atomically: true, encoding: .utf8)
        try "foo 2\n".write(to: b, atomically: true, encoding: .utf8)
        let read = { (url: URL) in try String(contentsOf: url, encoding: .utf8) }

        let plan = ProjectSearch.replacements("foo", with: "bar", in: base, options: .init(regex: false, caseSensitive: true))
        check(plan.count, 2, "2つのファイルが対象")
        try "foo edited\n".write(to: b, atomically: true, encoding: .utf8)
        let applied = try ProjectSearch.apply(plan)
        check(try read(a), "bar 1\n", "変わっていないファイルは置換する")
        check(try read(b), "foo edited\n", "検索の後に変わったファイルは上書きしない")
        check(applied.skipped.map(\.lastPathComponent), ["b.txt"], "飛ばしたファイルを返す")

        try "bar 1 edited\n".write(to: a, atomically: true, encoding: .utf8)
        let skipped = try ProjectSearch.restore(applied)
        check(try read(a), "bar 1 edited\n", "置換の後に変わったファイルは戻さない")
        check(skipped.map(\.lastPathComponent), ["a.txt"], "戻さなかったファイルを返す")
    }
}
