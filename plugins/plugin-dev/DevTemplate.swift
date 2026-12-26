import Foundation

enum DevTemplate: Int, CaseIterable {
    case highlight, preview, native

    var title: String {
        switch self {
        case .highlight: return "JS（色付け）"
        case .preview: return "JS（プレビュー）"
        case .native: return "C API（Swift でコマンドやボタンを追加）"
        }
    }

    static func suggestedID(_ name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? name
        return latin.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    func files(id: String, name: String, author: String) -> [(path: String, text: String)] {
        let readme = Self.readme.replacingOccurrences(of: "{{name}}", with: name)
        return [("plugin.json", manifest(id: id, name: name, author: author)), ("README.md", readme), (self == .native ? "Plugin.swift" : "main.js", code)]
    }

    func write(to folder: URL, id: String, name: String, author: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for file in files(id: id, name: name, author: author) {
            try Data(file.text.utf8).write(to: folder.appendingPathComponent(file.path))
        }
    }

    private func quoted(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    private func manifest(id: String, name: String, author: String) -> String {
        var lines = [
            "\"id\": \(quoted(id))", "\"name\": \(quoted(name))", "\"version\": \"1.0\"", "\"author\": \(quoted(author))",
        ]
        switch self {
        case .highlight:
            lines += ["\"symbol\": \"paintbrush\"", "\"summary\": \"TODO と日付に色をつける\"", "\"fileExtensions\": [\"todo\"]", "\"category\": \"表示\"",
                      "\"files\": [\"main.js\", \"README.md\"]"]
        case .preview:
            lines += ["\"symbol\": \"eye\"", "\"summary\": \"テキストを見出しと段落で表示\"", "\"fileExtensions\": [\"note\"]", "\"category\": \"ビューア\"",
                      "\"files\": [\"main.js\", \"README.md\"]"]
        case .native:
            lines += ["\"symbol\": \"hand.wave\"", "\"summary\": \"今のファイルの行数を表示\"", "\"fileExtensions\": []", "\"category\": \"編集\"",
                      "\"abi\": \"c\"", "\"hostAPI\": 1", "\"files\": [\"plugin.dylib\", \"README.md\"]"]
        }
        return "{\n" + lines.map { "  " + $0 }.joined(separator: ",\n") + "\n}\n"
    }

    private var code: String {
        switch self {
        case .highlight: return Self.highlightCode
        case .preview: return Self.previewCode
        case .native: return Self.nativeCode
        }
    }

    private static let readme = """
    # {{name}}

    このプラグインでできることを書いてください。

    ## 使い方

    1. 使い始めるための操作を書いてください

    ## 更新履歴

    ### v1.0

    - 初版

    """

    private static let highlightCode = #"""
    function palette(dark) {
      return dark ? ["#FF7B72", "#79C0FF"] : ["#CF222E", "#0550AE"];
    }

    function highlight(text, ext, name) {
      const spans = [];
      for (const match of text.matchAll(/\bTODO\b/g)) spans.push(match.index, match[0].length, 0);
      for (const match of text.matchAll(/\b\d{4}-\d{2}-\d{2}\b/g)) spans.push(match.index, match[0].length, 1);
      return spans;
    }

    """#

    private static let previewCode = #"""
    function escape(text) {
      return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    }

    function render(text, settings) {
      const body = text.split(/\n{2,}/).map((part) => {
        if (part.startsWith("# ")) return "<h1>" + escape(part.slice(2)) + "</h1>";
        return "<p>" + escape(part).replace(/\n/g, "<br>") + "</p>";
      }).join("\n");
      const style = `body { background: ${settings.background}; color: ${settings.foreground};
        font: ${settings.fontSize}px -apple-system, sans-serif; padding: 16px; }`;
      return `<head><meta charset="utf-8"><style>${style}</style></head><body>${body}</body>`;
    }

    """#

    private static let nativeCode = #"""
    import Foundation

    private func showLines() {
        guard let text = Host.currentText else { return Host.toast("ファイルを開いてください") }
        let lines = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
        Host.toast("\(lines) 行です")
    }

    @_cdecl("flarestack_plugin_load_c")
    public func flarestackPluginLoadC(_ hostVersion: Int32) -> Int32 {
        Host.registerCommand("show-lines", "行数: 今のファイルの行数を表示") { _ in showLines() }
        return 0
    }

    @_cdecl("flarestack_plugin_unload_c")
    public func flarestackPluginUnloadC() -> Int32 {
        return 0
    }

    """#
}
