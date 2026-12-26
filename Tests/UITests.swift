import AppKit

func uiTests() {
    NativePlugins.enabled = false
    _ = NSApplication.shared
    suite("UI: 編集画面と分割") {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let names = ["a.txt", "b.txt", "c.txt", "d.txt", "e.txt"]
        for name in names { try "\(name)\n".write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let url = { (name: String) in dir.appendingPathComponent(name) }
        let editor = EditorWindowController(project: Project(name: "t", path: dir.path))
        editor.window?.setFrame(NSRect(x: 0, y: 0, width: 2300, height: 800), display: false)
        editor.open(url("a.txt"))
        editor.open(url("b.txt"))
        check(editor.openURLs.map(\.lastPathComponent), ["a.txt", "b.txt"], "タブの順")
        check(editor.fileURL?.lastPathComponent, "b.txt", "選んでいるファイル")
        check(editor.textView.string, "b.txt\n", "本文")

        editor.openInNewSplit(url("c.txt"))
        check(editor.splitPanes.count, 1, "1つ目の分割")
        check(editor.editorSplit.arrangedSubviews.count, 2, "分割の数")
        editor.openInNewSplit(url("b.txt"))
        check(editor.splitPanes.count, 2, "タブを2つ目の分割へ")
        check(editor.openURLs.map(\.lastPathComponent), ["a.txt"], "移したタブは左から消える")
        check(editor.fileURL?.lastPathComponent, "a.txt", "残りのタブを選ぶ")
        editor.openInNewSplit(url("d.txt"))
        check(editor.splitPanes.count, 3, "3つ目の分割")
        check(editor.allSplitURLs.map(\.lastPathComponent), ["b.txt", "d.txt", "c.txt"], "移したタブは元の画面の隣")

        editor.window?.contentView?.layoutSubtreeIfNeeded()
        editor.evenSplits(nil)
        let widths = editor.editorSplit.arrangedSubviews.map(\.frame.width)
        check((widths.max() ?? 0) - (widths.min() ?? 0) <= 2, "幅をそろえる \(widths)")

        editor.open(url("d.txt"))
        check(editor.fileURL?.lastPathComponent, "a.txt", "分割で開いているファイルは分割で選ぶ")

        _ = editor.splitPane?.take(url("b.txt"))
        check(editor.splitPanes.count, 2, "空になった分割を閉じる")
        check(editor.splitPane?.fileURL?.lastPathComponent, "d.txt", "残りの分割を繰り上げる")
        check(editor.editorSplit.arrangedSubviews.count, 3, "分割のビュー")

        editor.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        check(editor.current?.dirty, true, "編集で未保存になる")
        check(editor.saveAll() == nil, "保存")
        check(try String(contentsOf: url("a.txt"), encoding: .utf8), "xa.txt\n", "保存した内容")

        editor.toggleSplitOrientation(nil)
        check(editor.editorSplit.isVertical, false, "上下に切り替え")
        editor.toggleSplitOrientation(nil)
        check(editor.editorSplit.isVertical, true, "左右に戻す")
        editor.window?.close()
        check(editor.panes.isEmpty, "閉じたら分割の表を消す")
    }
    suite("UI: 設定画面の検索先") {
        let view = PreferencesView()
        guard let tabs = firstSubview(of: NSTabView.self, in: view) else { return check(false, "タブがない") }
        for entry in SettingsIndex.core {
            if !entry.tab.isEmpty { tabs.selectTabViewItem(withIdentifier: entry.tab) }
            check(SettingsIndex.find(entry.anchor, in: view) != nil, "\(entry.title) の項目がある")
        }
    }
    suite("UI: 行間のスライダー") {
        let defaults = UserDefaults.standard, saved = defaults.object(forKey: "Editor.LineSpacing")
        defer { defaults.set(saved, forKey: "Editor.LineSpacing") }
        defaults.set(3.0, forKey: "Editor.LineSpacing")
        let view = PreferencesView()
        firstSubview(of: NSTabView.self, in: view)?.selectTabViewItem(withIdentifier: "フォント")
        func find(_ root: NSView) -> NSSlider? {
            if let slider = root as? NSSlider, slider.maxValue == Settings.lineSpacingRange.upperBound { return slider }
            return root.subviews.lazy.compactMap(find).first
        }
        guard let slider = find(view) else { return check(false, "スライダーがない") }
        check(slider.doubleValue, 3, "以前の選択式の値を引き継ぐ")
        var changes = 0
        let token = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: nil) { _ in changes += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        for value in [4.4, 4.45, 4.6] {
            slider.doubleValue = value
            _ = slider.target?.perform(slider.action, with: slider)
        }
        check(Settings.editorLineSpacing, 4.5, "0.5pt 刻みで保存する")
        check(changes, 1, "同じ値では知らせない")
        Settings.lineSpacing = 99
        check(Settings.editorLineSpacing, 20, "上限")
        Settings.lineSpacing = -1
        check(Settings.editorLineSpacing, 0, "下限")
    }
    suite("UI: 大タブの幅のスライダー") {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: "BigTab.Width"), defaults.object(forKey: "BigTab.Height"))
        defer {
            defaults.set(saved.0, forKey: "BigTab.Width")
            defaults.set(saved.1, forKey: "BigTab.Height")
        }
        defaults.removeObject(forKey: "BigTab.Width")
        defaults.removeObject(forKey: "BigTab.Height")
        let view = PreferencesView()
        var sliders: [NSSlider] = []
        func collect(_ root: NSView) {
            if let slider = root as? NSSlider, slider.maxValue == Settings.bigTabWidthRange.upperBound || slider.maxValue == Settings.bigTabHeightRange.upperBound { sliders.append(slider) }
            root.subviews.forEach(collect)
        }
        firstSubview(of: NSTabView.self, in: view)?.selectTabViewItem(withIdentifier: "大タブ")
        collect(view)
        guard let width = sliders.first(where: { $0.maxValue == Settings.bigTabWidthRange.upperBound }),
              let height = sliders.first(where: { $0.maxValue == Settings.bigTabHeightRange.upperBound }) else { return check(false, "スライダーがない") }
        width.doubleValue = 56
        _ = width.target?.perform(width.action, with: width)
        check(Settings.bigTabWidth, 56, "幅のスライダーが保存される")
        check(width.doubleValue, 56, "スライダーが元の値に戻らない")
        height.doubleValue = 48
        _ = height.target?.perform(height.action, with: height)
        check(Settings.bigTabHeight, 48, "太さのスライダーが保存される")
        check(Settings.bigTabWidth, 56, "太さを動かしても幅は変わらない")
    }
}

