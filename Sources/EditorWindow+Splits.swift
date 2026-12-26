import AppKit

struct PaneDrop {
    let rect: NSRect
    let title: String
    let perform: () -> Void
}

extension SplitPane {
    static var onNewSplit: ((SplitPane, URL) -> Void)?

    @objc func newSplitItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        Self.onNewSplit?(self, url)
    }
}

extension EditorWindowController {
    var splitPanes: [SplitPane] { paneLayout.ids.compactMap { panes[$0] } }

    var splitPane: SplitPane? { splitPanes.first }

    var allSplitURLs: [URL] { splitPanes.flatMap(\.urls) }

    var canAddPane: Bool { 1 + panes.count < EditorLayout.maxPanes }

    var defaultEdge: PaneEdge { UserDefaults.standard.bool(forKey: "Editor.SplitStacked") ? .down : .right }

    var activePaneID: Int { recentPanes.last { paneLayout.ids.contains($0) } ?? EditorLayout.main }

    static func installSplitHooks() {
        SplitPane.onNewSplit = { pane, url in
            (pane.window?.windowController as? EditorWindowController)?.openInNewSplit(url, from: pane)
        }
        TabItemView.dropTarget = { tab, point in
            guard let url = tab.url, let editor = tab.window?.windowController as? EditorWindowController else { return nil }
            return editor.drop(url, tab: tab, at: point)
        }
    }

    func watchPaneFocus() {
        paneFocus = window?.observe(\.firstResponder) { [weak self] window, _ in
            guard let self, let view = window.firstResponder as? NSView, view.isDescendant(of: self.editorSplit),
                  let id = self.paneLayout.ids.first(where: { self.paneView($0).map(view.isDescendant) ?? false }), self.recentPanes.last != id else { return }
            self.recentPanes.removeAll { $0 == id }
            self.recentPanes.append(id)
        }
    }

    func paneView(_ id: Int) -> NSView? { id == EditorLayout.main ? editorPane : panes[id] }

    func paneID(_ pane: SplitPane) -> Int? { panes.first { $0.value === pane }?.key }

    func arrangePanes() {
        let focused = (window?.firstResponder as? NSView).flatMap { $0.isDescendant(of: editorSplit) ? $0 : nil }
        func view(_ node: PaneNode, _ path: [Int]) -> NSView {
            if case .pane(let id) = node { return paneView(id) ?? NSView() }
            let split = PaneSplitView(frame: .zero)
            fill(split, node, path)
            return split
        }
        func fill(_ split: PaneSplitView, _ node: PaneNode, _ path: [Int]) {
            guard case .split(let vertical, let children, let ratios) = node else {
                split.onRatios = nil
                return split.arrange([view(node, path)], vertical: defaultEdge.vertical, ratios: [1], minimums: [EditorLayout.minimum])
            }
            split.onRatios = { [weak self] in
                self?.paneLayout.setRatios($0, at: path)
                self?.layoutChanged()
            }
            split.arrange(children.enumerated().map { view($1, path + [$0]) }, vertical: vertical, ratios: ratios, minimums: children.map(EditorLayout.minimum))
        }
        fill(editorSplit, paneLayout.root, [])
        editorSplit.layoutSubtreeIfNeeded()
        if let focused, focused.window === window, window?.firstResponder !== focused { window?.makeFirstResponder(focused) }
        layoutChanged()
    }

    private func layoutChanged() { NotificationCenter.default.post(name: .editorLayoutChanged, object: self) }

    private func refuse(_ message: String) {
        Toasts.post("これ以上分割できません", message: message, in: window)
    }

    func addPane(beside target: Int? = nil, edge: PaneEdge? = nil) -> SplitPane? {
        guard canAddPane else {
            refuse(L("分割は \(EditorLayout.maxPanes) つまでです"))
            return nil
        }
        let id = (recentPanes + paneLayout.ids).max().map { $0 + 1 } ?? 1
        guard let next = try? paneLayout.inserting(id, beside: target ?? activePaneID, edge: edge ?? defaultEdge) else {
            refuse(L("これより深くは分割できません"))
            return nil
        }
        let size = editorSplit.bounds.size
        guard size.width <= 0 || size.height <= 0 || next.fits(size) else {
            refuse(L("ウィンドウを広げるか、ほかの分割を閉じてください"))
            return nil
        }
        let pane = makePane(id)
        panes[id] = pane
        paneLayout = next
        arrangePanes()
        return pane
    }

