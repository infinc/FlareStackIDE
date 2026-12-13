import AppKit

func editorConfigTests() {
    suite("EditorConfig") {
        check(EditorConfig.of(URL(fileURLWithPath: "/nonexistent-fs/a/b.txt")).indentStyle == nil, "ルートまでたどって止まる")
        check(EditorConfig.matches("*", "a/b.swift"), "* はどの階層にも合う")
        check(EditorConfig.matches("*.{js,ts}", "src/x.ts"), "{} の選択")
        check(!EditorConfig.matches("*.{js,ts}", "src/x.swift"), "合わない拡張子")
        check(EditorConfig.matches("lib/**.py", "lib/a/b.py"), "** は階層をまたぐ")
        check(!EditorConfig.matches("/lib/*.py", "x/lib/a.py"), "/ で始まると根元だけ")
        check(EditorConfig.matches("Makefile", "sub/Makefile"), "ファイル名だけ")

        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sub = folder.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try "root = true\n[*]\nindent_style = space\nindent_size = 2\nend_of_line = crlf\n[*.go]\nindent_style = tab\n"
            .write(to: folder.appendingPathComponent(".editorconfig"), atomically: true, encoding: .utf8)
        try "[*.swift]\nindent_size = 4\ntrim_trailing_whitespace = true\n"
            .write(to: sub.appendingPathComponent(".editorconfig"), atomically: true, encoding: .utf8)
        let swift = EditorConfig.of(sub.appendingPathComponent("a.swift"))
        check(swift.indentUnit, "    ", "近い方が優先")
        check(swift.endOfLine, .crlf, "親の値を引き継ぐ")
        check(swift.trimTrailingWhitespace, true)
        check(EditorConfig.of(sub.appendingPathComponent("a.go")).indentUnit, "\t")
        check(EditorConfig.of(folder.appendingPathComponent("b.txt")).indentUnit, "  ")
        try "".write(to: folder.appendingPathComponent("empty.txt"), atomically: true, encoding: .utf8)
        check(Buffer(url: folder.appendingPathComponent("empty.txt")).format.lineEnding, .crlf, "空のファイルは end_of_line に従う")
    }

    suite("行の操作") {
        func view(_ text: String, _ cursor: Int) -> NSTextView {
            let view = NSTextView()
            view.string = text
            view.setSelectedRange(NSRange(location: cursor, length: 0))
            return view
        }
        let a = view("one\ntwo\nthree", 5)
        a.moveLinesUp(nil)
        check(a.string, "two\none\nthree", "上へ")
        check(a.selectedRange().location, 1, "カーソルも動く")
        a.moveLinesUp(nil)
        check(a.string, "two\none\nthree", "先頭では動かない")
        let b = view("one\ntwo\nthree", 5)
        b.moveLinesDown(nil)
        check(b.string, "one\nthree\ntwo", "最終行（改行なし）と入れ替え")
        let c = view("one\ntwo", 5)
        c.duplicateLines(nil)
        check(c.string, "one\ntwo\ntwo", "最終行の複製")
        check(c.selectedRange().location, 9, "複製した側にカーソル")
        let d = view("a\n   b\nc", 0)
        d.joinLines(nil)
        check(d.string, "a b\nc", "次の行と結合し字下げを消す")
        let e = view("x  \n\ty\t\nz", 1)
        e.cleanUpForSave(trim: true, finalNewline: true)
        check(e.string, "x\n\ty\nz\n", "行末の空白と最終行の改行")
        check(e.selectedRange().location, 1, "カーソルは元の位置")
    }
}

func diffModelTests() {
    suite("DiffModel") {
        let rows = DiffModel.rows(old: "a\nb\nc\n", new: "a\nB\nc\nd\n")
        check(rows.map(\.kind), [.same, .changed, .same, .added], "変更と追加")
        check(rows[1].old?.text, "b")
        check(rows[1].new?.text, "B")
        check(rows[3].new?.number, 4)
        check(DiffModel.rows(old: "x\ny", new: "y").map(\.kind), [.removed, .same], "削除")
        check(DiffModel.unified(rows).map { String($0.prefix) }.joined(), " -+ +", "インライン")
    }
}

func multiCursorTests() {
    suite("列のカーソル（⌥でまっすぐ下へドラッグ）") {
        let scroll = CodeScrollView.make()
        scroll.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let view = scroll.documentView as! NSTextView
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.string = "abcd\nefgh\nij\nklmn"
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        func point(_ index: Int) -> NSPoint {
            let layout = view.layoutManager!
            let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil), in: view.textContainer!)
            return NSPoint(x: rect.minX + view.textContainerOrigin.x + 1, y: rect.midY + view.textContainerOrigin.y)
        }
        let top = point(2), bottom = NSPoint(x: top.x, y: point(15).y)
        check(view.columnCarets(from: top, to: bottom), [2, 7, 12, 15], "各行の同じ列（短い行は行末）")
        check(view.columnCarets(from: top, to: NSPoint(x: top.x + 1, y: top.y)), nil, "同じ行ならクリック扱い")
        check(view.columnCarets(from: top, to: NSPoint(x: top.x + 40, y: bottom.y)), nil, "斜めは AppKit の矩形選択に任せる")
    }
    suite("複数カーソル") {
        let view = CodeTextView()
        view.string = "foo bar\nfoo baz\nqux foo"
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.addNextOccurrence(nil)
        check(view.selectedRange(), NSRange(location: 0, length: 3), "空のカーソルは語を選ぶ")
        view.addNextOccurrence(nil)
        view.addNextOccurrence(nil)
        check(view.selectedRanges.count, 3, "一致を足す")
        view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        check(view.string, "x bar\nx baz\nqux x", "すべてに入力")
        view.deleteBackward(nil)
        check(view.string, " bar\n baz\nqux ", "すべてで削除")
        view.cancelOperation(nil)
        check(view.selectedRanges.count, 1, "Esc で1つに戻す")
        view.string = "ab\ncd\nef"
        view.setSelectedRange(NSRange(location: 0, length: 8))
        view.addCaretsToLineEnds(nil)
        view.insertText(";", replacementRange: NSRange(location: NSNotFound, length: 0))
        check(view.string, "ab;\ncd;\nef;", "各行の末尾")
        view.string = "a a a"
        view.setSelectedRange(NSRange(location: 0, length: 1))
        view.selectAllOccurrences(nil)
        check(view.selectedRanges.count, 3, "すべての一致")
    }
}

