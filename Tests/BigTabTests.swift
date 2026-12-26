import AppKit

private func mouse(_ point: NSPoint, _ window: NSWindow, _ type: NSEvent.EventType = .leftMouseDragged) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: point, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
}

private func ids(_ editor: EditorWindowController, _ place: BigTabPlacement) -> [String] {
    editor.bigTabStack(place).arrangedSubviews.compactMap { $0.identifier?.rawValue }
}

private func withCleanBigTabs(_ body: () throws -> Void) rethrows {
    let keys = BigTabPlacement.allCases.map(\.rawValue) + [BigTabLayout.leftFeedKey, "BigTab.Width", "BigTab.Height"]
    let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
    keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
    defer { zip(keys, saved).forEach { UserDefaults.standard.set($1, forKey: $0) } }
    try body()
}

private func bigTabEditor(_ body: (EditorWindowController) throws -> Void) throws {
    let dir = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let editor = EditorWindowController(project: Project(name: "t", path: dir.path))
    editor.window?.setFrame(NSRect(x: 0, y: 0, width: 1100, height: 720), display: false)
    editor.window?.contentView?.layoutSubtreeIfNeeded()
    try body(editor)
    editor.window?.close()
}

private func move(_ editor: EditorWindowController, _ id: String, to place: BigTabPlacement) {
    guard let window = editor.window, let view = editor.bigTabItems.first(where: { $0.id == id })?.view else { return check(false, "\(id) がない") }
    window.contentView?.layoutSubtreeIfNeeded()
    let start = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    let zone = editor.bigTabZone(editor.bigTabStack(place))
    editor.bigTabDrag = BigTabDrag(view, event: mouse(start, window), editor: editor)
    editor.bigTabDrag?.drag(mouse(NSPoint(x: zone.midX, y: zone.midY), window))
    editor.bigTabDrag?.end()
    editor.bigTabDrag = nil
    window.contentView?.layoutSubtreeIfNeeded()
}

private func fits(_ editor: EditorWindowController, _ label: String) {
    editor.window?.contentView?.layoutSubtreeIfNeeded()
    let bar = editor.bigTabZone(editor.topButtons), strip = editor.strip.convert(editor.strip.bounds, to: nil)
    var frames: [NSRect] = []
    for place in BigTabPlacement.allCases {
        for view in editor.bigTabStack(place).arrangedSubviews where !view.isHidden {
            let frame = view.convert(view.bounds, to: nil)
            check((place.isLeft ? strip : bar).insetBy(dx: -1, dy: -1).contains(frame), "\(label): \(view.identifier?.rawValue ?? "") がバーに収まる \(frame)")
            let body = view.superview!.convert(view.alignmentRect(forFrame: view.frame), to: nil)
            check(!frames.contains { $0.insetBy(dx: 1, dy: 1).intersects(body) }, "\(label): \(view.identifier?.rawValue ?? "") が重ならない")
            frames.append(body)
        }
    }
}

