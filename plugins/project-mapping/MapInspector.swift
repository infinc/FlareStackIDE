import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

extension MapPane {
    private static let short = 8, long = 200

    func fillSidebar() {
        guard store.loaded, !sidebar.isHidden else { return }
        let info = store.info, facts = store.facts
        let symbols = info.values.reduce(0) { $0 + $1.symbols.count }, lines = info.values.reduce(0) { $0 + $1.lines }
        let ready = store.scanned
        let tiles = MapTiles([(MapText.number(facts.files.count), "ファイル", .labelColor), (MapText.number(store.graph.edges.count), "依存", .labelColor),
                              (ready ? MapText.number(lines) : "…", "行", .labelColor), (ready ? MapText.number(symbols) : "…", "シンボル", .labelColor)])
        var views: [NSView] = [tiles]

        var share: [String: Int] = [:]
        for (path, item) in info { share[MapInk.language(path), default: 0] += item.lines }
        if lines > 0 {
            let top = share.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            views.append(MapHeader("言語"))
            views.append(MapShape.bar(top.enumerated().map { (Double($1.value) / Double(lines), $0 < MapInk.palette.count ? MapInk.palette[$0] : MapInk.quiet) }, height: 9))
            let names = top.prefix(4).map { "\($0.key.isEmpty ? L10n.translate("その他") : $0.key) \(Int((Double($0.value) / Double(lines) * 100).rounded()))%" }
            let label = MapText.label(names.joined(separator: "  "), 10.5, .regular, .secondaryLabelColor)
            label.maximumNumberOfLines = 2
            label.lineBreakMode = .byWordWrapping
            label.cell?.wraps = true
            label.preferredMaxLayoutWidth = 180
            views.append(label)
        }

        views.append(MapHeader("色分け"))
        views.append(toneControl)
        for item in ink.items where item.count > 0 {
            let row = MapRow(item.title, trailing: MapText.number(item.count), color: item.color, tip: "図の中で強調") { [weak self] in self?.pick(item.key) }
            row.on = picked == item.key
            views.append(row)
        }
        sidebar.show("overview", views)
        for view in views where view is MapShape { sidebar.gap(after: view, 6) }
        sidebar.gap(after: toneControl, 6)
    }

    func fillInspector() {
        guard store.loaded, !inspector.isHidden else { return }
        if let path = subject {
            let views = detail(path)
            inspector.show(path, views)
            for view in views[1...3] { inspector.gap(after: view, 8) }
        } else { inspector.show("", overview()) }
    }

    private func section(_ key: String, _ title: String, _ count: Int, _ rows: (Int) -> [NSView]) -> [NSView] {
        guard count > 0 else { return [] }
        let open = !closed.contains(key), limit = expanded.contains(key) ? Self.long : Self.short
        var views: [NSView] = [MapHeader(title, count: count, open: open) { [weak self] in
            self?.closed.formSymmetricDifference([key])
            self?.fillInspector()
        }]
        guard open else { return views }
        views += rows(limit)
        if count > limit, limit == Self.short {
            views.append(MapRow("ほか \(count - limit) 件", color: MapInk.quiet) { [weak self] in
                self?.expanded.insert(key)
                self?.fillInspector()
            })
        } else if count > limit {
            views.append(MapText.label("ほか \(count - limit) 件", 10.5, .regular, .tertiaryLabelColor))
        }
        return views
    }

    private func row(_ path: String, trailing: String = "", share: Double = 0, color: NSColor? = nil) -> MapRow {
        MapRow(ProjectPath.name(path), detail: ProjectPath.parent(path), trailing: trailing, color: color ?? ink.color(path), share: share, tip: path) { [weak self] in self?.focus(path, nil) }
    }

