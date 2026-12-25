import AppKit

extension Notification.Name {
    static let editorLayoutChanged = Notification.Name("FlareStackEditorLayoutChanged")
}

struct LegacySession: Codable {
    var left: [String] = []
    var leftSelected: String?
    var right: [String] = []
    var rightSelected: String?
    var cursors: [String: [Int]] = [:]
}

struct EditorSession: Codable, Equatable {
    struct Pane: Codable, Equatable {
        var id: Int
        var files: [String]
        var selected: String?
        var views: [String: [Int]] = [:]
    }

    enum Problem: Error { case unknownPane, duplicatePane }

    var root: PaneNode
    var panes: [Pane]
    var active: Int?

    init(root: PaneNode, panes: [Pane], active: Int? = nil) {
        self.root = root
        self.panes = panes
        self.active = active
    }

    init(legacy: LegacySession, stacked: Bool = false) {
        let views = { (files: [String]) in legacy.cursors.filter { files.contains($0.key) } }
        let left = Pane(id: EditorLayout.main, files: legacy.left, selected: legacy.leftSelected, views: views(legacy.left))
        guard !legacy.right.isEmpty else {
            self.init(root: .pane(EditorLayout.main), panes: [left])
            return
        }
        self.init(root: .split(vertical: !stacked, children: [.pane(EditorLayout.main), .pane(1)], ratios: [0.5, 0.5]),
                  panes: [left, Pane(id: 1, files: legacy.right, selected: legacy.rightSelected, views: views(legacy.right))], active: EditorLayout.main)
    }

    static func decode(_ data: Data) throws -> EditorSession {
        if let session = try? JSONDecoder().decode(EditorSession.self, from: data) { return session }
        return EditorSession(legacy: try JSONDecoder().decode(LegacySession.self, from: data),
                             stacked: UserDefaults.standard.bool(forKey: "Editor.SplitStacked"))
    }

    func checked() throws -> EditorLayout {
        let layout = try EditorLayout(root)
        guard Set(panes.map(\.id)).count == panes.count else { throw Problem.duplicatePane }
        guard Set(panes.map(\.id)).isSubset(of: layout.ids) else { throw Problem.unknownPane }
        return layout
    }
}

enum SessionCoordinator {
    enum Owner { case relaunch, plugin }

    private static let owners = NSMapTable<EditorWindowController, NSString>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    static func claim(_ editor: EditorWindowController, as owner: Owner) -> Bool {
        guard owners.object(forKey: editor) == nil else { return false }
        owners.setObject("\(owner)" as NSString, forKey: editor)
        return true
    }

    static func goodKey(_ editor: EditorWindowController) -> String { "Session.Good." + editor.baseDirectory.standardizedFileURL.path }

    @discardableResult
    static func restore(_ editor: EditorWindowController, from data: Data?) -> Bool {
        let defaults = UserDefaults.standard, key = goodKey(editor)
        for candidate in [data, defaults.data(forKey: key)].compactMap({ $0 }) {
            guard let session = try? EditorSession.decode(candidate), let layout = try? session.checked() else { continue }
            editor.restore(session, layout: layout)
            defaults.set(candidate, forKey: key)
            return true
        }
        return false
    }
}

extension EditorWindowController {
    private func sessionPath(_ url: URL, outside: Bool) -> String? {
        guard url.isFileURL else { return nil }
        let path = url.standardizedFileURL.path, base = baseDirectory.standardizedFileURL.path
        if path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)) }
        return outside ? path : nil
    }

    private func sessionURL(_ path: String) -> URL? {
        guard !path.split(separator: "/").contains("..") else { return nil }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : baseDirectory.appendingPathComponent(path)
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue ? url : nil
    }

    func captureSession(outside: Bool) -> EditorSession {
        let panes = paneLayout.ids.map { id -> EditorSession.Pane in
            let pane = panes[id]
            var views: [String: [Int]] = [:]
            for buffer in (pane?.buffers ?? buffers).values {
                guard let path = sessionPath(buffer.url, outside: outside), let state = pane?.savedView(buffer) ?? (pane == nil ? savedView(buffer) : nil) else { continue }
                let range = state.ranges.first ?? NSRange()
                views[path] = [range.location, range.length, state.top, Int(state.offset)]
            }
            let selected = pane == nil ? selectedURL : pane?.current?.url
            return .init(id: id, files: (pane?.urls ?? openURLs).compactMap { sessionPath($0, outside: outside) },
                         selected: selected.flatMap { sessionPath($0, outside: outside) }, views: views)
        }
        return EditorSession(root: paneLayout.root, panes: panes, active: activePaneID)
    }

    func savedView(_ buffer: Buffer) -> ViewState? {
        if buffer === current { keepView() }
        return views[buffer]
    }

    func restore(_ session: EditorSession, layout: EditorLayout) {
        guard panes.isEmpty else { return }
        let state = { (saved: [Int]) -> ViewState? in
            guard saved.count >= 2, saved.allSatisfy({ $0 >= 0 && $0 < Int32.max }) else { return nil }
            return ViewState(ranges: [NSRange(location: saved[0], length: saved[1])], carets: [], top: saved.count > 3 ? saved[2] : 0,
                             offset: CGFloat(saved.count > 3 ? saved[3] : saved.count > 2 ? saved[2] : 0), left: 0)
        }
        let files = { (saved: EditorSession.Pane?) in
            (saved?.files ?? []).compactMap { path in self.sessionURL(path).map { (path: path, url: $0) } }
        }
        let saved = Dictionary(uniqueKeysWithValues: session.panes.map { ($0.id, $0) })
        let others = layout.ids.filter { $0 != EditorLayout.main }
        let used = others.filter { !files(saved[$0]).isEmpty }
        paneLayout = others.filter { !used.contains($0) }.reduce(layout) { $0.removing($1) }
        used.forEach { panes[$0] = makePane($0) }
        arrangePanes()
        window?.contentView?.layoutSubtreeIfNeeded()

        let main = files(saved[EditorLayout.main])
        for file in main {
            let buffer = documents.buffer(for: file.url)
            views[buffer] = (saved[EditorLayout.main]?.views[file.path]).flatMap(state)
            open(file.url)
        }
        if let selected = main.first(where: { $0.path == saved[EditorLayout.main]?.selected }), selected.url != self.selectedURL { open(selected.url) }
        for id in used {
            guard let pane = panes[id] else { continue }
            let list = files(saved[id])
            for file in list { pane.add(documents.buffer(for: file.url), view: (saved[id]?.views[file.path]).flatMap(state)) }
            if let selected = list.first(where: { $0.path == saved[id]?.selected }) ?? list.last { pane.select(selected.url) }
        }
        focusPane(session.active.flatMap { paneLayout.ids.contains($0) ? $0 : nil } ?? EditorLayout.main)
        updateCloud()
    }
}
