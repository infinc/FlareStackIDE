import Foundation

func fileSearchTests() {
    suite("ファイルへ移動") {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("fs-file-search-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        for path in ["Sources/main.swift", "Sources/Deep/Main+Extra.swift", "README.md", "node_modules/pkg/index.js", "docs/domain.md"] {
            let url = base.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data())
        }
        var opened: [String] = []
        let commands = FileIndex.commands(in: base) { opened.append($0.lastPathComponent) }
        check(Set(commands.map(\.id)), Set(["file.Sources/main.swift", "file.Sources/Deep/Main+Extra.swift", "file.README.md", "file.docs/domain.md"]), "node_modules は除く")
        check(FileIndex.title("README.md"), "README.md", "ルートのファイルは名前だけ")
        check(FileIndex.title("Sources/Deep/x.swift"), "x.swift　Sources/Deep", "名前のあとに場所")
        let ranked = commands.compactMap { command in CommandPalette.score(command.title, "main").map { (command.id, $0) } }.sorted { $0.1 > $1.1 }
        check(Set(ranked.prefix(2).map(\.0)), Set(["file.Sources/main.swift", "file.Sources/Deep/Main+Extra.swift"]), "名前の先頭が合うものが先")
        check(CommandPalette.score(FileIndex.title("Sources/Deep/x.swift"), "deep x") != nil, true, "場所の語と名前の語を組み合わせられる")
        commands.first { $0.id == "file.README.md" }?.perform()
        check(opened, ["README.md"], "選ぶと開く")
    }
}