func firstSubview<T: NSView>(of type: T.Type, in root: NSView) -> T? {
    if let match = root as? T { return match }
    return root.subviews.lazy.compactMap { firstSubview(of: type, in: $0) }.first
}

var capiClicks = 0
var capiEvents: [String] = []

func hostAPIUITests() {
    suite("C の API v5（行の取得と範囲の置換）") {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        view.isEditable = true
        view.string = "a\nb\nc\n"
        view.setSelectedRange(NSRange(location: 0, length: 4))
        let json = HostAPI.selectedLines(in: view, path: "/x.py").flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        check(json?["text"] as? String, "a\nb\n", "選択を含む行の範囲")
        check(json?["rangeLength"] as? Int, 4, "改行で終わる選択は次の行を含めない")
        check(json?["endsWithNewline"] as? Bool, true, "選択が改行で終わる")
        check(HostAPI.replace(in: view, range: NSRange(location: 0, length: 4), with: "# a\n# b\n", selection: NSRange(location: 0, length: 8), undoName: "テスト"), 0, "範囲を置換")
        check(view.string, "# a\n# b\nc\n", "置換後の本文")
        check(view.selectedRange(), NSRange(location: 0, length: 8), "置換後の選択")
        check(HostAPI.replace(in: view, range: NSRange(location: 0, length: 999), with: "x", selection: NSRange(location: 0, length: 0), undoName: nil), -1, "範囲外は断る")
        view.isEditable = false
        check(HostAPI.replace(in: view, range: NSRange(location: 0, length: 1), with: "x", selection: NSRange(location: 0, length: 0), undoName: nil), -1, "編集できないときは断る")
        check(HostAPI.events.contains("toggle_comment"), "toggle_comment を購読できる")
    }

    suite("C の API v2 / v3 / v4 / v5") {
        check(HostAPI.version, 6, "版")
        HostAPI.loading = "demo"
        let click: HostAPI.Callback = { _ in capiClicks += 1 }
        let listen: HostAPI.EventCallback = { _, json in capiEvents.append(json.map { String(cString: $0) } ?? "") }
        check(HostAPI.registerButton("go", "star", "星", .strip, click, nil), 0, "ボタンの登録")
        check(HostAPI.registerButton("bad id!", "star", "", .strip, click, nil), -1, "id の形式")
        check(HostAPI.registerButton("x", "no.such.symbol.zzz", "", .strip, click, nil), -1, "SF Symbols にない名前")
        check(HostAPI.listen("file_opened", listen, nil), 0, "イベントの登録")
        check(HostAPI.listen("unknown", listen, nil), -1, "知らないイベント")
        HostAPI.loading = nil
        check(HostAPI.registerButton("late", "star", "", .strip, click, nil), -1, "読み込み中以外は登録できない")
        HostAPI.emit("demo", "file_opened", ["path": "/a"])
        HostAPI.emit("other", "file_opened", ["path": "/b"])
        check(capiEvents, [#"{"path":"\/a"}"#], "自分のイベントだけ届く")

        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try "1\n2\n3\n".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let editor = EditorWindowController(project: Project(name: "t", path: dir.path))
        editor.open(dir.appendingPathComponent("a.txt"))
        let addon = CAPIWindowAddon(editor: editor, plugin: "demo")
        let button = firstSubview(of: ToolStripButton.self, in: editor.window!.contentView!, where: { $0.toolTip == "星" })
        check(button != nil, "左の列にボタンが出る")
        button?.performClick(nil)
        check(capiClicks, 1, "押すとコールバックを呼ぶ")
        check(CAPIWindowAddon.addon(for: editor, plugin: "demo") === addon, "ウィンドウとプラグインで引ける")
        addon.show(feed: "out", title: "結果", text: "hello")
        let feed = firstSubview(of: FeedView.self, in: editor.window!.contentView!, where: { $0.title == "結果" })
        check(feed.map { !$0.isHidden }, true, "フィードを表示")
        let marks = HostAPI.marks(##"[{"line":2,"color":"#ff0000"},{"line":9}]"##, in: editor.textView)
        check(marks?.map(\.range), [NSRange(location: 2, length: 2)], "行の強調（範囲外は無視）")
        check(HostAPI.marks("nope", in: editor.textView) == nil, "壊れた JSON")
        check(addon.setActive("go", true), true, "ボタンを強調")
        check(button?.contentTintColor, NSColor.controlAccentColor, "強調の色")
        check(addon.setActive("none", true), false, "ないボタン")
        check(FocusLayout.set(editor, on: true, columns: 80, fullScreen: false), true, "集中モードに入る")
        check(editor.textView.textContainerInset.width >= FocusLayout.defaultInset.width, "本文を中央に寄せる余白")
        check(FocusLayout.set(editor, on: false, columns: 80, fullScreen: false), false, "集中モードを出る")
        check(editor.textView.textContainerInset, FocusLayout.defaultInset, "余白を戻す")
        HostAPI.loading = "demo"
        check(HostAPI.listen("terminal_selection", listen, nil), 0, "ターミナルの選択のイベント（v3）")
        HostAPI.loading = nil
        capiEvents = []
        TerminalView.onSelect?("ls -la")
        check(capiEvents, [#"{"text":"ls -la"}"#], "ターミナルで選んだ文字が届く")
        TerminalView.onSelect = nil
        addon.detach()
        check(button?.superview == nil, "外すとボタンも消える")
        check(CAPIWindowAddon.addon(for: editor, plugin: "demo") == nil, "外すと引けない")
        editor.window?.close()
        HostAPI.buttons.removeAll { $0.plugin == "demo" }
        HostAPI.listeners.removeAll { $0.plugin == "demo" }
        let pipeCallback: WorkerPipes.Callback = { _, _, _, _ in }
        let started = #"{"command":["/bin/cat"]}"#.withCString { flarestackHostPipeStart($0, nil, pipeCallback, nil) }
        check(started, 0, "プラグイン以外からは言語サーバーの中継を始められない")
        check((WorkerPipes.workerInterface().classes(for: #selector(PluginWorkerProtocol.startPipe(_:command:directory:environment:reply:)), argumentIndex: 1, ofReply: false) as NSSet).contains(NSString.self), "XPC でコマンドの配列を渡せる")
    }
}

func firstSubview<T: NSView>(of type: T.Type, in root: NSView, where test: (T) -> Bool) -> T? {
    if let match = root as? T, test(match) { return match }
    for child in root.subviews { if let match = firstSubview(of: type, in: child, where: test) { return match } }
    return nil
}
