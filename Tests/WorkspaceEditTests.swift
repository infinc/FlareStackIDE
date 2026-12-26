import AppKit

private func change(_ location: Int, _ length: Int, _ text: String) -> WorkspaceEdit.Change { .init(range: NSRange(location: location, length: length), text: text) }

func workspaceEditTests() {
    NativePlugins.enabled = false
    _ = NSApplication.shared

    suite("一括処理: 範囲") {
        check(WorkspaceEdit.apply([change(4, 1, "E"), change(0, 1, "A")], to: "abcde"), "AbcdE", "編集前の位置が基準")
        check(WorkspaceEdit.apply([change(1, 0, "1"), change(1, 0, "2"), change(1, 2, "X")], to: "abcd"), "a12Xd", "同じ位置への挿入は受け取った順")
        check(WorkspaceEdit.apply([change(1, 2, "X"), change(1, 0, "1")], to: "abcd"), "a1Xd", "挿入は置き換えの前")
        check(WorkspaceEdit.apply([change(0, 2, "X"), change(2, 1, "Y")], to: "abcd"), "XYd", "隣り合う範囲")
        check(WorkspaceEdit.apply([change(0, 2, "X"), change(1, 1, "Y")], to: "abcd") == nil, "重なる範囲を断る")
        check(WorkspaceEdit.apply([change(1, 0, "Z"), change(0, 3, "X")], to: "abcd") == nil, "範囲の内側への挿入を断る")
        check(WorkspaceEdit.apply([change(3, 5, "")], to: "abcd") == nil, "本文の外を断る")
        check(WorkspaceEdit.apply([change(4, 0, "!")], to: "abcd"), "abcd!", "末尾への挿入")
    }

    let base = (try? temporaryFolder()) ?? FileManager.default.temporaryDirectory
    let savedFolder = RefactorTransaction.directory
    RefactorTransaction.directory = base.appendingPathComponent("journal")
    defer {
        RefactorTransaction.directory = savedFolder
        RefactorTransaction.beforeStep = nil
        RefactorTransaction.atPhase = nil
        RefactorTransaction.swaps = true
        try? FileManager.default.removeItem(at: base)
    }
    let bytes = { (url: URL) in try Data(contentsOf: url) }

    suite("一括処理: 文字コードと改行") {
        let codes: [(TextEncoding, String)] = [(.utf8, "日本 foo é"), (.utf8BOM, "日本 foo é"), (.utf16LE, "日本 foo 😀"), (.utf16BE, "日本 foo 😀"),
                                               (.shiftJIS, "日本語のテスト foo"), (.eucJP, "日本語の試験です foo"), (.iso2022JP, "日本語 foo"), (.latin1, "caf\u{e9} foo \u{fc}\u{e9}")]
        for (encoding, line) in codes {
            for (name, end) in [("LF", "\n"), ("CRLF", "\r\n"), ("CR", "\r")] {
                let url = base.appendingPathComponent("enc-\(encoding.id)-\(name).txt")
                let make = { (word: String) in Data(encoding.bom) + ((line.replacingOccurrences(of: "foo", with: word) + end + "foo2" + end).data(using: encoding.encoding) ?? Data()) }
                try make("foo").write(to: url)
                guard let text = TextFile.read(url, encoding: encoding)?.text else { check(false, "\(encoding.id) を読めない"); continue }
                let range = (text as NSString).range(of: "foo")
                var edit = WorkspaceEdit(title: "t")
                edit.add([.init(range: range, text: "bar")], to: url)
                let transaction = try edit.plan { _ in encoding }.transaction
                try transaction.run()
                check(try bytes(url) == make("bar"), "\(encoding.id) \(name)")
                try transaction.inverse().run()
                check(try bytes(url) == make("foo"), "\(encoding.id) \(name) を元に戻す")
            }
        }
        let mixed = base.appendingPathComponent("mixed.txt")
        try Data("foo\r\nb\nc\r".utf8).write(to: mixed)
        var edit = WorkspaceEdit(title: "t")
        edit.add([change(0, 3, "bar")], to: mixed)
        try edit.plan().transaction.run()
        check(try bytes(mixed) == Data("bar\r\nb\nc\r".utf8), "混在した改行を変えない")
        let sjis = base.appendingPathComponent("sjis.txt")
        try "日本語のテスト".data(using: .shiftJIS)!.write(to: sjis)
        var bad = WorkspaceEdit(title: "t")
        bad.add([change(0, 1, "😀")], to: sjis)
        do { _ = try bad.plan { _ in .shiftJIS }; check(false, "表せない文字を断る") } catch { check(error.localizedDescription.contains("何も変更していません"), "表せない文字を断る") }
        let link = base.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: mixed)
        var both = WorkspaceEdit(title: "t")
        both.add([change(0, 3, "x")], to: mixed)
        both.add([change(4, 1, "y")], to: link)
        check(both.files.count, 1, "リンクからの編集をまとめる")
        both.add([change(1, 1, "z")], to: mixed)
        do { _ = try both.plan(); check(false, "重なり") } catch { check(error.localizedDescription.contains("重なっている"), "重なるファイルを知らせる") }
        var viaLink = WorkspaceEdit(title: "t")
        viaLink.add([change(0, 3, "baz")], to: link)
        try viaLink.plan().transaction.run()
        check(try bytes(mixed).starts(with: Data("baz".utf8)), "リンク先を書き換える")
        check((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil, "リンクのまま")
    }

    suite("一括処理: 途中の失敗") {
        let dir = base.appendingPathComponent("steps")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let names = ["a", "b", "c"], url = { (name: String) in dir.appendingPathComponent(name) }
        func reset() throws {
            RefactorTransaction.beforeStep = nil
            RefactorTransaction.atPhase = nil
            for name in names { try Data(name.utf8).write(to: url(name)) }
        }
        func make() throws -> RefactorTransaction {
            var edit = WorkspaceEdit(title: "t")
            for name in names { edit.add([change(1, 0, "!")], to: url(name)) }
            return try edit.plan().transaction
        }
        func state() -> [String] { names.map { (try? String(contentsOf: url($0), encoding: .utf8)) ?? "-" } }
        func entries() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).count }
        for swaps in [true, false] {
            RefactorTransaction.swaps = swaps
            for failing in 0..<7 {
                try reset()
                let transaction = try make()
                var step = 0
                let hook: (String) throws -> Void = { name in
                    if name.hasPrefix("swapped:") { return }
                    defer { step += 1 }
                    if step == failing { throw RefactorFailure(message: "試験") }
                }
                RefactorTransaction.beforeStep = { if step <= 7 { try hook($0) } }
                RefactorTransaction.atPhase = hook
                var failed = false
                do { try transaction.run() } catch { failed = error.localizedDescription.contains("すべて元に戻しました") }
                check(failed, "手順 \(failing) で失敗")
                check(state(), names, "手順 \(failing) の後に元のまま")
                check(entries(), 3, "一時ファイルを残さない")
            }
            try reset()
            try make().run()
            check(state(), ["a!", "b!", "c!"], swaps ? "交換で書く" : "交換できないディスク")
        }
        RefactorTransaction.swaps = true
        try reset()
        RefactorTransaction.atPhase = { if $0 == "swapped:" + url("b").path { throw RefactorFailure(message: "無視される") } }
        try make().run()
        check(state(), ["a!", "b!", "c!"])
        try reset()
        let raced = try make()
        RefactorTransaction.beforeStep = { if $0 == url("b").path { try Data("外".utf8).write(to: url("b")) } }
        do { try raced.run(); check(false) } catch { check(error.localizedDescription.contains("ほかのアプリ"), "直前の変更を見つける") }
        check(state(), ["a", "外", "c"], "外部の変更は残し、ほかは戻す")

        try reset()
        let crashed = try make()
        RefactorTransaction.atPhase = { if $0 == "commit" { throw RefactorFailure(message: "落ちた") } }
        RefactorTransaction.beforeStep = { _ in }
        var writes = 0
        RefactorTransaction.beforeStep = { _ in writes += 1; if writes > 3 { throw RefactorFailure(message: "戻せない") } }
        do { try crashed.run(); check(false) } catch { check(error.localizedDescription.contains("一部を元に戻せませんでした"), "復元の失敗を知らせる") }
        RefactorTransaction.beforeStep = nil
        RefactorTransaction.atPhase = nil
        guard let item = RefactorTransaction.interrupted().first else { return check(false, "要復旧の記録がない") }
        check(item.journal.items.map { RefactorTransaction.state($0, item.journal) }.map { $0 == .pending }, [true, true, true], "まだ戻していない")
        try Data("自分".utf8).write(to: url("c"))
        check(RefactorTransaction.revert(item.journal, item.folder), [url("c").path], "変わったファイルは上書きしない")
        check(state(), ["a", "b", "自分"])
        check(RefactorTransaction.state(item.journal.items[2], item.journal) == .changed)
        let exported = try RefactorTransaction.export(item.journal.items[2], item.journal, item.folder)
        check(try String(contentsOf: exported, encoding: .utf8), "c", "退避した内容を横に書き出す")
        let again = try RefactorTransaction.export(item.journal.items[2], item.journal, item.folder)
        check(exported != again && state()[2] == "自分", "書き出しは上書きしない")
        try FileManager.default.removeItem(at: item.folder)
        try FileManager.default.removeItem(at: exported)
        try FileManager.default.removeItem(at: again)
    }

    suite("一括処理: 画面との連携") {
        let dir = base.appendingPathComponent("ui")
        try writeFiles(["a.txt": "foo a\n", "b.txt": "foo b\n", "c.txt": "foo c\n"], in: dir)
        let url = { (name: String) in dir.appendingPathComponent(name) }
        let read = { (name: String) in try String(contentsOf: url(name), encoding: .utf8) }
        let editor = EditorWindowController(project: Project(name: "t", path: dir.path))
        editor.open(url("a.txt"))
        let view = editor.textView
        let typing = { (text: String) in
            view.setSelectedRange(NSRange(location: view.codeLength, length: 0))
            view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            view.breakUndoCoalescing()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        typing("mine\n")
        var edit = WorkspaceEdit(title: "試験")
        for name in ["a.txt", "b.txt"] { edit.add([change(0, 3, "bar")], to: url(name)) }
        check(editor.perform(edit, done: "済み"), "実行")
        check(try [read("a.txt"), read("b.txt")], ["bar a\nmine\n", "bar b\n"], "未保存の編集を含めて書く")
        check(view.string, "bar a\nmine\n", "開いている画面へ反映")
        check(editor.current?.dirty, false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        guard let last = RefactorHistory.last(dir.path) else { return check(false, "履歴がない") }
        view.undoManager?.undo()
        check(view.string, "foo a\nmine\n", "1回の取り消しで戻る")
        editor.undoRefactor(last)
        check(try [read("a.txt"), read("b.txt")], ["foo a\nmine\n", "bar b\n"], "⌘Z の後は一括で戻さない")
        view.undoManager?.redo()
        editor.undoRefactor(last)
        check(try [read("a.txt"), read("b.txt")], ["foo a\nmine\n", "foo b\n"], "一括で戻す")
        check(view.string, "foo a\nmine\n")
        check(RefactorHistory.last(dir.path) == nil)
        typing("x")
        try "外\n".write(to: url("a.txt"), atomically: true, encoding: .utf8)
        var second = WorkspaceEdit(title: "試験")
        second.add([change(0, 3, "zzz")], to: url("b.txt"))
        check(!editor.perform(second, done: "済み"), "保存の競合があれば始めない")
        check(try read("b.txt"), "foo b\n")
        editor.finish(.disk, editor.current!)
        try RefactorHistory.reserve(dir.path)
        check(!editor.perform(second, done: "済み"), "実行中は重ねない")
        RefactorHistory.cancel(dir.path)
        check(editor.perform(second, done: "済み"))
        RefactorHistory.last(dir.path)?.discard()
        editor.window?.close()
    }
}