    private func owner(of url: URL) -> Int? {
        if buffers[url] != nil { return EditorLayout.main }
        return paneLayout.ids.first { panes[$0]?.contains(url) == true }
    }

    private func release(_ url: URL, from id: Int) {
        if let pane = panes[id] { _ = pane.take(url) } else { detachTab(url) }
    }

    func openInNewSplit(_ url: URL, from source: SplitPane? = nil, beside target: Int? = nil, edge: PaneEdge? = nil) {
        let from = source.flatMap(paneID) ?? owner(of: url)
        if from == EditorLayout.main, selectedURL == url { keepView() }
        let buffer = documents.buffer(for: url)
        guard let pane = addPane(beside: target ?? from, edge: edge) else { return }
        pane.open(buffer)
        if let from { release(url, from: from) }
        window?.makeFirstResponder(pane.textView)
        updateCloud()
    }

    func moveTab(_ url: URL, from source: Int, to target: Int) {
        guard source != target, url.isFileURL else { return }
        let buffer = documents.buffer(for: url)
        if target == EditorLayout.main {
            buffers[url] = buffer
            open(url)
        } else {
            guard let pane = panes[target] else { return }
            if source == EditorLayout.main, selectedURL == url { keepView() }
            pane.open(buffer)
        }
        release(url, from: source)
        focusPane(target)
        updateCloud()
    }

    func drop(_ url: URL, tab: TabItemView, at point: NSPoint) -> PaneDrop? {
        guard url.isFileURL, let content = window?.contentView,
              let source = paneLayout.ids.first(where: { paneView($0).map(tab.isDescendant) ?? false }),
              let target = paneLayout.ids.first(where: { id in paneView(id).map { $0.bounds.contains($0.convert(point, from: nil)) } ?? false }),
              let view = paneView(target) else { return nil }
        if source == target, point.y > tab.convert(tab.bounds, to: nil).minY - 40 { return nil }
        let frame = view.convert(view.bounds, to: nil)
        let x = (point.x - frame.minX) / max(frame.width, 1), y = (frame.maxY - point.y) / max(frame.height, 1)
        let near: (edge: PaneEdge, distance: CGFloat)? = [(PaneEdge.left, x), (.right, 1 - x), (.up, y), (.down, 1 - y)].min { $0.1 < $1.1 }
        let area = { (rect: NSRect) in content.convert(rect, from: nil).insetBy(dx: 6, dy: 6) }
        guard let near, near.distance < 0.25, canAddPane else {
            guard source != target else { return nil }
            return PaneDrop(rect: area(frame), title: L("この画面へ移す")) { [weak self] in self?.moveTab(url, from: source, to: target) }
        }
        if source == target, let pane = panes[source], pane.urls.count < 2 { return nil }
        var half = frame
        switch near.edge {
        case .left: half.size.width /= 2
        case .right: half.size.width /= 2; half.origin.x += half.width
        case .down: half.size.height /= 2
        case .up: half.size.height /= 2; half.origin.y += half.height
        }
        return PaneDrop(rect: area(half), title: L("ここで離すと分割で開く")) { [weak self] in
            guard let self else { return }
            self.openInNewSplit(url, from: self.panes[source], beside: target, edge: near.edge)
        }
    }

    private func paneText(_ id: Int) -> NSTextView? { id == EditorLayout.main ? textView : panes[id]?.textView }

    func focusPane(_ id: Int) {
        guard let text = paneText(id) else { return }
        window?.makeFirstResponder(text)
    }

    func pane(_ edge: PaneEdge, of id: Int) -> Int? {
        guard let from = paneView(id).map({ $0.convert($0.bounds, to: nil) }) else { return nil }
        let candidates = paneLayout.ids.compactMap { other -> (id: Int, gap: CGFloat, overlap: CGFloat)? in
            guard other != id, let to = paneView(other).map({ $0.convert($0.bounds, to: nil) }) else { return nil }
            let gap: CGFloat
            switch edge {
            case .left: gap = from.minX - to.maxX
            case .right: gap = to.minX - from.maxX
            case .up: gap = to.minY - from.maxY
            case .down: gap = from.minY - to.maxY
            }
            let overlap = edge.vertical ? min(from.maxY, to.maxY) - max(from.minY, to.minY) : min(from.maxX, to.maxX) - max(from.minX, to.minX)
            return gap >= -1 && overlap > 0 ? (other, gap, overlap) : nil
        }
        return candidates.min { ($0.gap.rounded(), -$0.overlap) < ($1.gap.rounded(), -$1.overlap) }?.id
    }

