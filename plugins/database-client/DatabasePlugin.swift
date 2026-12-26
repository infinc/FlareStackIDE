import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class DatabasePlugin: NativePlugin {
    let id = DBPanel.pluginID
    func windowAddon(for editor: EditorWindowController) -> WindowAddon? { DBAddon(editor: editor) }
}

final class DBAddon: NSObject, WindowAddon, CommandProviding {
    private weak var editor: EditorWindowController?
    private var button: ToolStripButton!
    private var feed: FeedView?
    private var panel: DBPanel?

    init(editor: EditorWindowController) {
        self.editor = editor
        super.init()
        button = ToolStripButton(symbol: "server.rack", tip: "データベース", target: self, action: #selector(toggle))
        editor.addStripButton(button, id: DBPanel.pluginID)
    }

    @objc private func toggle() {
        guard let editor else { return }
        let feed = self.feed ?? {
            let panel = DBPanel(), made = FeedView(title: "データベース", content: panel)
            made.onRemove = { [weak self] in self?.toggle() }
            editor.addFeed(made, button: button)
            self.panel = panel
            self.feed = made
            return made
        }()
        editor.toggleBottom(feed)
    }

    var commands: [PaletteCommand] {
        var made = [PaletteCommand(id: "database.toggle", title: "データベース: 開く・閉じる") { [weak self] in self?.toggle() }]
        guard let panel, let feed, !feed.isHidden else { return made }
        made.append(PaletteCommand(id: "database.link", title: "データベース: 接続・切断") { [weak panel] in panel?.toggleLink() })
        if panel.session?.state == .ready { made.append(PaletteCommand(id: "database.run", title: "データベース: SQL を実行", detail: "⌘↩") { [weak panel] in panel?.runQuery() }) }
        if panel.session?.state == .running { made.append(PaletteCommand(id: "database.stop", title: "データベース: 中止") { [weak panel] in panel?.stop() }) }
        return made
    }

    func detach() {
        panel?.close()
        if let feed { editor?.removeFeed(feed) }
        feed = nil
        panel = nil
        button.removeFromSuperview()
    }
}
