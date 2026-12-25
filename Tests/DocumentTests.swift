import AppKit

private func pump(_ seconds: TimeInterval = 0.02) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

private func type(_ text: String, at location: Int, in view: NSTextView) {
    view.setSelectedRange(NSRange(location: location, length: 0))
    view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    view.breakUndoCoalescing()
    pump()
}

private final class Viewer: NSObject, BufferViewing, NSTextViewDelegate {
    let bufferTextView: NSTextView = CodeScrollView.make().documentView as! NSTextView
    var notified = 0
    func bufferEditedElsewhere(_ buffer: Buffer) { notified += 1 }
}

func documentTests() {
    NativePlugins.enabled = false
    _ = NSApplication.shared
    let defaults = UserDefaults.standard
    let autosave = defaults.object(forKey: "Autosave.Enabled")
    let recovery = Recovery.directoryOverride
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("fs-tests-recovery-\(UUID().uuidString)")
    Recovery.directoryOverride = scratch
    defer {
        defaults.set(autosave, forKey: "Autosave.Enabled")
        Recovery.directoryOverride = recovery
        try? FileManager.default.removeItem(at: scratch)
    }

    func editor(_ files: [String: String]) throws -> (EditorWindowController, (String) -> URL) {
        let dir = try temporaryFolder()
        for (name, text) in files { try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let editor = EditorWindowController(project: Project(name: "t", path: dir.path))
        editor.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
        return (editor, { dir.appendingPathComponent($0) })
    }

    suite("ドキュメント: タブの往復") {
        let long = (0..<400).map { "line \($0)" }.joined(separator: "\n")
        let (e, url) = try editor(["a.txt": long, "b.txt": "bbb"])
        e.open(url("a.txt"))
        e.window?.contentView?.layoutSubtreeIfNeeded()
        type("X", at: 1500, in: e.textView)
        e.textView.scrollRangeToVisible(NSRange(location: 1500, length: 0))
        let top = e.scrollView.contentView.bounds.minY
        check(top > 0, "スクロールした")
        e.open(url("b.txt"))
        type("Y", at: 0, in: e.textView)
        check(e.textView.string, "Ybbb")
        e.open(url("a.txt"))
        check(e.textView.selectedRange(), NSRange(location: 1501, length: 0), "カーソルが戻る")
        check(abs(e.scrollView.contentView.bounds.minY - top) < 2, "スクロールが戻る \(top) → \(e.scrollView.contentView.bounds) \(e.textView.frame)")
        check(e.textView.undoManager === e.current?.undo, "ファイルごとの履歴")
        e.textView.undoManager?.undo()
        check(e.textView.string == long, "往復後に取り消せる")
        check(e.buffers[url("b.txt")]?.text, "Ybbb", "別のファイルは変わらない")
        e.textView.undoManager?.redo()
        check(e.textView.string.count, long.count + 1, "やり直し")
        e.window?.close()
    }

    suite("ドキュメント: 同じファイルを並べる") {
        let (e, url) = try editor(["a.txt": "abc", "b.txt": "bbb"])
        e.open(url("a.txt"))
        e.openBeside(url("a.txt"))
        guard let pane = e.splitPane else { return check(false, "分割がない") }
        check(e.isOpen(url("a.txt")) && pane.contains(url("a.txt")), "両方で開く")
        check(e.textView.textStorage === pane.textView.textStorage, "本文は1つ")
        check(e.documents.all.count, 1)
        let revision = e.current!.revision
        type("X", at: 3, in: pane.textView)
        check(e.textView.string, "abcX")
        check(e.current!.revision, revision + 1, "1回だけ進む")
        check(e.seenRevision, e.current!.revision, "ほかの画面へ届く")
        type("Y", at: 0, in: e.textView)
        e.open(url("b.txt"))
        pane.textView.undoManager?.undo()
        check(pane.textView.string, "abcX", "別の画面の編集を戻す")
        check(e.textView.string, "bbb", "表示中の別ファイルは変わらない")
        pane.textView.undoManager?.undo()
        check(pane.textView.string, "abc")
        e.open(url("a.txt"))
        type("Z", at: 0, in: e.textView)
        pane.closeAll()
        check(e.splitPanes.count, 0, "分割を閉じる")
        check(e.current?.dirty, true, "ほかの画面で開いていれば閉じても保存しない")
        check(e.current?.storage.layoutManagers.count, 1, "閉じた画面は本文から外れる")
        e.textView.undoManager?.undo()
        check(e.textView.string, "abc", "分割を閉じた後も戻せる")
        e.window?.close()
    }

    suite("ドキュメント: 通知は1回") {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try "abc".write(to: file, atomically: true, encoding: .utf8)
        let buffer = Buffer(url: file)
        let one = Viewer(), two = Viewer()
        for viewer in [one, two] {
            buffer.attach(viewer)
            CodeView.attach(viewer.bufferTextView, to: buffer.storage)
        }
        buffer.edit([(NSRange(location: 0, length: 1), "xy"), (NSRange(location: 3, length: 0), "!")], name: "試験")
        buffer.touch(origin: one)
        buffer.touch(origin: one)
        check(buffer.text, "xybc!")
        check([one.notified, two.notified], [0, 1], "発生元には送らない")
        CodeView.style(one.bufferTextView)
        buffer.didEdit(origin: nil)
        check([one.notified, two.notified], [0, 1], "属性だけの変更は送らない")
        pump()
        buffer.undo.undo()
        check(buffer.text, "abc", "複数範囲を1回で戻す")
        two.bufferTextView.setSelectedRange(NSRange(location: 3, length: 0))
        buffer.edit([(NSRange(location: 0, length: 0), "12")])
        check(two.bufferTextView.selectedRange().location, 5, "ほかの画面のカーソルがずれない")
        check(!buffer.edit([]), "空の編集")
        weak var storage: NSTextStorage?
        var count = 0
        let watch = StorageWatch(buffer.storage) { _ in count += 1 }
        autoreleasepool {
            let other = NSTextStorage(string: "a")
            storage = other
            watch.watch(other)
            buffer.edit([(NSRange(location: 0, length: 0), "z")])
            other.replaceCharacters(in: NSRange(location: 0, length: 0), with: "b")
            check(count, 1, "切り替えたら前の本文は見ない")
            watch.stop()
            other.replaceCharacters(in: NSRange(location: 0, length: 0), with: "c")
        }
        check(count, 1, "止めたら届かない")
        check(storage == nil, "監視は本文を残さない")
    }

    suite("ドキュメント: 同一判定") {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Name.txt"), link = dir.appendingPathComponent("link.txt"), hard = dir.appendingPathComponent("hard.txt")
        try "a".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try FileManager.default.linkItem(at: file, to: hard)
        let id = DocumentID.of(file)
        check(DocumentID.of(link) == id, "シンボリックリンク")
        check(DocumentID.of(hard) != id, "ハードリンクは別")
        let sensitive = (try? dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == true
        check((DocumentID.of(dir.appendingPathComponent("name.TXT")) == id) != sensitive, "大文字・小文字はディスクに従う")
        let store = DocumentStore()
        let buffer = store.buffer(for: file)
        check(store.buffer(for: link) === buffer, "リンクからも同じ本文")
        try "b".write(to: file, atomically: true, encoding: .utf8)
        check(DocumentID.of(file) == id, "アトミックな保存の後も同じ")
    }

    suite("ドキュメント: 移動と履歴") {
        let (e, url) = try editor(["a.txt": "abc", "b.txt": "bbb"])
        e.open(url("a.txt"))
        e.open(url("b.txt"))
        e.openBeside(url("b.txt"))
        type("X", at: 3, in: e.textView)
        check(e.saveAll() == nil)
        let buffer = e.current
        try FileManager.default.moveItem(at: url("b.txt"), to: url("c.txt"))
        e.reopenTabs { $0 == url("b.txt") ? url("c.txt") : $0 }
        check(e.openURLs.map(\.lastPathComponent), ["a.txt", "c.txt"], "タブの順を保つ")
        check(e.current === buffer && e.splitPane?.current === buffer, "同じ本文のまま")
        e.textView.undoManager?.undo()
        check(e.textView.string, "bbb", "移動後も戻せる")
        check(e.saveAll() == nil)
        check(try String(contentsOf: url("c.txt"), encoding: .utf8), "bbb", "新しい場所に保存")
        check(!FileManager.default.fileExists(atPath: url("b.txt").path), "古い場所には作らない")
        e.reopenTabs { $0 == url("c.txt") ? nil : $0 }
        check(e.openURLs.map(\.lastPathComponent), ["a.txt"])
        check(e.splitPanes.count, 0, "なくなったファイルの分割を閉じる")
        e.window?.close()
    }

    suite("ドキュメント: 外部の変更と競合") {
        let (e, url) = try editor(["a.txt": "one\ntwo\n"])
        e.open(url("a.txt"))
        let buffer = e.current!
        try "one\nTWO\n".write(to: url("a.txt"), atomically: true, encoding: .utf8)
        e.reloadExternal([url("a.txt").standardizedFileURL.path])
        check(e.textView.string, "one\nTWO\n", "未編集なら読み込む")
        check(!buffer.dirty)
        pump()
        e.textView.undoManager?.undo()
        check(e.textView.string, "one\ntwo\n", "外部の変更も戻せる")
        check(buffer.dirty, true)
        try "disk\n".write(to: url("a.txt"), atomically: true, encoding: .utf8)
        e.reloadExternal([url("a.txt").standardizedFileURL.path])
        check(e.textView.string, "one\ntwo\n", "未保存の編集は残す")
        check((e.saveAll() as? SaveConflict)?.kind == .changed, "上書きしない")
        check(try String(contentsOf: url("a.txt"), encoding: .utf8), "disk\n")
        check(Recovery.pending().count, 1, "本文を退避する")
        e.finish(.disk, buffer)
        check(buffer.text, "disk\n", "ディスクの版")
        check(Recovery.pending().count, 0)
        type("X", at: 0, in: e.textView)
        try "again\n".write(to: url("a.txt"), atomically: true, encoding: .utf8)
        e.finish(.mine, buffer)
        check(try String(contentsOf: url("a.txt"), encoding: .utf8), "Xdisk\n", "自分の版")
        check(!buffer.dirty)
        type("Y", at: 0, in: e.textView)
        try "YXdisk\n".write(to: url("a.txt"), atomically: true, encoding: .utf8)
        check(e.saveAll() == nil, "同じ内容なら競合にしない")
        type("Z", at: 0, in: e.textView)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url("a.txt").path)
        check(e.saveAll() == nil, "更新日時だけの違いは競合にしない")
        try FileManager.default.removeItem(at: url("a.txt"))
        e.reloadExternal([])
        check(buffer.missing, "削除に気付く")
        type("W", at: 0, in: e.textView)
        check((e.saveAll() as? SaveConflict)?.kind == .deleted, "作り直さない")
        check(!FileManager.default.fileExists(atPath: url("a.txt").path))
        e.finish(.mine, buffer)
        check(try String(contentsOf: url("a.txt"), encoding: .utf8), "WZYXdisk\n", "選べば作り直す")
        check(!buffer.missing)
        e.window?.close()
    }

    suite("ドキュメント: 自動保存と変換中の文字") {
        let (e, url) = try editor(["a.txt": "abc"])
        e.open(url("a.txt"))
        let view = e.textView
        view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 3, length: 0))
        check(view.hasMarkedText(), "変換中")
        e.current?.scheduleSave()
        pump(0.7)
        check(try String(contentsOf: url("a.txt"), encoding: .utf8), "abc", "確定まで待つ")
        view.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
        pump(0.7)
        check(try String(contentsOf: url("a.txt"), encoding: .utf8), "abc日本", "確定後に保存")
        view.undoManager?.undo()
        check(view.string, "abc", "確定を1回で戻す")
        view.setCarets([0, 3])
        view.multiInsert("-")
        check(view.string, "-abc-")
        e.window?.close()
    }

    suite("ドキュメント: 画面と履歴の解放") {
        let (e, url) = try editor(["a.txt": "abc"])
        weak var pane: SplitPane?
        weak var buffer: Buffer?
        autoreleasepool {
            e.open(url("a.txt"))
            buffer = e.current
            type("X", at: 0, in: e.textView)
            e.openBeside(url("a.txt"))
            pane = e.splitPane
            e.window?.contentView?.layoutSubtreeIfNeeded()
            e.splitPane?.closeAll()
        }
        for _ in 0..<20 where pane != nil { autoreleasepool { pump() } }
        check(pane == nil, "閉じた分割が残らない")
        check(buffer != nil && buffer?.undo.canUndo == true, "開いている間は履歴が残る")
        autoreleasepool { e.closeTab(url("a.txt")) }
        for _ in 0..<20 where buffer != nil { autoreleasepool { pump() } }
        check(buffer == nil, "最後の画面を閉じたら履歴ごと捨てる")
        e.window?.close()
    }
}