func menuKeysTests() {
    suite("メニューのキー") {
        check(KeyRecorder.keyEquivalent("K"), "k", "文字は小文字")
        check(KeyRecorder.keyEquivalent("F5"), String(Character(UnicodeScalar(NSF5FunctionKey)!)), "ファンクションキー")
        check(KeyRecorder.keyEquivalent("Space"), " ", "スペース")
        check(KeyRecorder.keyEquivalent("abc"), nil, "不明な名前")
        let saved = UserDefaults.standard.dictionary(forKey: "Shortcuts.MenuOverrides")
        let menu = NSMenu()
        let top = NSMenuItem(title: "App", action: nil, keyEquivalent: "")
        top.submenu = NSMenu()
        let edit = NSMenuItem(title: "編集", action: nil, keyEquivalent: "")
        edit.submenu = NSMenu()
        let item = edit.submenu!.addItem(withTitle: "テスト項目", action: #selector(NSText.copy(_:)), keyEquivalent: "t")
        menu.addItem(top)
        menu.addItem(edit)
        check(MenuKeys.items(menu).map(\.title), ["テスト項目"], "パスは先頭のメニューを除く")
        UserDefaults.standard.removeObject(forKey: "Shortcuts.MenuOverrides")
        let previous = NSApp.mainMenu
        NSApp.mainMenu = menu
        MenuKeys.set("テスト項目", key: "y", modifiers: NSEvent.ModifierFlags.command.rawValue)
        check(item.keyEquivalent, "y", "上書きを反映")
        check(MenuKeys.isOverridden("テスト項目"), true, "上書きを記録")
        MenuKeys.reset("テスト項目")
        check(item.keyEquivalent, "t", "既定に戻す")
        NSApp.mainMenu = previous
        UserDefaults.standard.set(saved, forKey: "Shortcuts.MenuOverrides")
    }
}

func themeGalleryTests() {
    suite("テーマギャラリー") {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = (try? Data(contentsOf: root.appendingPathComponent("plugins/themes.json"))) ?? Data()
        let themes = ThemeGallery.parse(data) ?? []
        check(themes.count, 5, "同梱のテーマをすべて読む")
        check(themes.allSatisfy { $0.palette.count == 12 }, true, "トークン色は12個")
        let bad = Data(#"[{"name":"x","colors":["red","","",""],"foreground":"","palette":[]}]"#.utf8)
        check(ThemeGallery.parse(bad)?.count, 0, "不正な色は捨てる")
        let snapshot = Settings.themeSnapshot()
        Settings.previewTheme(themes[0])
        check(Settings.surfaceHex(.editor), themes[0].colors[0], "プレビューを反映")
        Settings.restoreTheme(snapshot)
        check(Settings.surfaceHex(.editor), snapshot.colors[0], "閉じたら元に戻す")
    }
}

func testRunnerTests() {
    suite("テストランナー") {
        let root = URL(fileURLWithPath: "/tmp/project")
        let pytest = """
        tests/test_a.py:12: AssertionError
        FAILED tests/test_a.py::test_x - assert 1 == 2
        """
        check(TestOutput.failures(in: pytest, root: root), [TestFailure(file: "/tmp/project/tests/test_a.py", line: 12, column: nil, message: "AssertionError")], "pytest")
        let go = "--- FAIL: TestAdd (0.00s)\n    math_test.go:9: got 3, want 4\n"
        check(TestOutput.failures(in: go, root: root).first?.line, 9, "go test")
        let swift = "/tmp/project/Tests/A.swift:20:5: error: -[ATests testB] : XCTAssertEqual failed\n"
        check(TestOutput.failures(in: swift, root: root).first?.column, 5, "swift test")
        let rust = "thread 'tests::it' panicked at src/lib.rs:10:5:\n"
        check(TestOutput.failures(in: rust, root: root).first?.file, "/tmp/project/src/lib.rs", "cargo test")
        let jest = "    at Object.<anonymous> (src/a.test.ts:7:15)\n    at x (node_modules/jest/a.js:1:1)\n"
        check(TestOutput.failures(in: jest, root: root).count, 1, "node_modules を除く")
        check(TestFramework.go.command(file: "pkg/a/a_test.go"), "go test './pkg/a'", "go のファイル指定")
        check(TestFramework.swift.command(file: "Tests/FooTests.swift"), "swift test --filter 'FooTests'", "swift のファイル指定")
    }
}
