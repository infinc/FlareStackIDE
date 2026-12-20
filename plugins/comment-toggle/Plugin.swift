import AppKit

enum CommentSyntax: Equatable {
    case line(String)
    case block(String, String)

    private static let table: [(CommentSyntax, Set<String>)] = [
        (.line("//"), ["swift", "js", "mjs", "cjs", "jsx", "ts", "tsx", "mts", "cts", "c", "h", "cpp", "cc", "cxx", "hpp", "hh", "hxx",
                       "m", "mm", "cs", "go", "rs", "java", "kt", "kts", "scala", "dart", "php", "groovy", "gradle", "zig", "v",
                       "jsonc", "json5", "proto", "glsl", "metal", "sol"]),
        (.line("#"), ["py", "pyw", "pyi", "sh", "bash", "zsh", "ksh", "fish", "rb", "rake", "gemspec", "pl", "pm", "r", "yaml", "yml",
                      "toml", "conf", "cfg", "properties", "env", "dockerfile", "makefile", "mk", "cmake", "nim", "cr", "ex", "exs",
                      "jl", "tf", "ps1", "gitignore", "gitattributes", "editorconfig", "http", "rest"]),
        (.line("--"), ["lua", "sql", "hs", "elm", "ada"]),
        (.line("%"), ["tex", "sty", "erl", "m4"]),
        (.line(";"), ["ini", "lisp", "el", "clj", "cljs", "scm", "asm", "s"]),
        (.block("<!--", "-->"), ["html", "htm", "xhtml", "xml", "svg", "plist", "md", "markdown", "vue", "svelte", "storyboard", "xib"]),
        (.block("/*", "*/"), ["css", "scss", "less", "sass"]),
    ]

    private static let names: [String: String] = ["Dockerfile": "dockerfile", "Makefile": "makefile", "GNUmakefile": "makefile",
                                                  "Gemfile": "rb", "Rakefile": "rb", "Podfile": "rb", "CMakeLists.txt": "cmake"]

    static func of(_ url: URL?) -> CommentSyntax? {
        guard let url else { return nil }
        let name = url.lastPathComponent
        var key = names[name] ?? url.pathExtension.lowercased()
        if key.isEmpty, name.hasPrefix(".") { key = String(name.dropFirst()).lowercased() }
        if name.hasPrefix(".env") { key = "env" }
        return table.first { $0.1.contains(key) }?.0
    }
}

enum CommentEdit {
    private static func indent(_ line: String) -> Int { line.prefix { $0 == " " || $0 == "\t" }.count }

    private static func isBlank(_ line: String) -> Bool { line.allSatisfy { $0 == " " || $0 == "\t" } }

    static func toggle(_ block: String, syntax: CommentSyntax) -> String {
        var lines = block.components(separatedBy: "\n")
        let trailing = block.hasSuffix("\n")
        if trailing { lines.removeLast() }
        let filled = lines.indices.filter { !isBlank(lines[$0]) }
        guard !filled.isEmpty else { return block }
        let result: [String]
        switch syntax {
        case .line(let token):
            let commented = filled.allSatisfy { lines[$0].dropFirst(indent(lines[$0])).hasPrefix(token) }
            if commented {
                result = lines.map { line in
                    guard !isBlank(line) else { return line }
                    let head = line.prefix(indent(line))
                    var rest = line.dropFirst(head.count).dropFirst(token.count)
                    if rest.first == " " { rest = rest.dropFirst() }
                    return String(head) + rest
                }
            } else {
                let column = filled.map { indent(lines[$0]) }.min() ?? 0
                result = lines.map { line in
                    isBlank(line) ? line : String(line.prefix(column)) + token + " " + line.dropFirst(column)
                }
            }
        case .block(let open, let close):
            let first = filled.first!, last = filled.last!
            var start = lines[first], end = lines[last]
            let head = start.prefix(indent(start))
            let trimmedEnd = end.reversed().drop { $0 == " " || $0 == "\t" }
            if start.dropFirst(head.count).hasPrefix(open), String(trimmedEnd.reversed()).hasSuffix(close),
               first != last || start.trimmingCharacters(in: .whitespaces).count >= open.count + close.count {
                var body = start.dropFirst(head.count).dropFirst(open.count)
                if body.first == " " { body = body.dropFirst() }
                start = String(head) + body
                lines[first] = start
                end = lines[last]
                let tail = end.reversed().prefix { $0 == " " || $0 == "\t" }.count
                var content = end.dropLast(tail).dropLast(close.count)
                if content.last == " " { content = content.dropLast() }
                lines[last] = String(content) + String(end.suffix(tail))
            } else {
                lines[first] = String(head) + open + " " + start.dropFirst(head.count)
                end = lines[last]
                let tail = end.reversed().prefix { $0 == " " || $0 == "\t" }.count
                lines[last] = String(end.dropLast(tail)) + " " + close + String(end.suffix(tail))
            }
            result = lines
        }
        return result.joined(separator: "\n") + (trailing ? "\n" : "")
    }
}

private func toggle(_ info: UnsafePointer<CChar>?) {
    let path = info.map { WorkerJSON.decode($0) }?["path"] as? String
    guard let syntax = CommentSyntax.of(path.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }) else { return NSSound.beep() }
    guard let lines = Host.selectedLines else { return }
    let new = CommentEdit.toggle(lines.text, syntax: syntax)
    guard new != lines.text else { return }
    let old = lines.text as NSString
    let length = (new as NSString).length
    var selection = NSRange(location: lines.rangeLocation, length: length)
    if lines.length == 0 {
        let firstOld = old.lineRange(for: NSRange(location: 0, length: 0)).length
        let firstNew = (new as NSString).lineRange(for: NSRange(location: 0, length: 0)).length
        let content = firstNew - ((new as NSString).substring(to: firstNew).hasSuffix("\n") ? 1 : 0)
        let moved = max(0, min(lines.location - lines.rangeLocation + firstNew - firstOld, content))
        selection = NSRange(location: lines.rangeLocation + moved, length: 0)
    } else {
        let trailing = new.hasSuffix("\n") && !lines.endsWithNewline ? 1 : 0
        selection.length = length - trailing
    }
    Host.replaceRange(location: lines.rangeLocation, length: lines.rangeLength, with: new,
                      selectLocation: selection.location, selectLength: selection.length, undoName: "コメントの切り替え")
}

@_cdecl("flarestack_plugin_load_c")
public func flarestackPluginLoadC(_ hostVersion: Int32) -> Int32 {
    guard hostVersion >= 5 else { return 1 }
    Host.onEvent("toggle_comment") { _, info in toggle(info) }
    Host.registerCommand("toggle", "コメントの切り替え") { _ in Host.postEvent("toggleComment") }
    return 0
}
