import AppKit

enum FileIndex {
    static func commands(in base: URL, open: @escaping (URL) -> Void) -> [PaletteCommand] {
        let prefix = base.standardizedFileURL.path + "/"
        return ProjectSearch.files(in: base).map { url in
            let path = url.standardizedFileURL.path
            let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
            return PaletteCommand(id: "file.\(relative)", title: title(relative)) { open(url) }
        }
    }

    static func title(_ relative: String) -> String {
        let name = (relative as NSString).lastPathComponent
        let directory = (relative as NSString).deletingLastPathComponent
        return directory.isEmpty ? name : "\(name)　\(directory)"
    }
}

extension EditorWindowController {
    private static let filePalettes = NSMapTable<NSWindow, CommandPalette>.weakToStrongObjects()

    @objc func showFileSearch(_ sender: Any?) {
        guard let window else { return }
        let palette = Self.filePalettes.object(forKey: window) ?? CommandPalette()
        Self.filePalettes.setObject(palette, forKey: window)
        if palette.isVisible { return palette.close() }
        let base = baseDirectory
        palette.show(over: window, commands: [], placeholder: "ファイルを読み込み中…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak palette] in
            let list = FileIndex.commands(in: base) { [weak self] url in self?.open(url) }
            DispatchQueue.main.async {
                guard self != nil, let palette, palette.isVisible else { return }
                palette.update(commands: list, placeholder: list.isEmpty ? "ファイルが見つかりません" : "ファイルへ移動（\(list.count) 件）")
            }
        }
    }
}
