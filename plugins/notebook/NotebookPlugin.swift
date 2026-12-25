import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class NotebookPlugin: NativePlugin, FileViewing {
    let id = NotebookSession.pluginID

    func viewer(for url: URL) -> EditorExtension? {
        guard url.pathExtension.lowercased() == "ipynb" else { return nil }
        do { return NotebookView(session: try NotebookSession.open(url)) } catch {
            Toasts.post("ノートブックとして開けませんでした", message: error.localizedDescription)
            return nil
        }
    }

    func windowAddon(for editor: EditorWindowController) -> WindowAddon? { NotebookAddon(editor: editor) }
}

final class NotebookAddon: NSObject, WindowAddon, CommandProviding {
    private weak var editor: EditorWindowController?

    init(editor: EditorWindowController) { self.editor = editor }

    var commands: [PaletteCommand] {
        guard let view = NotebookView.current(in: editor?.window) else { return [] }
        return [
            PaletteCommand(id: "notebook.run", title: "ノートブック: 選んだセルを実行", detail: "⇧↩") { [weak view] in view?.runFocused() },
            PaletteCommand(id: "notebook.runAll", title: "ノートブック: すべてのセルを実行") { [weak view] in view?.runAll() },
            PaletteCommand(id: "notebook.interrupt", title: "ノートブック: 中断") { [weak view] in view?.interrupt() },
            PaletteCommand(id: "notebook.restart", title: "ノートブック: カーネルを再起動") { [weak view] in view?.restart() },
            PaletteCommand(id: "notebook.clear", title: "ノートブック: 出力をすべて消す") { [weak view] in view?.clearOutputs() },
        ]
    }

    func bufferClosed(_ url: URL) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NotebookSession.sweep() } }
    func detach() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NotebookSession.sweep() } }
}
