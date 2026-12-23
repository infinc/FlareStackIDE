import AppKit
import UniformTypeIdentifiers
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class ProjectMappingPlugin: NativePlugin {
    let id = MapAddon.pluginID
    func windowAddon(for editor: EditorWindowController) -> WindowAddon? { MapAddon(editor: editor) }
}

final class MapStore {
    var onUpdate: (() -> Void)?
    private let project: DependencyProject
    private let queue = DispatchQueue(label: "\(appName).project-mapping", qos: .userInitiated)
    private(set) var running = false
    private var again = false
    private(set) var graph = DependencyGraph()
    private(set) var facts = MapFacts(DependencyGraph())
    private(set) var loaded = false
    private(set) var generation = 0

    init(_ root: URL) { project = DependencyProject(root) }

    var root: URL { project.root }

    func refresh() {
        guard !running else { again = true; return }
        running = true
        queue.async { [weak self] in
            guard let self else { return }
            let graph = self.project.refresh(), facts = MapFacts(graph)
            DispatchQueue.main.async {
                self.running = false
                self.loaded = true
                self.graph = graph
                self.facts = facts
                self.generation += 1
                self.onUpdate?()
                if self.again { self.again = false; self.refresh() }
            }
        }
    }
}

final class MapAddon: NSObject, WindowAddon, CommandProviding, NSWindowDelegate {
    static let pluginID = "project-mapping"
    private weak var editor: EditorWindowController?
    private var button: ToolStripButton!
    private var feed: FeedView?
    private var pane: MapPane?
    private var window: NSWindow?
    private var windowPane: MapPane?
    private var watcher: FileWatcher?
    private var work: DispatchWorkItem?
    private lazy var store = MapStore(editor?.baseDirectory ?? URL(fileURLWithPath: "/"))

