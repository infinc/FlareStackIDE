import AppKit

private var extraPaneTable: [ObjectIdentifier: [SplitPane]] = [:]

extension SplitPane {
    static var onNewSplit: ((SplitPane, URL) -> Void)?

    @objc func newSplitItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        Self.onNewSplit?(self, url)
    }
}

extension EditorWindowController {
    static let maxPanes = 4

    var extraPanes: [SplitPane] {
        get { extraPaneTable[ObjectIdentifier(self)] ?? [] }
        set { extraPaneTable[ObjectIdentifier(self)] = newValue.isEmpty ? nil : newValue }
    }

    var splitPanes: [SplitPane] { (splitPane.map { [$0] } ?? []) + extraPanes }

    var allSplitURLs: [URL] { splitPanes.flatMap(\.urls) }

    var canAddPane: Bool { 1 + splitPanes.count < Self.maxPanes }

    func forgetExtraPanes() { extraPanes = [] }

    static func installSplitHooks() {
        SplitPane.onNewSplit = { pane, url in
            (pane.window?.windowController as? EditorWindowController)?.openInNewSplit(url, from: pane)
        }
    }

    func openInNewSplit(_ url: URL, from source: SplitPane? = nil) {
        guard canAddPane else {
            Toasts.post("これ以上分割できません", message: L("分割は \(Self.maxPanes) つまでです"), in: window)
            return
        }
        let buffer: Buffer
        if let source, let taken = source.take(url) {
            buffer = taken
        } else if let owner = splitPanes.first(where: { $0.contains(url) }), let taken = owner.take(url) {
            buffer = taken
        } else if let existing = buffers[url] {
            if selectedURL == url { storeCurrent() }
            buffer = existing
            detachTab(url)
        } else {
            buffer = Buffer(url: url)
        }
        let pane = makePane(first: splitPane == nil)
        pane.open(buffer)
        updateCloud()
    }

    @objc func splitCurrentFile(_ sender: Any?) {
        guard let url = current?.url else { return NSSound.beep() }
        openInNewSplit(url)
    }

    @objc func evenSplits(_ sender: Any?) {
        let count = editorSplit.arrangedSubviews.count
        guard count > 1 else { return }
        editorSplit.adjustSubviews()
        editorSplit.layoutSubtreeIfNeeded()
        let total = editorSplit.isVertical ? editorSplit.bounds.width : editorSplit.bounds.height
        let size = (total - editorSplit.dividerThickness * CGFloat(count - 1)) / CGFloat(count)
        for index in 0..<(count - 1) {
            editorSplit.setPosition(size * CGFloat(index + 1) + editorSplit.dividerThickness * CGFloat(index), ofDividerAt: index)
        }
    }

    @objc func openNewSplitTab(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { openInNewSplit(url) }
    }
}