func bigTabTests() {
    suite("大タブ: 配置の読み書き") {
        let name = "bigtab-test-\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["a", "", "a", 3, "gone", "b"] as [Any], forKey: BigTabPlacement.upper.rawValue)
        defaults.set(["c", "b", "x"], forKey: BigTabPlacement.lower.rawValue)
        defaults.set(["x", "top.gear"], forKey: BigTabPlacement.top.rawValue)
        var layout = BigTabLayout(defaults)
        check(layout.order, [.upper: ["a", "gone", "b"], .lower: ["c"], .top: ["x", "top.gear"]], "空・文字列以外・重複を除き、上のバーを優先する")
        layout.record([.upper: ["b", "a"], .lower: [], .top: ["c", "x", "top.gear"]])
        check(layout.order, [.upper: ["b", "a", "gone"], .lower: [], .top: ["c", "x", "top.gear"]], "無いプラグインの場所を残す")
        layout.save(defaults)
        check(BigTabLayout(defaults), layout)
        check(layout.index(of: "gone", among: ["b", "a"], in: .upper), 2, "再インストールで戻る")
        defaults.set("壊れた値", forKey: BigTabPlacement.top.rawValue)
        check(BigTabLayout(defaults).order[.top], [], "壊れた値")
        layout.record([:])
        layout.record([.upper: [], .lower: [], .top: []])
        check(layout.placement("a"), .upper, "3か所が空でも場所を残す")
        let items = [("a", 20), ("b", 20), ("top.gear", 20)].map { (id: $0.0, length: CGFloat($0.1)) }
        check(BigTabLayout.overflow(items, spacing: 8, available: 76, more: 20, keep: ["top.gear"]), [])
        check(BigTabLayout.overflow(items, spacing: 8, available: 75, more: 20, keep: ["top.gear"]), ["a", "b"].filter { $0 == "a" || $0 == "b" }.reduce(into: Set()) { $0.insert($1) })
        check(BigTabLayout.overflow(items, spacing: 8, available: 0, more: 20, keep: ["top.gear"]), ["a", "b"], "歯車は残す")
    }
    NativePlugins.enabled = false
    _ = NSApplication.shared
    suite("大タブ: 左と上の移動") {
        try withCleanBigTabs {
            try bigTabEditor { editor in
                check(BigTabPlacement.allCases.map { ids(editor, $0) }, [["folder", "plugin"], ["terminal", "git"], ["top.cloud", "top.search", "top.gear"]], "最初の並び")
                editor.addStripButton(ToolStripButton(symbol: "star", tip: "星", target: editor, action: #selector(EditorWindowController.fitTreeColumn)), id: "star")
                check(ids(editor, .lower), ["star", "terminal", "git"], "プラグインの初期位置")
                let folder = editor.bigTabItems.first { $0.id == "folder" }!.view as! ToolStripButton
                check(editor.feedOnLeft(folder))
                move(editor, "folder", to: .top)
                check(ids(editor, .top).contains("folder"), "上へ移る")
                check(folder.placement, .top)
                check(editor.feedOnLeft(folder), "上に移してもフィードは左")
                check(editor.treeFeed.superview === editor.leftPane, "開いているフィードは動かない")
                move(editor, "star", to: .top)
                check(!editor.feedOnLeft(editor.stripButtons.first { $0.identifier?.rawValue == "star" }!), "下のフィードは下のまま")
                check(editor.pressStripButton("star"), "上にあっても押せる")
                move(editor, "top.gear", to: .lower)
                move(editor, "top.search", to: .upper)
                check(ids(editor, .lower).contains("top.gear") && ids(editor, .upper).contains("top.search"), "上から左へ移る")
                let titles = editor.bigTabCommands.map(\.title)
                check(titles.count, Set(titles).count, "コマンドパレットに二重に出ない")
                check(titles.count, 8)
                fits(editor, "移動の後")
                let left = BigTabPlacement.allCases.map { ids(editor, $0) }
                try bigTabEditor { other in
                    other.addStripButton(ToolStripButton(symbol: "star", tip: "星", target: other, action: #selector(EditorWindowController.fitTreeColumn)), id: "star")
                    check(BigTabPlacement.allCases.map { ids(other, $0) }, left, "次に開いたときも同じ配置")
                }
                BigTabLayout.reset()
                check(BigTabPlacement.allCases.map { ids(editor, $0) }, [["folder", "plugin"], ["star", "terminal", "git"], ["top.cloud", "top.search", "top.gear"]], "配置を元に戻す")
                check(folder.placement, .upper)
            }
        }
    }
    suite("大タブ: ⌘ドラッグのイベント") {
        try withCleanBigTabs {
            try bigTabEditor { editor in
                let window = editor.window!
                func drag(_ id: String, to place: BigTabPlacement) -> Bool {
                    window.contentView?.layoutSubtreeIfNeeded()
                    let view = editor.bigTabItems.first { $0.id == id }!.view
                    let start = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), zone = editor.bigTabZone(editor.bigTabStack(place))
                    let end = NSPoint(x: zone.midX, y: zone.midY)
                    window.postEvent(mouse(NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2), window), atStart: false)
                    window.postEvent(mouse(end, window), atStart: false)
                    window.postEvent(mouse(end, window, .leftMouseUp), atStart: false)
                    return editor.dragBigTab(mouse(start, window, .leftMouseDown))
                }
                check(drag("terminal", to: .top) && ids(editor, .top).contains("terminal"), "左から上へ")
                check(editor.bigTabDrag == nil)
                fits(editor, "左から上へ")
                check(drag("top.search", to: .lower) && ids(editor, .lower).contains("top.search"), "上から左へ")
                fits(editor, "上から左へ")
                check(BigTabLayout().placement("terminal"), .top, "保存される")
            }
        }
    }
    suite("大タブ: 狭い画面とドラッグの中止") {
        try withCleanBigTabs {
            try bigTabEditor { editor in
                for k in 0..<14 { editor.addStripButton(ToolStripButton(symbol: "star", tip: "左\(k)", target: editor, action: #selector(EditorWindowController.fitTreeColumn)), id: "s\(k)") }
                for k in 0..<12 {
                    let button = NSButton(image: EditorWindowController.cloudImage("star"), target: nil, action: nil)
                    button.isBordered = false
                    button.toolTip = "上\(k)"
                    editor.addTopButton(button)
                }
                for (width, height) in [(24, 32), (56, 64), (24, 64), (56, 32), (32, 40)] {
                    Settings.bigTabHeight = CGFloat(width)
                    Settings.bigTabWidth = CGFloat(height)
                    for size in [NSSize(width: 600, height: 400), NSSize(width: 1400, height: 900), NSSize(width: 800, height: 500)] {
                        editor.window?.setContentSize(size)
                        check(editor.window?.contentView?.bounds.size, size, "ウィンドウを縮められる")
                        fits(editor, "太さ\(width) 幅\(height) \(Int(size.width))")
                        check(!editor.bigTabItems.first { $0.id == "top.gear" }!.view.isHidden, "歯車は残る")
                    }
                }
                editor.window?.setContentSize(NSSize(width: 600, height: 400))
                let hidden = editor.hiddenBigTabButtons(left: true).count + editor.hiddenBigTabButtons(left: false).count
                check(hidden > 0 && !editor.leftMoreButton.isHidden && !editor.topMoreButton.isHidden, "入らないボタンは … に入る")
                check(hidden, editor.bigTabHidden.count)
                editor.window?.setContentSize(NSSize(width: 1400, height: 1000))
                check(editor.bigTabHidden.isEmpty && editor.leftMoreButton.isHidden && editor.topMoreButton.isHidden, "広げると戻る")

                editor.window?.contentView?.layoutSubtreeIfNeeded()
                let before = BigTabPlacement.allCases.map { ids(editor, $0) }
                let view = editor.bigTabItems.first { $0.id == "folder" }!.view, window = editor.window!
                editor.bigTabDrag = BigTabDrag(view, event: mouse(view.convert(.zero, to: nil), window), editor: editor)
                let top = editor.bigTabZone(editor.topButtons)
                editor.bigTabDrag?.drag(mouse(NSPoint(x: top.midX, y: top.midY), window))
                check(ids(editor, .top).contains("folder"))
                window.setContentSize(NSSize(width: 700, height: 600))
                check(BigTabPlacement.allCases.map { ids(editor, $0) }, before, "大きさが変わったら元の位置に戻す")
                check(view.alphaValue, 1, "表示も戻る")
                check((view as? ToolStripButton)?.placement, .upper)
                editor.bigTabDrag?.end()
                editor.bigTabDrag = nil
                check(UserDefaults.standard.object(forKey: BigTabPlacement.top.rawValue) == nil, "中止したら保存しない")
                move(editor, "folder", to: .top)
                fits(editor, "狭い上のバーへ移した後")
                check(ids(editor, .top).contains("folder"), "狭くても移せる")
            }
        }
    }
}