    init(editor: EditorWindowController) {
        self.editor = editor
        super.init()
        button = ToolStripButton(symbol: "point.3.connected.trianglepath.dotted", tip: "依存関係の図", target: self, action: #selector(toggle))
        editor.addStripButton(button, id: Self.pluginID)
        NotificationCenter.default.addObserver(self, selector: #selector(refactored(_:)), name: .projectRefactored, object: nil)
    }

    private var visible: Bool { (feed.map { !$0.isHidden && $0.window != nil } ?? false) || window?.isVisible == true }

    @objc private func toggle() {
        guard let editor else { return }
        guard editor.projectDirectory != nil else { return editor.showMessage("依存関係の図は、フォルダを開いているときに使えます。") }
        let feed = self.feed ?? {
            let pane = MapPane(store: store, editor: editor)
            let widen = FeedView.barButton(symbol: "arrow.up.left.and.arrow.down.right", tip: "広げる", target: self, action: #selector(widen))
            let made = FeedView(title: "依存関係の図", content: pane, extras: [widen])
            made.onRemove = { [weak self] in self?.toggle() }
            editor.addFeed(made, button: button)
            self.pane = pane
            self.feed = made
            return made
        }()
        editor.toggleBottom(feed)
        settle()
    }

    @objc private func widen() {
        guard let editor, editor.projectDirectory != nil else { return }
        if let window { window.makeKeyAndOrderFront(nil); return }
        let pane = MapPane(store: store, editor: editor)
        if let source = self.pane { pane.copy(source) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 740), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "依存関係の図 — \(editor.baseDirectory.lastPathComponent)"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 560, height: 320)
        window.contentView = pane
        window.delegate = self
        window.center()
        self.window = window
        windowPane = pane
        window.makeKeyAndOrderFront(nil)
        settle()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        windowPane = nil
        DispatchQueue.main.async { [weak self] in self?.settle() }
    }

    private func settle() {
        guard visible else { watcher = nil; return }
        if watcher == nil {
            store.onUpdate = { [weak self] in self?.panes.forEach { $0.update() } }
            watcher = FileWatcher(path: store.root.path) { [weak self] changes in
                if changes.gitOnly { self?.panes.forEach { $0.colorChanges() } } else { self?.schedule() }
            }
        }
        store.refresh()
        panes.forEach { $0.update() }
    }

    private var panes: [MapPane] { [pane, windowPane].compactMap { $0 } }

    private func schedule() {
        work?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.visible else { return }
            self.store.refresh()
        }
        self.work = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    @objc private func refactored(_ note: Notification) {
        if note.object as? EditorWindowController === editor, visible { store.refresh() }
    }

    func fileOpened() { if visible { panes.forEach { $0.fileOpened() } } }

    var commands: [PaletteCommand] {
        [PaletteCommand(id: "project-mapping.open", title: "依存関係の図: 開く / 閉じる") { [weak self] in self?.toggle() },
         PaletteCommand(id: "project-mapping.window", title: "依存関係の図: 別ウィンドウで開く") { [weak self] in self?.widen() },
         PaletteCommand(id: "project-mapping.copy-report", title: "依存関係の図: レポートをコピー") { [weak self] in self?.export { $0.copyReport() } },
         PaletteCommand(id: "project-mapping.copy-mermaid", title: "依存関係の図: Mermaid をコピー") { [weak self] in self?.export { $0.copyMermaid() } }]
    }

    private func export(_ action: @escaping (MapPane) -> Void) {
        let shown = feed.map { !$0.isHidden && $0.window != nil } ?? false
        if let windowPane, window?.isKeyWindow == true || !shown { return windowPane.whenReady(action) }
        if !shown { toggle() }
        if editor?.projectDirectory != nil { pane?.whenReady(action) }
    }

    func detach() {
        NotificationCenter.default.removeObserver(self)
        work?.cancel()
        watcher = nil
        window?.delegate = nil
        window?.close()
        if let feed { editor?.removeFeed(feed) }
        feed = nil
        button.removeFromSuperview()
    }
}

final class MapPane: NSView, NSSearchFieldDelegate {
    private let store: MapStore
    private weak var editor: EditorWindowController?
    let map = MapView()
    private let scope = NSSegmentedControl(labels: ["ファイルの周辺", "全体"], trackingMode: .selectOne, target: nil, action: nil)
    private let search = NSSearchField()
    private let filterButton = NSButton()
    private let notes = NSButton()
    private let exportButton = NSButton()
    private var query = MapQuery()
    private var marksChanges = true
    private var pinned: String?
    private var shownKey: (Int, MapQuery)?
    private var token = 0, finished = 0
    private var waiting: ((MapPane) -> Void)?
    private var last: (scene: MapScene, layout: MapLayout)?
    static var pasteboard = NSPasteboard.general
    private static let queue = DispatchQueue(label: "\(appName).project-mapping.layout", qos: .userInitiated)

    init(store: MapStore, editor: EditorWindowController) {
        self.store = store
        self.editor = editor
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        scope.selectedSegment = 0
        scope.target = self
        scope.action = #selector(scopeChanged)
        search.placeholderString = "ファイル名・依存先で検索"
        search.delegate = self
        search.target = self
        search.action = #selector(searched)
        filterButton.image = NSImage(systemSymbolName: "line.3.horizontal.decrease.circle", accessibilityDescription: "絞り込み")
        filterButton.toolTip = "絞り込み"
        filterButton.isBordered = false
        filterButton.target = self
        filterButton.action = #selector(filterClicked)
        notes.isBordered = false
        notes.font = .systemFont(ofSize: 11)
        notes.contentTintColor = .secondaryLabelColor
        notes.lineBreakMode = .byTruncatingTail
        notes.target = self
        notes.action = #selector(notesClicked)
        notes.toolTip = "循環・未使用の候補・未解決の一覧"
        notes.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        exportButton.title = "書き出し"
        exportButton.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        exportButton.imagePosition = .imageLeading
        exportButton.font = .systemFont(ofSize: 11)
        exportButton.toolTip = "図を画像・Mermaid・レポートで書き出す"
        exportButton.isBordered = false
        exportButton.target = self
        exportButton.action = #selector(exportClicked)
        let zoom = [("minus.magnifyingglass", "縮小", #selector(zoomOut)), ("plus.magnifyingglass", "拡大", #selector(zoomIn)), ("arrow.up.left.and.down.right.magnifyingglass", "全体を表示", #selector(fitClicked))]
            .map { FeedView.barButton(symbol: $0.0, tip: $0.1, target: self, action: $0.2) }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [scope, search, filterButton, notes, spacer, exportButton] + zoom)
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        search.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        let wide = search.widthAnchor.constraint(equalToConstant: 220)
        wide.priority = .init(300)
        wide.isActive = true
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        for view in [bar, map] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let trailing = bar.trailingAnchor.constraint(equalTo: trailingAnchor)
        trailing.priority = .init(499)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor), bar.leadingAnchor.constraint(equalTo: leadingAnchor), trailing, bar.heightAnchor.constraint(equalToConstant: 34),
            map.topAnchor.constraint(equalTo: bar.bottomAnchor), map.leadingAnchor.constraint(equalTo: leadingAnchor), map.trailingAnchor.constraint(equalTo: trailingAnchor), map.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        map.onOpen = { [weak self] node in if node.kind == .file { self?.open(node.id) } }
        map.onMove = { [weak self] items, folder in
            guard let self else { return }
            self.editor?.moveFiles(items.map(self.url), into: folder.isEmpty ? self.projectRoot : self.url(folder))
        }
        map.onRename = { [weak self] path in self.map { $0.editor?.renameFile($0.url(path)) } }
        map.onToggle = { [weak self] folder in
            self?.query.toggled.formSymmetricDifference([folder])
            self?.update()
        }
        map.onEmptyMenu = { [weak self] in self?.exportMenu() }
        map.onMenu = { [weak self] in self?.menu($0, $1) }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .settingsChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var projectRoot: URL { editor?.baseDirectory ?? store.root }
    private func url(_ path: String) -> URL { projectRoot.appendingPathComponent(path) }

    func copy(_ other: MapPane) {
        query = other.query
        pinned = other.pinned
        marksChanges = other.marksChanges
        scope.selectedSegment = other.scope.selectedSegment
    }

    private var openFile: String? { editor?.fileURL.flatMap { Refactor.relative($0, to: store.root) } }

    func fileOpened() {
        if scope.selectedSegment == 0 { pinned = nil }
        update()
    }

    @objc private func settingsChanged() { map.needsDisplay = true }

    func update() {
        colorChanges()
        guard store.loaded else { notes.title = "調べています…"; return }
        var query = query
        if scope.selectedSegment == 0 {
            guard let file = pinned ?? openFile else {
                map.show(MapScene(), MapLayout(), facts: store.facts, issues: [:], refit: true)
                notes.title = "ファイルを開くと、その周辺を表示します"
                shownKey = nil
                ready()
                return
            }
            query.focus = file
        }
        map.focus = query.focus ?? openFile
        if let shownKey, shownKey.0 == store.generation, shownKey.1 == query {
            map.needsDisplay = true
            if finished == token { ready() }
            return
        }
        let refit = shownKey?.1.focus != query.focus || shownKey == nil
        shownKey = (store.generation, query)
        token += 1
        let current = token, graph = store.graph, facts = store.facts, last = last
        Self.queue.async { [weak self] in
            let scene = MapScene(graph, facts, query)
            let layout = last.flatMap { $0.scene.layered == scene.layered && $0.scene.nodes == scene.nodes ? $0.layout : nil } ?? MapLayout(scene)
            DispatchQueue.main.async {
                guard let self, self.token == current else { return }
                self.last = (scene, layout)
                self.map.show(scene, layout, facts: facts, issues: graph.issues, refit: refit)
                self.describe(scene)
                self.searched()
                self.finished = current
                self.ready()
            }
        }
    }

    private func describe(_ scene: MapScene) {
        let issues = store.graph.issues.values.reduce(0) { $0 + $1.count }
        notes.title = "\(scene.nodes.count) 個・\(scene.links.count) 本　循環 \(store.facts.cycles.count)・未使用の候補 \(store.facts.unused.count)・未解決 \(issues) ▾"
    }

    func colorChanges() {
        guard marksChanges, let editor else { map.changed = [:]; return }
        var colors: [String: NSColor] = [:]
        for path in MapScene.files(store.graph) { if let state = editor.gitState(url(path)) { colors[path] = state.color } }
        map.changed = colors
    }

    @objc private func scopeChanged() {
        shownKey = nil
        update()
    }

    func controlTextDidChange(_ notification: Notification) { searched() }

    @objc private func searched() {
        let text = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty, let scene = last?.scene else { map.matches = nil; return }
        map.matches = Self.matches(text, scene, store.graph)
    }

    static func matches(_ text: String, _ scene: MapScene, _ graph: DependencyGraph) -> Set<String> {
        let files = MapScene.files(graph).filter { $0.lowercased().contains(text) }
        var found = Set(scene.nodes.filter { node in
            node.title.lowercased().contains(text) || (node.kind == .folder && files.contains { ProjectPath.within($0, node.id) }) || (node.kind == .file && files.contains(node.id))
        }.map(\.id))
        for (name, users) in graph.externals where name.lowercased().contains(text) { found.formUnion(users) }
        return found
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)), let found = map.matches else { return false }
        let ids = map.scene.nodes.map(\.id).filter(found.contains)
        guard !ids.isEmpty else { return true }
        let index = map.selection.first.flatMap { ids.firstIndex(of: $0) }.map { ($0 + 1) % ids.count } ?? 0
        map.reveal(ids[index])
        return true
    }

    @objc private func filterClicked() {
        let menu = NSMenu()
        func add(_ title: String, _ on: Bool, _ action: @escaping () -> Void) {
            let item = MapMenuItem(title, action)
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        for (kind, title) in [(DependencyKind.module, "import・読み込み"), (.resource, "画像・データ"), (.style, "スタイル"), (.link, "リンク"), (.symbol, "型名からの推定")] {
            add(title, query.filter.kinds.contains(kind)) { [weak self] in self?.query.filter.kinds.formSymmetricDifference([kind]); self?.update() }
            menu.items.last?.image = Self.swatch(MapRenderer.color(kind))
        }
        menu.addItem(.separator())
        add("確実でない依存（点線）", query.filter.probable) { [weak self] in self?.query.filter.probable.toggle(); self?.update() }
        add("外部ライブラリ", query.filter.externals) { [weak self] in self?.query.filter.externals.toggle(); self?.update() }
        add("Git で変更したファイルを強調", marksChanges) { [weak self] in self?.marksChanges.toggle(); self?.colorChanges() }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: filterButton.bounds.height + 4), in: filterButton)
    }