    private func focus(_ edge: PaneEdge) {
        guard let id = pane(edge, of: activePaneID) else { return NSSound.beep() }
        focusPane(id)
    }

    @objc func focusPaneLeft(_ sender: Any?) { focus(.left) }
    @objc func focusPaneRight(_ sender: Any?) { focus(.right) }
    @objc func focusPaneUp(_ sender: Any?) { focus(.up) }
    @objc func focusPaneDown(_ sender: Any?) { focus(.down) }

    @objc func focusNextPane(_ sender: Any?) {
        let ids = paneLayout.ids
        guard ids.count > 1, let index = ids.firstIndex(of: activePaneID) else { return NSSound.beep() }
        focusPane(ids[(index + 1) % ids.count])
    }

    private func splitActive(_ edge: PaneEdge) {
        let id = activePaneID
        guard let buffer = id == EditorLayout.main ? current : panes[id]?.current else { return NSSound.beep() }
        guard let pane = addPane(beside: id, edge: edge) else { return }
        pane.open(buffer)
        updateCloud()
    }

    @objc func splitRight(_ sender: Any?) { splitActive(.right) }
    @objc func splitDown(_ sender: Any?) { splitActive(.down) }

    private var activeURL: URL? { (activePaneID == EditorLayout.main ? current : panes[activePaneID]?.current)?.url }

    func openBeside(_ url: URL) {
        guard url.isFileURL else { return }
        let buffer = documents.buffer(for: url)
        let focused = splitPanes.first { $0.textView === window?.firstResponder }
        guard let pane = splitPanes.first(where: { $0 !== focused && !$0.holds(buffer) }) ?? addPane() else { return }
        pane.open(buffer)
        updateCloud()
    }

    @objc func openBesideItem(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL ?? activeURL { openBeside(url) }
    }

    @objc func splitCurrentFile(_ sender: Any?) {
        guard let url = activeURL else { return NSSound.beep() }
        openInNewSplit(url, from: panes[activePaneID])
    }

    @objc func evenSplits(_ sender: Any?) {
        guard !panes.isEmpty else { return }
        paneLayout = paneLayout.evened()
        arrangePanes()
    }

    @objc func toggleSplitOrientation(_ sender: Any?) {
        let next = paneLayout.turning(activePaneID), size = editorSplit.bounds.size
        guard panes.isEmpty || size.width <= 0 || size.height <= 0 || next.fits(size) else {
            return refuse(L("ウィンドウを広げるか、ほかの分割を閉じてください"))
        }
        UserDefaults.standard.set(defaultEdge.vertical, forKey: "Editor.SplitStacked")
        paneLayout = next
        arrangePanes()
    }

    @objc func openNewSplitTab(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { openInNewSplit(url) }
    }

    func makePane(_ id: Int) -> SplitPane {
        let pane = SplitPane()
        pane.onChange = { [weak self] in self?.updateCloud() }
        pane.onEmpty = { [weak self, weak pane] in if let pane { self?.closePane(pane) } }
        pane.baseDirectory = { [weak self] in self?.projectDirectory }
        pane.onError = { [weak self] in self?.showError($0) }
        pane.isHeldElsewhere = { [weak self, weak pane] buffer in
            guard let self else { return false }
            return self.buffers.values.contains { $0 === buffer } || self.splitPanes.contains { $0 !== pane && $0.holds(buffer) }
        }
        pane.tabColor = { [weak self] in self?.gitState($0)?.color }
        pane.onMoveLeft = { [weak self, weak pane] url in
            guard let self, let pane, let id = self.paneID(pane) else { return }
            self.moveTab(url, from: id, to: EditorLayout.main)
        }
        return pane
    }

    func closePane(_ pane: SplitPane) {
        guard let id = paneID(pane) else { return }
        let near = paneLayout.neighbor(of: id)
        panes[id] = nil
        paneLayout = paneLayout.removing(id)
        recentPanes.removeAll { $0 == id }
        pane.detachAddons()
        arrangePanes()
        updateCloud()
        focusPane(recentPanes.last { paneLayout.ids.contains($0) } ?? near ?? EditorLayout.main)
    }
}
