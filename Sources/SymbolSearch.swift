import AppKit

struct ProjectSymbol: Equatable {
    let name: String
    let kind: String
    let url: URL
    let relative: String
    let line: Int
}

enum SymbolIndex {
    private struct Rule {
        let regex: NSRegularExpression
        let kind: String?
        let kindGroup: Int
        let nameGroup: Int

        init(_ pattern: String, kind: String? = nil, kindGroup: Int = 1, nameGroup: Int = 2) {
            regex = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
            self.kind = kind
            self.kindGroup = kindGroup
            self.nameGroup = nameGroup
        }
    }

    static let maxSymbols = 30_000
    private static let ignored: Set<String> = ["if", "for", "while", "switch", "return", "else", "catch", "sizeof", "do"]

    private static let rules: [String: [Rule]] = {
        let swift = [Rule(#"^[ \t]*(?:@\w+(?:\([^)]*\))?[ \t]+)*(?:(?:public|private|fileprivate|internal|open|final|static|class|override|mutating|nonisolated|indirect|lazy)[ \t]+)*(func|class|struct|enum|protocol|extension|actor|typealias)[ \t]+([A-Za-z_][A-Za-z0-9_.]*)"#)]
        let script = [
            Rule(#"^[ \t]*(?:export[ \t]+)?(?:default[ \t]+)?(?:async[ \t]+)?(function\*?|class|interface|enum|type)[ \t]+([A-Za-z_$][\w$]*)"#),
            Rule(#"^[ \t]*(?:export[ \t]+)?(?:const|let|var)[ \t]+([A-Za-z_$][\w$]*)[ \t]*(?::[^=\n]+)?=[ \t]*(?:async[ \t]*)?(?:function\b|\([^)\n]*\)[ \t]*(?::[^=\n]+)?=>|[A-Za-z_$][\w$]*[ \t]*=>)"#, kind: "function", kindGroup: 0, nameGroup: 1),
        ]
        let python = [Rule(#"^[ \t]*(?:async[ \t]+)?(def|class)[ \t]+([A-Za-z_]\w*)"#)]
        let go = [Rule(#"^(func)[ \t]+(?:\([^)]*\)[ \t]*)?([A-Za-z_]\w*)"#), Rule(#"^(type)[ \t]+([A-Za-z_]\w*)"#)]
        let rust = [Rule(#"^[ \t]*(?:pub(?:\([^)]*\))?[ \t]+)?(?:(?:async|unsafe|const)[ \t]+)*(fn|struct|enum|trait|mod|type)[ \t]+([A-Za-z_]\w*)"#)]
        let jvm = [Rule(#"^[ \t]*(?:(?:public|private|protected|internal|static|final|abstract|open|data|sealed|partial|override|suspend)[ \t]+)*(class|interface|enum|object|record|fun|trait)[ \t]+([A-Za-z_]\w*)"#)]
        let ruby = [Rule(#"^[ \t]*(def|class|module)[ \t]+(?:self\.)?([A-Za-z_]\w*[?!=]?)"#)]
        let php = [Rule(#"^[ \t]*(?:(?:public|private|protected|static|abstract|final)[ \t]+)*(function|class|interface|trait)[ \t]+([A-Za-z_]\w*)"#)]
        let native = [
            Rule(#"^[ \t]*(struct|class|enum|namespace)[ \t]+([A-Za-z_]\w*)"#),
            Rule(#"^[A-Za-z_][\w \t\*&:<>,]*[ \t\*&]([A-Za-z_]\w*)\([^;{)]*\)[ \t]*(?:const[ \t]*)?\{?[ \t]*$"#, kind: "function", kindGroup: 0, nameGroup: 1),
        ]
        let markdown = [Rule(#"^#{1,6}[ \t]+(.+?)[ \t]*#*[ \t]*$"#, kind: "見出し", kindGroup: 0, nameGroup: 1)]
        let shell = [Rule(#"^[ \t]*(?:function[ \t]+)?([A-Za-z_][\w-]*)[ \t]*\(\)[ \t]*\{?"#, kind: "function", kindGroup: 0, nameGroup: 1)]
        var table: [String: [Rule]] = [:]
        for (extensions, list) in [
            (["swift"], swift), (["js", "jsx", "mjs", "cjs", "ts", "tsx"], script), (["py"], python), (["go"], go), (["rs"], rust),
            (["java", "kt", "kts", "scala", "cs"], jvm), (["rb"], ruby), (["php"], php),
            (["c", "h", "cpp", "cc", "hpp", "m", "mm"], native), (["md", "markdown"], markdown), (["sh", "bash", "zsh"], shell),
        ] {
            extensions.forEach { table[$0] = list }
        }
        return table
    }()

    static func supports(_ url: URL) -> Bool { rules[url.pathExtension.lowercased()] != nil }

    static func scan(_ text: String, extension ext: String) -> [(name: String, kind: String, line: Int)] {
        guard let list = rules[ext.lowercased()], !text.isEmpty else { return [] }
        let ns = text as NSString
        let starts = LineIndex.starts(ns)
        var found: [(name: String, kind: String, line: Int)] = []
        var seen = Set<String>()
        for rule in list {
            rule.regex.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
                guard let match, match.range(at: rule.nameGroup).location != NSNotFound else { return }
                let name = ns.substring(with: match.range(at: rule.nameGroup))
                guard !ignored.contains(name) else { return }
                let kind = rule.kind ?? (match.range(at: rule.kindGroup).location == NSNotFound ? "" : ns.substring(with: match.range(at: rule.kindGroup)))
                let line = LineIndex.line(of: match.range(at: rule.nameGroup).location, in: starts) + 1
                guard seen.insert("\(line):\(name)").inserted else { return }
                found.append((name, kind, line))
            }
        }
        return found.sorted { $0.line < $1.line }
    }

    private static var cache: [String: [String: (stamp: Date, symbols: [ProjectSymbol])]] = [:]
    private static let lock = NSLock()

    static func symbols(in base: URL, cancelled: () -> Bool = { false }) -> [ProjectSymbol] {
        let key = base.standardizedFileURL.path
        let prefix = key + "/"
        lock.lock()
        var entries = cache[key] ?? [:]
        lock.unlock()
        var current: [String: (stamp: Date, symbols: [ProjectSymbol])] = [:]
        var total = 0
        for url in ProjectSearch.files(in: base) where supports(url) {
            if cancelled() || total >= maxSymbols { break }
            let path = url.standardizedFileURL.path
            let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if let known = entries[path], known.stamp == stamp {
                current[path] = known
                total += known.symbols.count
                continue
            }
            let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
            let symbols = ProjectSearch.read(url).map { file in
                scan(file.text, extension: url.pathExtension).map { ProjectSymbol(name: $0.name, kind: $0.kind, url: url, relative: relative, line: $0.line) }
            } ?? []
            current[path] = (stamp, symbols)
            total += symbols.count
        }
        entries = current
        lock.lock()
        if !cancelled() { cache[key] = entries }
        lock.unlock()
        return entries.values.flatMap(\.symbols).sorted { $0.relative != $1.relative ? $0.relative < $1.relative : $0.line < $1.line }
    }
}

extension EditorWindowController {
    private static let symbolPalettes = NSMapTable<NSWindow, CommandPalette>.weakToStrongObjects()

    @objc func showSymbolSearch(_ sender: Any?) {
        guard let window else { return }
        let palette = Self.symbolPalettes.object(forKey: window) ?? CommandPalette()
        Self.symbolPalettes.setObject(palette, forKey: window)
        if palette.isVisible { return palette.close() }
        let base = baseDirectory
        palette.show(over: window, commands: [], placeholder: "シンボルを読み込み中…", recordsRecent: false)
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak palette] in
            let list = SymbolIndex.symbols(in: base)
            DispatchQueue.main.async {
                guard let self, let palette, palette.isVisible else { return }
                let commands = list.map { symbol in
                    PaletteCommand(id: "symbol.\(symbol.relative):\(symbol.line):\(symbol.name)", title: symbol.name,
                                   detail: "\(symbol.kind)　\(symbol.relative):\(symbol.line)") { [weak self] in
                        self?.openLocation(symbol.url, line: symbol.line, column: nil)
                    }
                }
                palette.update(commands: commands, placeholder: commands.isEmpty ? "シンボルが見つかりません" : "シンボルへ移動（\(commands.count) 件）")
            }
        }
    }
}