    private static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
            return true
        }
    }

    @objc private func notesClicked() {
        guard store.loaded else { return }
        let menu = NSMenu(), limit = 40
        func section(_ title: String, _ items: [(String, String, Int?)]) {
            menu.addItem(.sectionTitle("\(title)（\(items.count)）"))
            for (label, path, location) in items.prefix(limit) {
                let item = MapMenuItem(label) { [weak self] in self?.focus(path, location) }
                item.indentationLevel = 1
                item.toolTip = path
                menu.addItem(item)
            }
            if items.count > limit { menu.addItem(.sectionTitle("ほか \(items.count - limit) 件")) }
        }
        section("循環", store.facts.cycles.map { ($0.prefix(4).map(ProjectPath.name).joined(separator: " ↻ ") + ($0.count > 4 ? " ほか \($0.count - 4)" : ""), $0[0], nil) })
        section("未使用の候補", store.facts.unused.sorted().map { ($0, $0, nil) })
        section("未解決", store.graph.issues.keys.sorted().flatMap { path in store.graph.issues[path]!.map { ("\(path)  \($0.text.prefix(50))  — \($0.reason)", path, $0.text.isEmpty ? nil : $0.location) } })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: notes.bounds.height + 4), in: notes)
    }

    private func focus(_ path: String, _ location: Int?) {
        if let location {
            open(path)
            guard let text = editor?.textView.string as NSString?, editor?.fileURL.flatMap({ Refactor.relative($0, to: store.root) }) == path, location <= text.length else { return }
            editor?.reveal(url(path), range: NSRange(location: location, length: 0))
        } else if map.scene.nodes.contains(where: { $0.id == path }) {
            map.reveal(path)
        } else {
            center(on: path)
        }
    }

    private func center(on path: String) {
        pinned = path
        scope.selectedSegment = 0
        shownKey = nil
        update()
    }

    private func open(_ path: String) {
        guard let editor else { return }
        editor.open(url(path))
        if window !== editor.window { editor.window?.orderFront(nil); window?.makeKeyAndOrderFront(nil) }
    }

    private func menu(_ node: MapNode, _ items: [String]) -> NSMenu? {
        guard node.kind != .external, !items.isEmpty else { return nil }
        let menu = NSMenu()
        if items.count == 1 {
            if node.kind == .file {
                menu.addItem(MapMenuItem("開く") { [weak self] in self?.open(node.id) })
                menu.addItem(MapMenuItem("このファイルの周辺を表示") { [weak self] in self?.center(on: node.id) })
            } else {
                menu.addItem(MapMenuItem("フォルダを開いて表示") { [weak self] in self?.map.onToggle?(node.id) })
            }
            menu.addItem(.separator())
            menu.addItem(MapMenuItem("名前を変更…") { [weak self] in self?.map.onRename?(node.id) })
        }
        menu.addItem(MapMenuItem(items.count == 1 ? "移動…" : "\(items.count) 件を移動…") { [weak self] in self?.chooseFolder(items) })
        if items.count == 1 {
            menu.addItem(MapMenuItem("削除…") { [weak self] in self?.trash(node.id) })
            menu.addItem(.separator())
            menu.addItem(MapMenuItem("Finder で表示") { [weak self] in self.map { NSWorkspace.shared.activateFileViewerSelecting([$0.url(node.id)]) } })
        }
        return menu
    }

    private func chooseFolder(_ items: [String]) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = projectRoot
        panel.prompt = "移動"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let target = panel.url else { return }
            let path = ProjectFiles.root(target).path == self.store.root.path ? "" : Refactor.relative(target, to: self.store.root)
            guard let path else { self.editor?.showMessage("プロジェクトの中のフォルダを選んでください。"); return }
            guard MapView.accepts(path, items) else { return }
            DispatchQueue.main.async { self.map.onMove?(items, path) }
        }
    }

    static func dependents(_ path: String, _ graph: DependencyGraph) -> [String] {
        Set(graph.edges.filter { ProjectPath.within($0.to, path) && !ProjectPath.within($0.from, path) }.map(\.from)).sorted()
    }

    private func trash(_ path: String) {
        let users = Self.dependents(path, store.graph)
        let note = users.isEmpty ? "このファイルを使っているファイルは見つかりません。"
            : "\(users.count) 件のファイルが使っています\n" + users.prefix(8).map { "・" + $0 }.joined(separator: "\n") + (users.count > 8 ? "\nほか \(users.count - 8) 件" : "")
        editor?.trashFile(url(path), note: note)
    }

    func whenReady(_ action: @escaping (MapPane) -> Void) {
        waiting = action
        update()
    }

    private func ready() {
        guard !store.running, let action = waiting else { return }
        waiting = nil
        guard !map.scene.nodes.isEmpty else {
            Toasts.post("書き出す図がありません", message: "ファイルを開くか、「全体」に切り替えてください。", in: window)
            return
        }
        action(self)
    }

    @objc private func exportClicked() {
        exportMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: exportButton.bounds.height + 4), in: exportButton)
    }

    func exportMenu() -> NSMenu {
        let menu = NSMenu(), enabled = store.loaded && finished == token && !map.scene.nodes.isEmpty
        menu.autoenablesItems = false
        func add(_ title: String, _ action: @escaping (MapPane) -> Void) {
            let item = MapMenuItem(title) { [weak self] in self.map(action) }
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.addItem(.sectionTitle("表示中の図"))
        add("画像を保存…") { $0.saveImage() }
        add("画像をコピー") { $0.copyImage() }
        add("Mermaid をコピー") { $0.copyMermaid() }
        menu.addItem(.separator())
        menu.addItem(.sectionTitle("プロジェクトのレポート"))
        add("レポートを保存…") { $0.saveReport() }
        add("レポートをコピー") { $0.copyReport() }
        return menu
    }

    func copyMermaid() {
        let scene = map.scene, text = MapExport.mermaid(scene)
        copy(text, "Mermaid をコピーしました", MapExport.fits(scene, text) ? nil : "図が大きいため、表示できないことがあります。「ファイルの周辺」か「絞り込み」で減らしてください。")
    }

    private func report() -> String { MapExport.report(projectRoot.lastPathComponent, store.graph, store.facts, map.scene) }

    func copyReport() { copy(report(), "レポートをコピーしました") }

    private func copy(_ text: String, _ title: String, _ message: String? = nil) {
        Self.pasteboard.clearContents()
        let done = Self.pasteboard.setString(text, forType: .string)
        Toasts.post(done ? title : "コピーできませんでした", message: done ? message : nil, in: window)
    }

    private func copyImage() {
        let make = map.exporter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = make()?.representation(using: .png, properties: [:])
            DispatchQueue.main.async {
                var done = false
                if let data {
                    Self.pasteboard.clearContents()
                    done = Self.pasteboard.setData(data, forType: .png)
                }
                Toasts.post(done ? "画像をコピーしました" : "画像を作れませんでした", in: self?.window)
            }
        }
    }

    private func saveImage() {
        let make = map.exporter()
        save("png", .png) { make()?.representation(using: .png, properties: [:]) }
    }

    private func saveReport() {
        let text = report()
        save("md", UTType(filenameExtension: "md") ?? .plainText) { Data(text.utf8) }
    }

    private func save(_ ext: String, _ type: UTType, _ make: @escaping () -> Data?) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "\(projectRoot.lastPathComponent)-map.\(ext)"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                var problem: String?
                do {
                    if let data = make() { try data.write(to: url, options: .atomic) } else { problem = "画像を作れませんでした" }
                } catch { problem = error.localizedDescription }
                DispatchQueue.main.async {
                    if let problem { Toasts.post("書き出せませんでした", message: problem, in: self?.window); return }
                    Toasts.post("書き出しました", message: url.lastPathComponent, actions: [("Finder で表示", { NSWorkspace.shared.activateFileViewerSelecting([url]) })], in: self?.window)
                }
            }
        }
    }

    @objc private func zoomIn() { map.zoom(1.3) }
    @objc private func zoomOut() { map.zoom(1 / 1.3) }
    @objc private func fitClicked() { map.fit() }
}

private final class MapMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(clicked), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }
    @objc private func clicked() { run() }
}

private extension NSMenuItem {
    static func sectionTitle(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}

#if canImport(FlareStackIDE)
@_cdecl("flarestack_plugin_load")
public func flarestackPluginLoad() { NativePlugins.register(ProjectMappingPlugin()) }
#endif
