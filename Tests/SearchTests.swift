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
    suite("検索の件数の上限") {
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        for i in 0..<5 {
            try String(repeating: "needle\n", count: 300).write(to: base.appendingPathComponent("f\(i).txt"), atomically: true, encoding: .utf8)
        }
        var batches: [Int] = []
        let all = ProjectSearch.run("needle", in: base, batch: { batches.append($0.count) }, cancelled: { false })
        check(all.count, 1500, "400件を超えても全て返す")
        check(batches.reduce(0, +), 1500, "段階に分けた件数の合計が合う")
        check(batches.count > 1, "複数の段階で届く")
        check(ProjectSearch.run("needle", in: base, limit: 10, cancelled: { false }).count, 10, "limit で打ち切れる")
    }
    suite("検索: 行の高さ") {
        let panel = SearchPanel(base: URL(fileURLWithPath: "/tmp"))
        func hit(_ text: String, line: Int?, relative: String) -> SearchHit {
            SearchHit(url: URL(fileURLWithPath: "/tmp/" + relative), relative: relative, line: line, text: text, match: NSRange(location: 0, length: 1))
        }
        let size = NSSize(width: 576, height: CGFloat.greatestFiniteMagnitude)
        func exact(_ hit: SearchHit) -> CGFloat {
            let (title, detail) = SearchPanel.labels(hit, preview: nil)
            return max(ceil(title.sizeThatFits(size).height + detail.sizeThatFits(size).height) + 8, 40)
        }
        let paths = ["a.swift", String(repeating: "folder/", count: 20) + "b.swift", "日本語/ファイル.txt"]
        for path in paths {
            for text in ["x", "日本語の行", "a\tb"] + [70, 76, 77, 78, 79, 80, 81, 90, 160, 400].map({ String(repeating: "w", count: $0) }) {
                for line in [nil, 1, 12_345] as [Int?] {
                    let item = hit(text, line: line, relative: path)
                    check(panel.height(item), exact(item), "\(text.count) 文字 \(path.count) \(line ?? 0)")
                }
            }
        }
        let start = Date()
        let many = (0..<20_000).map { panel.height(hit("let value\($0) = compute(input, scale: 2)", line: $0 + 1, relative: "Sources/File\($0 % 300).swift")) }
        let took = Date().timeIntervalSince(start)
        print("  検索結果 2万件の高さ: \(Int(took * 1000)) ms")
        check(many.count == 20_000 && took < 1.5, "2万件の高さをすぐに計算する")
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
        var edit = EditPlan(title: "置換")
        for item in plan { try edit.add(item.url, original: item.original, text: item.text, format: item.format, count: item.count) }
        do { try edit.transaction.run(); check(false, "検索の後に変わったファイルがあれば止める") } catch {
            check(error.localizedDescription.contains(b.lastPathComponent), "変わったファイルを知らせる")
        }
        check(try [read(a), read(b)], ["foo 1\n", "foo edited\n"], "1つでも変わっていれば何も書かない")
        try "foo 2\n".write(to: b, atomically: true, encoding: .utf8)
        let transaction = edit.transaction
        try transaction.run()
        check(try [read(a), read(b)], ["bar 1\n", "bar 2\n"], "置換する")
        try "bar 1 edited\n".write(to: a, atomically: true, encoding: .utf8)
        do { try transaction.inverse().run(); check(false, "置換の後に変わったら戻さない") } catch { check(true) }
        check(try [read(a), read(b)], ["bar 1 edited\n", "bar 2\n"], "半端に戻さない")
        transaction.discard()
    }
}
