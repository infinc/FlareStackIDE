import AppKit

func uiImprovementTests() {
    suite("プロジェクトのピン留めと並べ替え") {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: "projects"), defaults.object(forKey: "ProjectsPinned"))
        defer {
            defaults.set(saved.0, forKey: "projects")
            defaults.set(saved.1, forKey: "ProjectsPinned")
        }
        let a = Project(name: "a", path: "/tmp/fs-a"), b = Project(name: "b", path: "/tmp/fs-b"), c = Project(name: "c", path: "/tmp/fs-c")
        ProjectStore.all = [a, b, c]
        ProjectStore.pinned = []
        check(ProjectStore.ordered, [a, b, c], "ピンがなければそのまま")
        ProjectStore.togglePin(c)
        check(ProjectStore.ordered, [c, a, b], "ピン留めは先頭")
        ProjectStore.move(b, by: -1)
        check(ProjectStore.ordered, [c, b, a], "同じグループ内で上へ")
        ProjectStore.move(c, by: -1)
        check(ProjectStore.ordered, [c, b, a], "グループの外へは動かない")
        ProjectStore.remove(c)
        check(ProjectStore.pinned, [], "削除でピンも外れる")
        ProjectStore.togglePin(a)
        ProjectStore.togglePin(a)
        check(!ProjectStore.isPinned(a), "もう一度でピンを外す")
    }
    suite("通知の履歴") {
        Toasts.clearHistory()
        Toasts.record("保存", "完了")
        Toasts.record("失敗", "理由", failed: true)
        check(Toasts.history.map(\.title), ["保存", "失敗"], "順に残る")
        check(Toasts.history.last?.failed, true, "失敗の印")
        for index in 0..<300 { Toasts.record("n\(index)", nil) }
        check(Toasts.history.count, 200, "200 件まで")
        check(Toasts.history.last?.title, "n299", "新しいものを残す")
        Toasts.clearHistory()
        check(Toasts.history.isEmpty, "消去")
    }
    suite("置換の差分プレビュー") {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.txt")
        try "one\nfoo two\nthree\n".write(to: file, atomically: true, encoding: .utf8)
        let plan = ProjectSearch.replacements("foo", with: "bar", in: folder, options: ProjectSearch.Options())
        let lines = ProjectSearch.diffPreview(plan, name: { $0.lastPathComponent })
        check(lines.first?.kind == .file, "先頭はファイル名")
        check(lines.contains { $0.kind == .removed && $0.text == "- 2: foo two" }, "消える行")
        check(lines.contains { $0.kind == .added && $0.text == "+ 2: bar two" }, "増える行")
        check(lines.filter { $0.kind != .file }.count, 2, "変わらない行は出さない")
    }
    suite("ターミナルの完了通知（OSC 133）") {
        let emulator = TerminalEmulator(cols: 20, rows: 4)
        var codes: [Int?] = []
        emulator.onCommandDone = { codes.append($0) }
        emulator.feed("\u{1B}]133;D;2\u{07}")
        emulator.feed("\u{1B}]133;D\u{1B}\\")
        emulator.feed("\u{1B}]0;title\u{07}ok")
        check(codes.count, 2, "D だけ拾う")
        check(codes.first ?? nil, 2, "終了コード")
        check(codes.last ?? 0, nil, "コードなし")
        check(emulator.screen[0].prefix(2).map(\.ch).joined(), "ok", "後続の文字は表示される")
    }
    suite("設定の取り消し") {
        let saved = Settings.editorSnapshot()
        defer { Settings.restoreEditor(saved) }
        Settings.restoreEditor([:])
        let base = Settings.editorSnapshot()
        Settings.fontSize = 19
        Settings.wrapLines = !Settings.wrapLines
        check(!NSDictionary(dictionary: base).isEqual(to: Settings.editorSnapshot()), "変更を検出")
        Settings.restoreEditor(base)
        check(NSDictionary(dictionary: base).isEqual(to: Settings.editorSnapshot()), "元に戻る")
        check(Settings.fontSize, 13, "既定のサイズ")
    }

    suite("ターミナルの URL リンク") {
        let found = TerminalView.urlLinkRanges(in: "see https://example.com/a(b), and (http://x.dev/y).")
        check(found.map { $0.url.absoluteString }, ["https://example.com/a(b)", "http://x.dev/y"], "末尾の句読点と閉じ括弧を除く")
        check(TerminalView.urlLinkRanges(in: "file:///tmp/a ftp://x").count, 0, "http(s) 以外は対象外")
    }

    suite("ハイコントラストのテーマ") {
        check(Settings.themes.count, Settings.themeAccents.count, "テーマとアクセント色の数が合う")
        check(Set(Settings.themes.map { $0.colors }).count, Settings.themes.count, "どのテーマも配色が重ならない")
        let saved = Surface.allCases.map { Settings.surfaceHex($0) }
        let savedForeground = Settings.foregroundHex
        defer {
            for (surface, hex) in zip(Surface.allCases, saved) { UserDefaults.standard.set(hex, forKey: surface == .editor ? "Editor.Background" : "Surface.\(surface.rawValue)") }
            Settings.foregroundHex = savedForeground
        }
        Settings.applyTheme(8)
        check(Settings.themeIndex, 8, "暗のハイコントラストを選べる")
        check(Settings.foregroundHex, "#FFFFFF", "文字は白")
        Settings.applyTheme(9)
        check(Settings.foregroundHex, "#000000", "明のハイコントラストの文字は黒")
    }

    suite("隠しフォルダの画像の許可") {
        let saved = LocalFileScheme.allowedFolders
        defer { LocalFileScheme.allowedFolders = saved }
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let hidden = base.appendingPathComponent(".notes")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        let picture = hidden.appendingPathComponent("a.png")
        try Data([0]).write(to: picture)
        LocalFileScheme.allowedFolders = []
        check(LocalFileScheme(root: nil).allows(picture.path), false, "許可がなければ隠しフォルダは返さない")
        check(LocalFileScheme.needsPermission(hidden), "許可が要るフォルダと判定")
        LocalFileScheme.allow(hidden)
        check(LocalFileScheme(root: nil).allows(picture.path), true, "許可したフォルダの画像は返す")
        check(LocalFileScheme(root: nil).allows(base.appendingPathComponent(".other/b.png").path), false, "ほかの隠しフォルダは返さない")
        check(LocalFileScheme.needsPermission(hidden), false, "許可済みなら聞かない")
    }

    suite("改行の混在の検出") {
        check(MixedLineEndings.lineRanges(in: "a\nb\n").count, 0, "LF だけなら対象なし")
        let ranges = MixedLineEndings.lineRanges(in: "a\r\nb\nc\rd\n")
        check(ranges.count, 2, "\r を含む行を数える")
        let url = URL(fileURLWithPath: "/tmp/mixed-\(UUID().uuidString)")
        check(MixedLineEndings.shouldAsk(url, text: "a\rb"), "最初は聞く")
        check(MixedLineEndings.shouldAsk(url, text: "a\rb"), false, "同じファイルでは2回聞かない")
        check(MixedLineEndings.shouldAsk(URL(fileURLWithPath: "/tmp/other-\(UUID().uuidString)"), text: "ab"), false, "混在がなければ聞かない")
    }

    suite("ブランチの切り替えと Stash") {
        for (key, value) in [("GIT_AUTHOR_NAME", "t"), ("GIT_AUTHOR_EMAIL", "t@example.com"), ("GIT_COMMITTER_NAME", "t"), ("GIT_COMMITTER_EMAIL", "t@example.com")] {
            setenv(key, value, 1)
        }
        let repo = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: repo) }
        check(Git.execute(["init", "-q", "-b", "main"], in: repo).ok, "リポジトリを作る")
        let file = repo.appendingPathComponent("a.txt")
        try "one\n".write(to: file, atomically: true, encoding: .utf8)
        _ = Git.execute(["add", "."], in: repo)
        check(Git.execute(["commit", "-q", "-m", "first"], in: repo).ok, "最初のコミット")
        check(Git.createBranch("feature", in: repo).ok, "ブランチを作って切り替え")
        check(Git.branch(in: repo), "feature", "今のブランチ")
        check(Git.localBranches(in: repo).sorted(), ["feature", "main"], "ブランチの一覧")
        check(Git.switchBranch("main", in: repo).ok, "ブランチを切り替え")
        check(Git.switchBranch("nothing", in: repo).ok, false, "ないブランチは失敗")
        try "two\n".write(to: file, atomically: true, encoding: .utf8)
        try "new\n".write(to: repo.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        check(Git.stashPush(message: "wip", includeUntracked: true, in: repo).ok, "Stash に退避")
        check(try String(contentsOf: file, encoding: .utf8), "one\n", "変更が戻っている")
        let list = Git.stashes(in: repo)
        check(list.count, 1, "Stash が1件")
        check(list.first?.ref, "stash@{0}", "参照名")
        check(list.first?.message.contains("wip") == true, "メッセージを持つ")
        check(Git.stashApply("stash@{0}", drop: true, in: repo).ok, "適用して削除")
        check(try String(contentsOf: file, encoding: .utf8), "two\n", "変更が戻る")
        check(Git.stashes(in: repo).count, 0, "削除された")
    }

    suite("C の API の範囲の強調") {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        view.string = "foo bar\nfoo baz\nfoo"
        let marks = HostAPI.rangeMarks(##"[{"location":0,"length":3},{"location":8,"length":3,"color":"#FF0000","alpha":0.5},{"location":100,"length":3}]"##, in: view)
        check(marks?.map(\.range), [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)], "範囲の外は捨てる")
        check(HostAPI.rangeMarks("not json", in: view) == nil, "壊れた JSON は拒否")
        check(HostAPI.lines(of: [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3), NSRange(location: 16, length: 3)], in: view), [1, 2, 3], "行は1から数える")
        check(HostAPI.version, 5, "hostAPI は 5")
    }

    suite("シンボル検索") {
        let swift = SymbolIndex.scan("struct Foo {\n    private static func bar() {}\n}\nextension Foo {}\n", extension: "swift")
        check(swift.map(\.name), ["Foo", "bar", "Foo"], "Swift の型と関数")
        check(swift.map(\.line), [1, 2, 4], "行番号")
        let python = SymbolIndex.scan("class A:\n    def run(self):\n        pass\nasync def go(): pass\n", extension: "py")
        check(python.map(\.name), ["A", "run", "go"], "Python")
        let script = SymbolIndex.scan("export const load = async () => 1\nfunction add(a, b) {}\nconst x = 5\n", extension: "ts")
        check(Set(script.map(\.name)), ["load", "add"], "JavaScript / TypeScript")
        check(SymbolIndex.scan("# Title\ntext\n## 見出し二\n", extension: "md").map(\.name), ["Title", "見出し二"], "Markdown の見出し")
        check(SymbolIndex.scan("static int main(int argc)\n{\n}\nif (x)\n", extension: "c").map(\.name), ["main"], "C の関数。if は除く")
        check(SymbolIndex.scan("func (s *Server) Start() {}\ntype Config struct{}\n", extension: "go").map(\.name), ["Start", "Config"], "Go")
        check(SymbolIndex.scan("anything", extension: "txt").count, 0, "未対応の拡張子は空")
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        try "func alpha() {}\n".write(to: base.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        try "def beta():\n    pass\n".write(to: base.appendingPathComponent("b.py"), atomically: true, encoding: .utf8)
        try "skip".write(to: base.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)
        let found = SymbolIndex.symbols(in: base)
        check(found.map(\.name), ["alpha", "beta"], "プロジェクト全体を横断")
        check(found.map(\.relative), ["a.swift", "b.py"], "相対パス")
    }
}
