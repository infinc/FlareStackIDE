import AppKit

func layoutTests() {
    NativePlugins.enabled = false
    _ = NSApplication.shared
    let p = { PaneNode.pane($0) }
    let row = { (children: [PaneNode]) in PaneNode.split(vertical: true, children: children, ratios: children.map { _ in 1 }) }
    let column = { (children: [PaneNode]) in PaneNode.split(vertical: false, children: children, ratios: children.map { _ in 1 }) }
    let problem = { (node: PaneNode) -> EditorLayout.Problem? in
        do { _ = try EditorLayout(node); return nil } catch { return error as? EditorLayout.Problem }
    }

    suite("レイアウト: 木の検証") {
        check(problem(row([p(0), p(1), p(1)])), .duplicatePane, "重複した ID")
        check(problem(row([p(0), column([p(0), p(1)])])), .duplicatePane, "メインが2つ")
        check(problem(row([p(1), p(2)])), .noMain, "メインがない")
        check(problem(row([p(0)])), .fewChildren, "子が1つ")
        check(problem(row([])), .fewChildren, "子がない")
        check(problem(.split(vertical: true, children: [p(0), p(1)], ratios: [1])), .badRatios, "比率の数")
        for bad in [0, -1, Double.nan, .infinity] {
            check(problem(.split(vertical: true, children: [p(0), p(1)], ratios: [1, bad])), .badRatios, "比率 \(bad)")
        }
        check(problem(row([p(0), column([p(1), row([p(2), column([p(3), p(4)])])])])) == nil, "深さ4")
        check(problem(row([p(0), column([p(1), row([p(2), column([p(3), row([p(4), p(5)])])])])])), .tooDeep, "深さ5")
        check(problem(row((0...EditorLayout.maxPanes).map(p))), .tooMany, "数の上限")
        check(try EditorLayout(.split(vertical: true, children: [p(0), p(1)], ratios: [1, 3])).root, .split(vertical: true, children: [p(0), p(1)], ratios: [0.25, 0.75]), "合計1")
        check(try EditorLayout(row([p(0), row([p(1), p(2)])])).root, .split(vertical: true, children: [p(0), p(1), p(2)], ratios: [0.5, 0.25, 0.25]), "同じ向きをまとめる")
    }

    suite("レイアウト: 操作") {
        var layout = try EditorLayout().inserting(1, beside: 0, edge: .right)
        layout = try layout.inserting(2, beside: 1, edge: .down)
        layout = try layout.inserting(3, beside: 0, edge: .left)
        check(layout.ids, [3, 0, 1, 2])
        check(layout.neighbor(of: 2), 1)
        check(layout.neighbor(of: 3), 0)
        check(layout.removing(2).ids, [3, 0, 1])
        guard case .split(true, let children, _) = layout.removing(2).root else { return check(false) }
        check(children.count, 3, "子が1つの分割は親にまとめる")
        check(layout.removing(0), layout, "メインは消さない")
        check([1, 2, 3].reduce(layout) { $0.removing($1) }, EditorLayout(), "最後はメイン")
        check(layout.turning(2).ids.count, 4, "向きを変えても減らない")
        layout.setRatios([1, 2, 1], at: [])
        guard case .split(_, _, let ratios) = layout.root else { return check(false) }
        check(ratios, [0.25, 0.5, 0.25])
        let same = layout
        layout.setRatios([1, 2], at: [])
        layout.setRatios([1, 1], at: [9, 9])
        check(layout, same, "合わない比率は無視")
        let data = try JSONEncoder().encode(layout.root)
        check(try JSONDecoder().decode(PaneNode.self, from: data), layout.root, "書き出しと読み込み")
        var random = EditorLayout()
        var generator = SystemRandomNumberGenerator()
        for id in 1...400 {
            if Bool.random(using: &generator), let target = random.ids.randomElement(), let next = try? random.inserting(id, beside: target, edge: PaneEdge.allCases.randomElement()!) {
                random = next
            } else if let target = random.ids.randomElement() { random = random.removing(target).turning(random.ids.randomElement()!) }
            if EditorLayout.depth(random.root) > EditorLayout.maxDepth || (try? EditorLayout(random.root)) == nil { check(false, "不正な木 \(random)"); break }
        }
        check(random.ids.contains(0), "ランダムな操作")
    }

    suite("レイアウト: 大きさ") {
        check(EditorLayout.lengths(total: 1000, ratios: [0.5, 0.5], minimums: [240, 240]), [500, 500])
        check(EditorLayout.lengths(total: 1000, ratios: [0.1, 0.9], minimums: [240, 240]), [240, 760], "最小を先に確保")
        check(EditorLayout.lengths(total: 400, ratios: [0.1, 0.9], minimums: [240, 240]), [200, 200], "入らなければ均等")
        check(EditorLayout.lengths(total: 720, ratios: [0.1, 0.1, 0.8], minimums: [240, 240, 240]), [240, 240, 240])
        check(EditorLayout.minimum(row([p(0), column([p(1), p(2)])])), NSSize(width: 481, height: 241))
        let split = PaneSplitView(frame: NSRect(x: 0, y: 0, width: 1001, height: 400))
        let views = [NSView(), NSView()]
        let minimums = [EditorLayout.minimum, EditorLayout.minimum]
        split.arrange(views, vertical: true, ratios: [0.3, 0.7], minimums: minimums)
        check(views.map(\.frame.width), [300, 700], "比率")
        split.setFrameSize(NSSize(width: 401, height: 400))
        check(views.map(\.frame.width), [200, 200], "狭いと均等")
        split.setFrameSize(NSSize(width: 2001, height: 400))
        check(views.map(\.frame.width), [600, 1400], "広がると元の比率")
        check(split.splitView(split, constrainMinCoordinate: 0, ofSubviewAt: 0), 240)
        check(split.splitView(split, constrainMaxCoordinate: 2000, ofSubviewAt: 0), 1760)
    }

    let defaults = UserDefaults.standard
    suite("レイアウト: 画面") {
        let dir = try temporaryFolder()
        let stacked = defaults.object(forKey: "Editor.SplitStacked")
        defaults.removeObject(forKey: "Editor.SplitStacked")
        defer {
            try? FileManager.default.removeItem(at: dir)
            defaults.set(stacked, forKey: "Editor.SplitStacked")
        }
        let names = (0..<10).map { "f\($0).txt" }
        try writeFiles(Dictionary(uniqueKeysWithValues: names.map { ($0, String(repeating: "\($0) line\n", count: 300)) }), in: dir)
        let url = { (index: Int) in dir.appendingPathComponent(names[index]) }
        let make = { (width: CGFloat) -> EditorWindowController in
            let editor = EditorWindowController(project: Project(name: "t", path: dir.path))
            editor.window?.setFrame(NSRect(x: 0, y: 0, width: width, height: 900), display: false)
            editor.window?.contentView?.layoutSubtreeIfNeeded()
            return editor
        }
        let editor = make(1900)
        for index in 0..<3 { editor.open(url(index)) }
        editor.splitRight(nil)
        check(editor.panes.count, 1, "右に分割")
        check(editor.splitPane?.current === editor.current, "同じ本文")
        let first = editor.activePaneID
        check(first != 0, "新しい画面へ移る")
        editor.splitDown(nil)
        let second = editor.activePaneID
        editor.window?.contentView?.layoutSubtreeIfNeeded()
        check(editor.pane(.up, of: second), first)
        check(editor.pane(.down, of: first), second)
        check(editor.pane(.left, of: second), 0)
        check(editor.pane(.right, of: second) == nil)
        check(editor.panes[second]!.frame.height > 200, "下の画面の高さ \(editor.panes[second]!.frame)")
        editor.moveTab(url(0), from: 0, to: second)
        check(editor.openURLs.map(\.lastPathComponent), ["f1.txt", "f2.txt"], "タブを移す")
        check(editor.panes[second]?.current?.url.lastPathComponent, "f0.txt")
        check(editor.activePaneID, second, "移した先へ")
        editor.openBesideItem(NSMenuItem())
        check(editor.panes[first]?.current?.url.lastPathComponent, "f0.txt", "今いる画面のファイルを並べる")
        editor.panes[first]?.closeTabs(keeping: [url(2)])
        editor.panes[first]?.open(editor.documents.buffer(for: url(2)))
        editor.moveTab(url(2), from: first, to: 0)
        check(editor.panes[first] == nil, "空になった元の画面を閉じる")
        check(editor.activePaneID, 0)
        editor.focusPane(second)
        editor.panes[second]?.closeAll()
        check(editor.panes.isEmpty && editor.activePaneID == 0, "最後はメイン")
        editor.closeAllTabs()
        check(editor.paneView(0)?.superview != nil, "メインは空でも残る")

        for index in 0..<8 { editor.openInNewSplit(url(index), beside: index == 0 ? 0 : editor.activePaneID, edge: index % 2 == 0 ? .right : .down) }
        check(1 + editor.panes.count <= EditorLayout.maxPanes, "上限 \(editor.panes.count)")
        editor.window?.close()

        let narrow = make(700)
        narrow.open(url(0))
        narrow.open(url(1))
        let width = narrow.editorSplit.bounds.width
        for _ in 0..<4 { narrow.splitRight(nil) }
        check(CGFloat(1 + narrow.panes.count) * 240 <= max(width, 240) + 8, "入らない分割は作らない \(width) \(narrow.panes.count)")
        narrow.window?.close()
    }

    suite("レイアウト: 復元") {
        let dir = try temporaryFolder()
        try writeFiles(["a.txt": String(repeating: "a\n", count: 400), "b.txt": "b\nb\n", "s/c.txt": "c\n"], in: dir)
        let project = Project(name: "t", path: dir.path)
        let make = { () -> EditorWindowController in
            let editor = EditorWindowController(project: project)
            editor.window?.setFrame(NSRect(x: 0, y: 0, width: 1800, height: 900), display: false)
            editor.window?.contentView?.layoutSubtreeIfNeeded()
            return editor
        }
        let url = { (name: String) in dir.appendingPathComponent(name) }
        let one = make()
        let good = SessionCoordinator.goodKey(one)
        defer {
            defaults.removeObject(forKey: good)
            try? FileManager.default.removeItem(at: dir)
        }
        one.open(url("a.txt"))
        one.textView.setSelectedRange(NSRange(location: 600, length: 2))
        one.textView.scrollRangeToVisible(NSRange(location: 600, length: 2))
        one.splitRight(nil)
        one.openInNewSplit(url("b.txt"), edge: .down)
        one.panes[one.activePaneID]?.open(one.documents.buffer(for: url("s/c.txt")))
        one.paneLayout.setRatios([0.7, 0.3], at: [])
        let saved = one.captureSession(outside: false), data = try JSONEncoder().encode(saved)
        one.window?.close()

        let two = make()
        check(SessionCoordinator.restore(two, from: data), "復元")
        check(two.captureSession(outside: false), saved, "同じ配置・タブ・選択・位置")
        check(two.textView.selectedRange(), NSRange(location: 600, length: 2))
        check(SessionCoordinator.claim(two, as: .relaunch) && !SessionCoordinator.claim(two, as: .plugin), "担当は1つ")
        two.window?.close()

        let three = make()
        check(SessionCoordinator.restore(three, from: Data("壊れた".utf8)), "最後に正常だった記録")
        check(three.paneLayout, two.window == nil ? three.paneLayout : try saved.checked())
        check(three.openURLs.map(\.lastPathComponent), ["a.txt"])
        three.window?.close()

        try FileManager.default.removeItem(at: url("b.txt"))
        try FileManager.default.removeItem(at: url("s/c.txt"))
        let four = make()
        check(SessionCoordinator.restore(four, from: data))
        check(four.panes.count, 1, "ファイルのない画面は作らない")
        four.window?.close()

        defaults.removeObject(forKey: good)
        let five = make()
        check(!SessionCoordinator.restore(five, from: Data("{}".utf8).dropLast()), "どれも使えなければメインだけ")
        check(five.panes.isEmpty && five.openURLs.isEmpty)
        var stray = saved
        stray.panes.append(.init(id: 99, files: ["a.txt"]))
        check(!SessionCoordinator.restore(five, from: try JSONEncoder().encode(stray)), "存在しない画面を指すタブ")
        check(defaults.data(forKey: good) == nil, "失敗した記録は残さない")
        let old = #"{"left":["a.txt"],"leftSelected":"a.txt","right":["a.txt"],"rightSelected":"a.txt","cursors":{"a.txt":[10,1,0]}}"#
        check(SessionCoordinator.restore(five, from: Data(old.utf8)), "以前の Session Restore の記録")
        check(five.panes.count, 1)
        check(five.textView.selectedRange(), NSRange(location: 10, length: 1))
        five.window?.close()

        let relaunch = try JSONDecoder().decode([RelaunchSession.Window].self, from: JSONSerialization.data(withJSONObject: [
            ["project": JSONSerialization.jsonObject(with: JSONEncoder().encode(project)), "files": [url("a.txt").path, "/no/such"], "current": url("a.txt").path, "cursor": 7],
        ]))
        var six: EditorWindowController?
        RelaunchSession.restore(relaunch) { _ in six = make(); return six! }
        check(six?.openURLs.map(\.lastPathComponent), ["a.txt"], "以前の再起動の記録")
        check(six?.textView.selectedRange().location, 7)
        check(RelaunchSession.capture([six!]).first?.session?.panes.first?.files, ["a.txt"])
        six?.window?.close()
    }

    suite("統合: 8画面・一括の名前変更・設定・再起動") {
        let base = try temporaryFolder(), dir = base.appendingPathComponent("p")
        let journal = RefactorTransaction.directory
        RefactorTransaction.directory = base.appendingPathComponent("journal")
        defer {
            RefactorTransaction.directory = journal
            try? FileManager.default.removeItem(at: base)
        }
        try writeFiles(["a.swift": "func alpha() {}\nalpha()\n", "b.swift": "alpha()\n"], in: dir)
        let a = dir.appendingPathComponent("a.swift"), b = dir.appendingPathComponent("b.swift")
        let project = Project(name: "t", path: dir.path)
        let make = { () -> EditorWindowController in
            let editor = EditorWindowController(project: project)
            editor.window?.setFrame(NSRect(x: 0, y: 0, width: 2300, height: 1300), display: false)
            editor.window?.contentView?.layoutSubtreeIfNeeded()
            return editor
        }
        let editor = make()
        let good = SessionCoordinator.goodKey(editor)
        defer { defaults.removeObject(forKey: good) }
        editor.open(a)
        for edge in [PaneEdge.right, .right, .right] { editor.addPane(beside: editor.paneLayout.ids.last, edge: edge)?.open(editor.current!) }
        for id in editor.paneLayout.ids { editor.addPane(beside: id, edge: .down)?.open(editor.current!) }
        check(1 + editor.panes.count, 8, "8画面")
        let texts = [editor.textView] + editor.splitPanes.map(\.textView)
        texts[5].setSelectedRange(NSRange(location: 0, length: 0))
        texts[5].insertText("// 編集\n", replacementRange: NSRange(location: 0, length: 0))
        check(Set(texts.map(\.string)), ["// 編集\nfunc alpha() {}\nalpha()\n"], "全画面に反映")
        let before = editor.textView.string
        var rename = WorkspaceEdit(title: "名前の変更")
        for (url, text) in [(a, before), (b, "alpha()\n")] {
            let expression = try NSRegularExpression(pattern: "alpha")
            rename.add(expression.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map { .init(range: $0.range, text: "omega") }, to: url)
        }
        check(editor.perform(rename, done: "済み"), "一括の変更")
        check(Set(texts.map(\.string)), [before.replacingOccurrences(of: "alpha", with: "omega")], "名前の変更が全画面に")
        check(try String(contentsOf: b, encoding: .utf8), "omega()\n")
        guard let last = RefactorHistory.last(dir.path) else { return check(false, "履歴がない") }
        editor.undoRefactor(last)
        check(Set(texts.map(\.string)), [before], "まとめて元に戻す")
        check(try String(contentsOf: b, encoding: .utf8), "alpha()\n")
        try ProjectSettings.of(dir).set("indentStyle", "tab")
        check(ScopedSettings.indentUnit(file: a, root: dir), "\t", "設定の変更")
        texts[2].setSelectedRange(NSRange(location: 3, length: 2))
        check(editor.saveAll() == nil)
        let windows = RelaunchSession.capture([editor]), layout = editor.paneLayout
        editor.window?.close()
        var next: EditorWindowController?
        RelaunchSession.restore(try JSONDecoder().decode([RelaunchSession.Window].self, from: JSONEncoder().encode(windows))) { _ in next = make(); return next! }
        check(next?.paneLayout, layout, "再起動後の配置")
        check(next.map { Set([$0.textView.string] + $0.splitPanes.map(\.textView.string)) }, [before], "再起動後の本文")
        check(next?.splitPanes[1].textView.selectedRange(), NSRange(location: 3, length: 2), "選択範囲")
        next?.window?.close()
    }
}
