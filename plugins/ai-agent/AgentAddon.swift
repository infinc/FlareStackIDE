import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class AgentAddon: NSObject, WindowAddon, CommandProviding {
    static let pluginID = "ai-agent"
    private weak var editor: EditorWindowController?
    private(set) var button: ToolStripButton!
    private(set) var feed: FeedView?
    private(set) var panel: AgentPanel?

    init(editor: EditorWindowController) {
        self.editor = editor
        super.init()
        Self.placeInUpperGroup()
        button = ToolStripButton(symbol: "sparkles", tip: "AI Agent", target: self, action: #selector(toggle))
        editor.addStripButton(button, id: Self.pluginID)
    }

    private static func placeInUpperGroup() {
        let defaults = UserDefaults.standard
        let upper = defaults.stringArray(forKey: EditorWindowController.upperKey) ?? ["folder", "plugin"]
        let lower = defaults.stringArray(forKey: EditorWindowController.lowerKey) ?? []
        guard !upper.contains(pluginID), !lower.contains(pluginID) else { return }
        defaults.set(upper + [pluginID], forKey: EditorWindowController.upperKey)
    }

    var commands: [PaletteCommand] {
        var list = [
            PaletteCommand(id: "ai-agent.open", title: "AI Agent: 開く") { [weak self] in self?.show() },
            PaletteCommand(id: "ai-agent.new", title: "AI Agent: 新しい会話") { [weak self] in
                self?.show()
                self?.panel?.newConversation()
            },
            PaletteCommand(id: "ai-agent.settings", title: "AI Agent: 設定") { [weak self] in
                self?.show()
                self?.panel?.openSettings()
            },
        ]
        if let editor, editor.fileURL != nil, editor.textView.selectedRange().length > 0 {
            list.append(PaletteCommand(id: "ai-agent.selection", title: "AI Agent: 選択範囲について聞く") { [weak self] in self?.askSelection() })
        }
        return list
    }

    private func askSelection() {
        guard let editor, let url = editor.fileURL else { return }
        let text = (editor.textView.string as NSString).substring(with: editor.textView.selectedRange())
        guard !text.isEmpty else { return }
        let base = editor.baseDirectory.standardizedFileURL.path + "/", path = url.standardizedFileURL.path
        show()
        panel?.attach(path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent, text)
    }

    @objc func toggle() {
        guard let editor else { return }
        let feed = self.feed ?? make(editor)
        editor.toggleBottom(feed)
        if !feed.isHidden { DispatchQueue.main.async { [weak self] in self?.panel?.focus() } }
    }

    func show() {
        guard feed?.isHidden ?? true else {
            panel?.focus()
            return
        }
        toggle()
    }

    private func make(_ editor: EditorWindowController) -> FeedView {
        let panel = AgentPanel(editor: editor)
        let history = FeedView.barButton(symbol: "clock.arrow.circlepath", tip: "会話の履歴", target: panel, action: #selector(AgentPanel.showHistory(_:)))
        let new = FeedView.barButton(symbol: "square.and.pencil", tip: "新しい会話", target: panel, action: #selector(AgentPanel.newConversation))
        let settings = FeedView.barButton(symbol: "gearshape", tip: "AI Agent の設定", target: panel, action: #selector(AgentPanel.openSettings))
        let made = FeedView(title: "AI Agent", content: panel, extras: [history, new, settings])
        made.onRemove = { [weak self] in self?.toggle() }
        panel.isShown = { [weak made] in made?.isHidden == false }
        panel.reveal = { [weak self] in self?.show() }
        editor.addFeed(made, button: button)
        self.panel = panel
        feed = made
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