    private func overview() -> [NSView] {
        let facts = store.facts, graph = store.graph
        let used = facts.users.map { ($0.key, $0.value.count) }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }
        let long = store.info.map { ($0.key, $0.value.lines) }.filter { $0.1 > 0 }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }
        let hint = MapText.label("ファイルを選ぶと、影響範囲とシンボルを表示します", 11, .regular, .secondaryLabelColor)
        hint.maximumNumberOfLines = 0
        hint.lineBreakMode = .byWordWrapping
        hint.cell?.wraps = true
        hint.preferredMaxLayoutWidth = 256
        var views: [NSView] = [MapText.label("プロジェクトの概要", 14, .semibold), hint]
        views += section("used", "よく使われているファイル", used.count) { limit in
            used.prefix(limit).map { self.row($0.0, trailing: "\($0.1)", share: Double($0.1) / Double(max(used[0].1, 1))) }
        }
        views += section("long", "長いファイル", long.count) { limit in
            long.prefix(limit).map { self.row($0.0, trailing: MapText.number($0.1), share: Double($0.1) / Double(max(long[0].1, 1))) }
        }
        views += section("cycles", "循環", facts.cycles.count) { limit in
            facts.cycles.prefix(limit).map { cycle in
                MapRow(cycle.prefix(3).map(ProjectPath.name).joined(separator: " ↻ "), trailing: "\(cycle.count)", color: .systemRed, tip: cycle.joined(separator: "\n")) { [weak self] in self?.focus(cycle[0], nil) }
            }
        }
        let unused = facts.unused.sorted()
        views += section("unused", "未使用の候補", unused.count) { unused.prefix($0).map { self.row($0, color: .systemYellow) } }
        let issues = graph.issues.keys.sorted().flatMap { path in graph.issues[path]!.map { (path, $0) } }
        views += section("issues", "未解決", issues.count) { issues.prefix($0).map { self.issue($0.0, $0.1, ProjectPath.name($0.0)) } }
        return views
    }

    private func issue(_ path: String, _ issue: DependencyIssue, _ detail: String) -> MapRow {
        MapRow(issue.text.isEmpty ? issue.reason : String(issue.text.prefix(80)), detail: detail, color: .systemOrange, tip: "\(path)\n\(L10n.translate(issue.reason))") { [weak self] in
            self?.focus(path, issue.text.isEmpty ? nil : issue.location)
        }
    }

    private func detail(_ path: String) -> [NSView] {
        let facts = store.facts, graph = store.graph, file = facts.files.contains(path), info = store.info[path]
        let within = file ? [path] : facts.files.filter { ProjectPath.within($0, path) }.sorted()
        let own = Set(within)
        func around(_ table: [String: [String]]) -> [String] { file ? table[path] ?? [] : Set(within.flatMap { table[$0] ?? [] }).subtracting(own).sorted() }
        let users = around(facts.users), uses = around(facts.uses), impact = MapImpact(path, facts.users, files: facts.files)

        let title = MapText.label(ProjectPath.name(path), 14, .semibold), place = MapText.label(ProjectPath.parent(path).isEmpty ? "/" : ProjectPath.parent(path), 10.5, .regular, .secondaryLabelColor)
        title.toolTip = path
        place.lineBreakMode = .byTruncatingHead
        let top = NSStackView(views: [MapShape.dot(ink.color(within.first ?? path)), title])
        top.spacing = 7
        var buttons: [NSView] = []
        func button(_ title: String, _ symbol: String, _ run: @escaping () -> Void) {
            let made = MapButton(title, symbol, run)
            buttons.append(made)
        }
        if file {
            button("開く", "arrow.up.forward.square") { [weak self] in self?.open(path) }
            button("周辺", "scope") { [weak self] in self?.center(on: path) }
        } else {
            button("フォルダを開いて表示", "folder") { [weak self] in self?.map.onToggle?(path) }
        }
        buttons.append(NSView())
        let bar = NSStackView(views: buttons)
        bar.spacing = 6
        let lines = within.reduce(0) { $0 + (store.info[$1]?.lines ?? 0) }
        var views: [NSView] = [top, place, bar, MapTiles([(MapText.number(users.count), "使われている", .labelColor), (MapText.number(uses.count), "使っている", .labelColor),
                                                         (store.scanned ? MapText.number(lines) : "…", "行", .labelColor)])]

        views.append(MapHeader("変更の影響範囲"))
        let tones: [NSColor] = [.systemOrange, .systemOrange.withAlphaComponent(0.6), .systemOrange.withAlphaComponent(0.32)]
        let others = Double(max(facts.files.count - own.count, 1))
        let parts = [impact.levels.first?.count ?? 0, impact.levels.dropFirst().first?.count ?? 0, impact.levels.dropFirst(2).reduce(0) { $0 + $1.count }]
        let amount = MapText.label("\(MapText.number(impact.total)) ファイル", 15, .semibold)
        let percent = impact.share * 100
        let share = MapText.label(percent > 0 && percent < 1 ? "1% 未満" : "全体の \(Int(percent.rounded()))%", 11, .regular, .secondaryLabelColor)
        let size: (String, NSColor)
        switch impact.size {
        case .none: size = ("影響なし", .secondaryLabelColor)
        case .small: size = ("狭い", .systemGreen)
        case .medium: size = ("中くらい", .systemOrange)
        case .large: size = ("広い", .systemRed)
        }
        let tag = MapText.label(size.0, 11, .semibold, size.1), spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let summary = NSStackView(views: [amount, share, spacer, tag])
        summary.alignment = .firstBaseline
        views += [summary, MapShape.bar(zip(parts, tones).map { (Double($0) / others, $1) }, height: 9)]
        if impact.total > 0 { views.append(MapText.label("直接 \(parts[0])・間接 \(impact.total - parts[0])・最大 \(impact.levels.count) 段", 10.5, .regular, .secondaryLabelColor)) }

        views += section("users", "使っているファイル", users.count) { users.prefix($0).map { self.row($0) } }
        views += section("uses", "依存先", uses.count) { uses.prefix($0).map { self.row($0) } }
        let libraries = file ? facts.externals[path] ?? [] : Set(within.flatMap { facts.externals[$0] ?? [] }).sorted()
        views += section("libraries", "外部ライブラリ", libraries.count) { limit in
            libraries.prefix(limit).map { name in MapRow(name, color: MapInk.quiet, tip: "使っている場所を検索") { [weak self] in self?.find(name) } }
        }
        let symbols = info?.symbols ?? []
        views += section("symbols", "シンボル", symbols.count) { limit in
            symbols.prefix(limit).map { symbol in
                MapRow(symbol.name, detail: symbol.kind, trailing: "\(symbol.line)", color: ink.color(path)) { [weak self] in self?.open(path, line: symbol.line) }
            }
        }
        let issues = graph.issues[path] ?? []
        views += section("problems", "未解決", issues.count) { issues.prefix($0).map { self.issue(path, $0, $0.text.isEmpty ? "" : $0.reason) } }
        return views
    }
}

final class MapButton: NSButton {
    private let run: () -> Void

    init(_ title: String, _ symbol: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(frame: .zero)
        self.title = title
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imagePosition = .imageLeading
        bezelStyle = .rounded
        controlSize = .small
        font = .systemFont(ofSize: 11)
        target = self
        action = #selector(clicked)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func clicked() { run() }
}
