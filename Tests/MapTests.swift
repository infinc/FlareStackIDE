import AppKit

private func edge(_ from: String, _ to: String, _ kind: DependencyKind = .module, _ confidence: ResolutionConfidence = .exact) -> DependencyEdge {
    DependencyEdge(from: from, to: to, kind: kind, confidence: confidence)
}

private func overlaps(_ rects: [CGRect]) -> Bool {
    let sorted = rects.sorted { $0.minX < $1.minX }
    for (k, a) in sorted.enumerated() {
        for b in sorted[(k + 1)...] {
            if b.minX >= a.maxX { break }
            if a.insetBy(dx: 0.5, dy: 0.5).intersects(b.insetBy(dx: 0.5, dy: 0.5)) { return true }
        }
    }
    return false
}

func mapTests() {
    suite("依存関係の図: 判定") {
        var graph = DependencyGraph()
        graph.edges = [edge("main.js", "a.js"), edge("a.js", "b.js"), edge("b.js", "c.js"), edge("c.js", "a.js"), edge("d.md", "e.md", .link), edge("e.md", "d.md", .link), edge("x.swift", "y.swift", .symbol, .probable)]
        graph.analyzed = ["main.js", "a.js", "b.js", "c.js", "d.md", "e.md", "lonely.js", "plugins/maybe.js", "a.test.js", "x.swift", "y.swift", "vite.config.ts", "free.py"]
        graph.issues = ["a.js": [DependencyIssue(text: "./plugins/${name}", reason: "動的", location: 0)]]
        let facts = MapFacts(graph)
        check(facts.cycles, [["a.js", "b.js", "c.js"]], "import の循環だけ")
        check(facts.unused, ["lonely.js", "free.py"], "動的に使われうるファイルと入口は候補にしない")
        graph.externals = ["react": ["a.js", "main.js"]]
        var query = MapQuery()
        check(MapScene(graph, facts, query).nodes.contains { $0.kind == .external }, false, "外部ライブラリは最初は出さない")
        query.filter.externals = true
        let scene = MapScene(graph, facts, query)
        check(scene.nodes.filter { $0.kind == .external }.map(\.title), ["react"])
        check(scene.links.filter { scene.nodes[$0.to].kind == .external }.count, 2)
        query.filter.probable = false
        query.filter.kinds = [.module, .symbol]
        check(MapScene(graph, facts, query).links.filter { $0.kind != .module }.count, 0, "絞り込み")
        check(MapScene.near("b.js", graph.edges, depth: 1), ["b.js": 0, "c.js": 1, "a.js": -1], "前後の段階")
        check(MapPane.matches("react", scene, graph), ["a.js", "main.js", "external:react"], "依存先で検索")
        check(MapPane.dependents("a.js", graph), ["c.js", "main.js"], "使っているファイル")
        check(MapView.accepts("lib", ["a.js"]) && !MapView.accepts("", ["a.js"]) && !MapView.accepts("lib/x", ["lib"]), "置ける場所")
    }
    suite("依存関係の図: 影響範囲と集計") {
        var graph = DependencyGraph()
        graph.edges = [edge("app/main.js", "lib/a.js"), edge("lib/a.js", "lib/b.js"), edge("lib/b.js", "lib/c.js"), edge("lib/c.js", "lib/a.js"), edge("ui/x.js", "lib/c.js"), edge("ui/x.js", "lib/c.js", .resource)]
        graph.analyzed = ["app/main.js", "lib/a.js", "lib/b.js", "lib/c.js", "ui/x.js", "ui/y.css"]
        let facts = MapFacts(graph)
        check(facts.users["lib/c.js"], ["lib/b.js", "ui/x.js"], "同じファイルは1回だけ数える")
        let impact = MapImpact("lib/c.js", facts.users, files: facts.files)
        check(impact.levels, [["lib/b.js", "ui/x.js"], ["lib/a.js"], ["app/main.js"]], "循環していても終わる")
        check(impact.share, 0.8)
        check(impact.size, .large)
        check(MapImpact("lib", facts.users, files: facts.files).levels, [["app/main.js", "ui/x.js"]], "フォルダの中の依存は数えない")
        check(MapImpact("ui/y.css", facts.users, files: facts.files).size, .none)
        check(MapScanner.info("", "js").lines, 0)
        check(MapScanner.info("a\nb", "js").lines, 2)
        check(MapScanner.info("func a() {}\nstruct B {}\n", "swift"), MapFileInfo(lines: 2, symbols: [MapSymbol(name: "a", kind: "func", line: 1), MapSymbol(name: "B", kind: "struct", line: 2)]), "行数とシンボル")
        let ink = MapInk(.folder, facts.files, facts)
        check(Set(ink.items.map(\.key)), ["app", "lib", "ui"], "フォルダの色分け")
        check(MapInk(.language, facts.files, facts).items.map { "\($0.title) \($0.count)" }, ["JavaScript 5", "CSS 1"], "言語の色分け")
        check(MapInk(.impact, facts.files, facts).items.map(\.count), [3, 3, 0, 0, 0], "影響の色分け")
        let deep = Set((0..<30).map { "src/m\($0 % 3)/f\($0).ts" } + ["readme.md"])
        check(Set(MapInk.folders(deep).values), ["", "src/m0", "src/m1", "src/m2"], "1つに偏ったフォルダは中で分ける")
        check(MapScene(graph, facts, MapQuery()).nodes.first { $0.id == "lib/c.js" }?.weight, 2, "使われている数")
    }
    suite("依存関係の図: つながりの配置") {
        var graph = DependencyGraph()
        let files = (0..<600).map { "src/m\($0 / 60)/p\($0 / 10 % 6)/file\($0).ts" }
        graph.analyzed = Set(files + ["main.ts"])
        graph.edges = (1..<600).map { edge(files[$0], files[$0 % 7 * 3]) }.filter { $0.from != $0.to }
        let facts = MapFacts(graph)
        var query = MapQuery(style: .orbit)
        query.toggled = MapScene.openFolders(Set(files + ["main.ts"]), target: 9999).symmetricDifference(MapScene.openFolders(Set(files + ["main.ts"]), target: MapStyle.orbit.target))
        let scene = MapScene(graph, facts, query), started = Date(), layout = MapLayout(scene, .orbit)
        check(Date().timeIntervalSince(started) < 2, "配置の時間")
        check(scene.nodes.count, 601)
        check(!overlaps(layout.rects), "円が重ならない")
        check(layout.rects.allSatisfy { layout.bounds.contains($0) } && layout.frames.allSatisfy { layout.bounds.contains($0.rect) }, "範囲の中に収まる")
        check(scene.nodes.indices.allSatisfy { layout.folder(at: CGPoint(x: layout.rects[$0].midX, y: layout.rects[$0].midY)) == scene.nodes[$0].group }, "自分のフォルダの円の中にある")
        check(layout == MapLayout(scene, .orbit), "毎回同じ配置")
        let near = MapScene(graph, facts, MapQuery(focus: files[0], style: .orbit)), radial = MapLayout(near, .orbit)
        check(near.nodes.count > 80 && !overlaps(radial.rects), "周辺の図も重ならない \(near.nodes.count)")
        check(near.nodes.indices.allSatisfy { near.nodes[$0].level == 0 || (radial.rects[$0].midX > 0) == (near.nodes[$0].level > 0) }, "左が使っている側、右が使われている側")
        check(MapLayout(MapScene(), .orbit).bounds, .zero, "空の図")
        check(MapPack.siblings([5]).count + MapPack.siblings([5, 9]).count, 3)
        let view = MapView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        view.show(scene, layout, facts: facts, issues: [:], refit: true)
        check(view.render() != nil && view.exporter()() != nil, "描ける")
        view.reveal(files[0])
        check(view.render() != nil, "影響範囲を強調して描ける")
    }
    suite("依存関係の図: 書き出し") {
        var graph = DependencyGraph()
        graph.edges = [edge("lib/a.js", "lib/b.js"), edge("lib/b.js", "lib/a.js"), edge("we\"ird#<1>.js", "lib/a.js", .module, .probable), edge("pkg/__init__.py", "lib/b.js")]
        graph.analyzed = ["lib/a.js", "lib/b.js", "we\"ird#<1>.js", "pkg/__init__.py", "lib/lonely.js"]
        graph.issues = ["lib/a.js": [DependencyIssue(text: "/Users/someone/x\n.js", reason: "", location: 0)]]
        let facts = MapFacts(graph), scene = MapScene(graph, facts, MapQuery())
        let text = MapExport.mermaid(scene), lines = text.components(separatedBy: "\n")
        func id(_ path: String) -> String { "n\(scene.nodes.firstIndex { $0.id == path }!)" }
        check(lines[0], "flowchart LR")
        check(text.contains("subgraph g1[\"lib\"]") && lines.filter { $0 == "    end" }.count == 2, "フォルダは subgraph")
        check(text.contains("\(id("lib/a.js")) --> \(id("lib/b.js"))"), "確実な依存は実線")
        check(text.contains("\(id("we\"ird#<1>.js")) -.-> \(id("lib/a.js"))"), "確実でない依存は点線")
        check(text.contains("[\"we#quot;ird#35;#lt;1#gt;.js\"]"), "記号のエスケープ")
        check(text.contains("[\"#95;#95;init#95;#95;.py\"]"), "太字にしない")
        check(text.contains("linkStyle " + scene.links.indices.filter { scene.links[$0].cyclic }.map(String.init).joined(separator: ",") + " stroke:"), "循環は赤")
        check(MapExport.mermaid(MapScene()), "flowchart LR\n", "空の図")
        let report = MapExport.report("demo", graph, facts, scene, home: "/Users/someone")
        check(report.contains("`lib/a.js`: 2") && report.contains("`lib/a.js`, `lib/b.js`") && report.contains("- `lib/lonely.js`"), "上位・循環・未使用の候補")
        check(report.contains("`~/x .js`") && !report.contains("/Users/"), "ホームの場所を書かない")
        check(report.contains("```mermaid\nflowchart LR"), "図を含む")
        check(MapExport.report("demo", graph, facts, MapScene()).contains("```mermaid"), false, "図がなければ省く")
        graph.issues["lib/b.js"] = (0..<59).map { DependencyIssue(text: "x\($0)", reason: "", location: 0) }
        let long = MapExport.report("demo", graph, facts, scene)
        check(long.contains("`x48`") && !long.contains("`x49`"), "一覧は 50 件まで")
        var big = scene
        big.links = Array(repeating: scene.links[0], count: MapExport.edgeLimit + 1)
        check(MapExport.report("demo", graph, facts, big).contains("```mermaid"), false, "大きすぎる図は省く")

        _ = NSApplication.shared
        let view = MapView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        check(view.exporter()() == nil, "空の図は画像にしない")
        let layout = MapLayout(scene)
        view.show(scene, layout, facts: facts, issues: [:], refit: true)
        view.reveal("lib/a.js")
        let image = view.exporter()()
        check(image?.pixelsWide, Int(((layout.bounds.width + 48) * 2).rounded(.up)), "図の全体を2倍で描く")
        check(image?.pixelsHigh, Int(((layout.bounds.height + 48) * 2).rounded(.up)))
        check(image?.colorAt(x: 0, y: 0)?.alphaComponent, 1, "背景は透けない")
        check(view.selection, ["lib/a.js"], "画面の選択は変えない")
        if let folder = ProcessInfo.processInfo.environment["MAP_SNAPSHOTS"] {
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                view.appearance = NSAppearance(named: name)
                try? view.exporter()()?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("map-\(name == .aqua ? "light" : "dark").png"))
            }
            try? report.write(toFile: folder + "/report.md", atomically: true, encoding: .utf8)
        }
        var wide = DependencyGraph()
        wide.analyzed = Set((0..<1000).map { "f\($0).js" })
        let many = MapScene(wide, MapFacts(wide), MapQuery())
        view.show(many, MapLayout(many), facts: MapFacts(wide), issues: [:], refit: true)
        let large = view.exporter()()
        check(large.map { max($0.pixelsWide, $0.pixelsHigh) <= 8192 }, true, "長辺は 8192 まで")
    }
    suite("依存関係の図: 書き出しの操作") {
        let dir = try temporaryFolder(), board = NSPasteboard(name: .init("fs-tests-map-\(getpid())")), saved = MapPane.pasteboard
        MapPane.pasteboard = board
        defer {
            MapPane.pasteboard = saved
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: dir)
        }
        try "import './b.js'\n".write(to: dir.appendingPathComponent("a.js"), atomically: true, encoding: .utf8)
        try "export default 1\n".write(to: dir.appendingPathComponent("b.js"), atomically: true, encoding: .utf8)
        let editor = EditorWindowController(project: Project(name: "t", path: dir.path))
        editor.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
        let addon = MapAddon(editor: editor)
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        func run(_ id: String) { addon.commands.first { $0.id == "project-mapping." + id }!.perform() }
        func pane(_ view: NSView) -> MapPane? { view as? MapPane ?? view.subviews.lazy.compactMap(pane).first }
        editor.open(dir.appendingPathComponent("a.js"))
        run("copy-mermaid")
        wait { board.string(forType: .string) != nil }
        check(board.string(forType: .string)?.contains("n0 --> n1"), true, "閉じていても開いてからコピーする")
        board.clearContents()
        run("copy-report")
        wait { board.string(forType: .string) != nil }
        check(board.string(forType: .string)?.contains("- `b.js`: 1"), true, "レポートのコピー")
        check(board.string(forType: .string)?.contains(dir.path), false, "絶対パスを書かない")
        guard let shown = pane(editor.window!.contentView!) else { return check(false, "図が開いている") }
        let items = shown.exportMenu().items.filter { $0.action != nil }
        check(items.count, 5, "書き出しの項目")
        check(items.allSatisfy(\.isEnabled), "図があるときは押せる")
        board.clearContents()
        items[1].target.map { _ = $0.perform(items[1].action, with: nil) }
        wait { board.data(forType: .png) != nil }
        check(board.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)) != nil, "画像のコピー")
        if let folder = ProcessInfo.processInfo.environment["MAP_SNAPSHOTS"], let content = editor.window?.contentView {
            content.layoutSubtreeIfNeeded()
            if let bitmap = shown.bitmapImageRepForCachingDisplay(in: shown.bounds) {
                shown.cacheDisplay(in: shown.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("pane.png"))
            }
        }
        addon.detach()
        editor.window?.close()
    }
    suite("依存関係の図: マウスとキーの操作") {
        _ = NSApplication.shared
        var graph = DependencyGraph()
        graph.edges = [edge("main.js", "lib/a.js"), edge("lib/a.js", "ui/b.js")]
        graph.analyzed = ["main.js", "lib/a.js", "ui/b.js"]
        let facts = MapFacts(graph), scene = MapScene(graph, facts, MapQuery()), layout = MapLayout(scene)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = MapView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        window.contentView = view
        view.show(scene, layout, facts: facts, issues: [:], refit: true)
        func place(_ point: CGPoint) -> NSPoint { view.convert(NSPoint(x: point.x * view.scale + view.offset.x, y: point.y * view.scale + view.offset.y), to: nil) }
        func center(_ id: String) -> NSPoint {
            let rect = layout.rects[scene.nodes.firstIndex { $0.id == id }!]
            return place(CGPoint(x: rect.midX, y: rect.midY))
        }
        func event(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func drag(_ from: NSPoint, _ to: NSPoint) {
            window.postEvent(event(.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)), atStart: false)
            window.postEvent(event(.leftMouseDragged, to), atStart: false)
            window.postEvent(event(.leftMouseUp, to), atStart: false)
            view.mouseDown(with: event(.leftMouseDown, from))
        }
        var moved: [[String]] = [], renamed: [String] = [], opened: [String] = []
        view.onMove = { moved.append($0 + [$1]) }
        view.onRename = { renamed.append($0) }
        view.onOpen = { opened.append($0.id) }
        drag(center("lib/a.js"), center("ui/b.js"))
        check(moved, [["lib/a.js", "ui"]], "フォルダの枠へドラッグで移動")
        drag(center("lib/a.js"), center("lib/a.js"))
        check(moved.count, 1, "同じフォルダに落としても動かさない")
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 120)!)
        check(renamed, ["lib/a.js"], "F2 で名前の変更")
        view.mouseDown(with: event(.leftMouseDown, center("main.js"), clicks: 2))
        check(opened, ["main.js"], "ダブルクリックで開く")
        window.close()
    }
    suite("依存関係の図: 配置と描画の速さ") {
        var graph = DependencyGraph(), seed: UInt64 = 7
        func random(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        let files = (0..<1000).map { "src/m\($0 / 100)/p\($0 / 10 % 10)/file\($0).ts" }
        graph.analyzed = Set(files)
        var pairs = Set<[Int]>()
        while pairs.count < 5000 { let a = random(1000), b = random(1000); if a != b { pairs.insert([a, b]) } }
        graph.edges = pairs.sorted { $0.lexicographicallyPrecedes($1) }.map { edge(files[$0[0]], files[$0[1]], DependencyKind.allCases[$0[0] % 5], $0[1] % 4 == 0 ? .probable : .exact) }
        let facts = MapFacts(graph)
        var query = MapQuery()
        let closed = MapScene(graph, facts, query)
        check(closed.nodes.count <= 130 && closed.nodes.contains { $0.kind == .folder }, "多いときはフォルダを閉じて始める \(closed.nodes.count)")
        check(closed.nodes.reduce(0) { $0 + $1.files }, 1000)
        let folders = Set(files.flatMap { ProjectPath.ancestors(ProjectPath.parent($0)) })
        query.toggled = folders.symmetricDifference(MapScene.openFolders(Set(files)))
        let started = Date()
        let scene = MapScene(graph, facts, query), layout = MapLayout(scene)
        print("  図の配置: \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        check(scene.nodes.count, 1000)
        check(scene.links.count, 5000)
        check(!overlaps(layout.rects), "四角が重ならない")
        for (k, rect) in layout.rects.enumerated() where layout.folder(at: CGPoint(x: rect.midX, y: rect.midY)) != scene.nodes[k].group { check(false, "\(scene.nodes[k].id) が自分のフォルダの中にある"); break }
        let near = MapScene(graph, facts, MapQuery(focus: files[0])), layered = MapLayout(near)
        check(!overlaps(layered.rects) && !overlaps(layered.frames.map(\.rect)), "周辺の図も重ならない")

        let view = MapView(frame: NSRect(x: 0, y: 0, width: 1400, height: 900))
        view.show(scene, layout, facts: facts, issues: [:], refit: true)
        func time(_ label: String) {
            _ = view.render()
            let times = (0..<5).map { _ in
                let start = Date()
                _ = view.render()
                return Date().timeIntervalSince(start) * 1000
            }.sorted()
            var start = Date()
            for _ in 0..<100 { view.place() }
            let place = Date().timeIntervalSince(start) * 10
            start = Date()
            view.invalidate()
            let request = Date().timeIntervalSince(start) * 1000
            print("  図（\(label)、倍率 \(String(format: "%.2f", view.scale))）: 移動 \(String(format: "%.2f", place + request)) ms、裏の描き直し \(Int(times[2])) ms")
            check(place + request < 16, "1回の移動が 16 ms 以内 \(place + request)")
        }
        time("全体")
        for scale in [0.2, 0.4, 0.7, 1.0] {
            view.zoom(scale / view.scale)
            time("拡大")
        }
    }
}
