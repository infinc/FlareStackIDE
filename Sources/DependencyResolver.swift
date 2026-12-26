import Foundation

enum ResolutionConfidence: Int, Comparable, Codable {
    case exact, probable, unresolved

    static func < (a: ResolutionConfidence, b: ResolutionConfidence) -> Bool { a.rawValue < b.rawValue }
}

struct Resolution: Equatable {
    var confidence: ResolutionConfidence
    var target: String?
    var candidates: [String] = []
    var external: String?
    var reason: String?

    static func missing(_ reason: String = "見つかりません", _ candidates: [String] = []) -> Resolution {
        Resolution(confidence: .unresolved, candidates: candidates, reason: reason)
    }

    static func library(_ name: String) -> Resolution { Resolution(confidence: .exact, external: name) }

    static func one(of hits: [String], reason: String = "候補が複数あります", limit: ResolutionConfidence = .exact, limitReason: String? = nil) -> Resolution? {
        var seen = Set<String>()
        let hits = hits.filter { seen.insert($0).inserted }
        guard let first = hits.first else { return nil }
        if hits.count > 1 { return Resolution(confidence: .probable, target: first, candidates: hits, reason: reason) }
        return Resolution(confidence: limit, target: first, candidates: hits, reason: limit == .exact ? nil : limitReason)
    }
}

enum ProjectPath {
    static func parent(_ path: String) -> String { path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "" }
    static func name(_ path: String) -> String { path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path }
    static func ext(_ path: String) -> String {
        let name = name(path)
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...])
    }
    static func stem(_ path: String) -> String {
        let ext = ext(path)
        return ext.isEmpty ? path : String(path.dropLast(ext.count + 1))
    }
    static func child(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    static func join(_ folder: String, _ path: String) -> String? {
        var parts = folder.isEmpty ? [] : folder.components(separatedBy: "/")
        for part in path.components(separatedBy: "/") where !part.isEmpty && part != "." {
            if part == ".." { guard parts.popLast() != nil else { return nil } } else { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }

    static func relative(_ path: String, from folder: String) -> String {
        let to = path.isEmpty ? [] : path.components(separatedBy: "/"), from = folder.isEmpty ? [] : folder.components(separatedBy: "/")
        var shared = 0
        while shared < min(to.count, from.count), to[shared] == from[shared] { shared += 1 }
        let result = (Array(repeating: "..", count: from.count - shared) + to[shared...]).joined(separator: "/")
        return result.isEmpty ? "." : result
    }

    static func ancestors(_ folder: String) -> [String] {
        var list = [folder], current = folder
        while !current.isEmpty {
            current = parent(current)
            list.append(current)
        }
        return list
    }

    static func within(_ path: String, _ folder: String) -> Bool { path == folder || folder.isEmpty || path.hasPrefix(folder + "/") }
}

struct FileTree {
    let files: Set<String>
    let folders: Set<String>
    let named: [String: [String]]
    let outside: (String) -> Bool

    init(_ files: Set<String>, outside: @escaping (String) -> Bool = { _ in false }) {
        self.files = files
        self.outside = outside
        var folders: Set<String> = [""], named: [String: [String]] = [:]
        for file in files {
            named[ProjectPath.name(file), default: []].append(file)
            var folder = ProjectPath.parent(file)
            while folders.insert(folder).inserted { folder = ProjectPath.parent(folder) }
        }
        self.folders = folders
        self.named = named
    }

    func hasFile(_ path: String) -> Bool { files.contains(path) || outside(path) }
    func hasFolder(_ path: String) -> Bool { folders.contains(path) }
}

final class DependencyResolver {
    struct ScriptConfig {
        var base: String?
        var paths: [(pattern: String, targets: [String])] = []
    }

    static let scriptExtensions = ["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "json", "vue", "svelte", "d.ts"]
    static let mapped = ["js": ["ts", "tsx"], "jsx": ["tsx"], "mjs": ["mts"], "cjs": ["cts"]]
    private static let standard: Set<String> = [
        "abc", "argparse", "array", "ast", "asyncio", "base64", "bisect", "calendar", "cmath", "cmd", "code", "codecs", "collections", "colorsys", "concurrent", "configparser",
        "contextlib", "copy", "csv", "ctypes", "curses", "dataclasses", "datetime", "decimal", "difflib", "dis", "email", "enum", "errno", "fileinput", "fnmatch", "fractions",
        "ftplib", "functools", "gc", "getpass", "gettext", "glob", "graphlib", "gzip", "hashlib", "heapq", "hmac", "html", "http", "imaplib", "importlib", "inspect", "io",
        "ipaddress", "itertools", "json", "keyword", "linecache", "locale", "logging", "lzma", "mailbox", "math", "mimetypes", "mmap", "multiprocessing", "numbers", "operator",
        "os", "pathlib", "pdb", "pickle", "pkgutil", "platform", "plistlib", "pprint", "profile", "queue", "random", "re", "readline", "sched", "secrets", "select", "selectors",
        "shelve", "shlex", "shutil", "signal", "site", "smtplib", "socket", "socketserver", "sqlite3", "ssl", "stat", "statistics", "string", "struct", "subprocess", "symtable",
        "sys", "sysconfig", "syslog", "tarfile", "tempfile", "test", "textwrap", "threading", "time", "timeit", "tkinter", "token", "tokenize", "tomllib", "trace", "traceback",
        "types", "typing", "unicodedata", "unittest", "urllib", "uuid", "venv", "warnings", "wave", "weakref", "webbrowser", "xml", "xmlrpc", "zipfile", "zipimport", "zlib", "zoneinfo",
    ]

    let tree: FileTree
    private let content: (String) -> String?
    private let bound: (String) -> Set<String>
    private(set) var configsRead: Set<String> = []
    private var scriptConfigs: [String: ScriptConfig?] = [:]
    private lazy var workspaces: [(name: String, folder: String, main: String?)] = (tree.named["package.json"] ?? []).sorted().compactMap { path in
        guard let text = read(path) else { return nil }
        let entries = JSONScanner.entries(Array(text.utf16)).entries
        guard let name = entries.first(where: { $0.path == ["name"] })?.text else { return nil }
        return (name, ProjectPath.parent(path), entries.first { $0.path == ["source"] || $0.path == ["main"] || $0.path == ["module"] }?.text)
    }
    private lazy var goModules: [(name: String, folder: String)] = (tree.named["go.mod"] ?? []).sorted().flatMap { path -> [(String, String)] in
        guard let text = read(path) else { return [] }
        let folder = ProjectPath.parent(path)
        return text.components(separatedBy: "\n").compactMap { line -> (String, String)? in
            let words = line.components(separatedBy: "//")[0].split(whereSeparator: \.isWhitespace).map(String.init)
            if words.count == 2, words[0] == "module" { return (words[1].trimmingCharacters(in: ["\""]), folder) }
            guard let arrow = words.firstIndex(of: "=>"), arrow + 1 < words.count, words[arrow + 1].hasPrefix("."),
                  let name = words[..<arrow].first(where: { $0 != "replace" && $0 != "(" }), let target = ProjectPath.join(folder, words[arrow + 1]) else { return nil }
            return (name, target)
        }
    }.sorted { $0.0.count > $1.0.count }
    private lazy var pythonFolders: Set<String> = {
        var result = Set<String>()
        for file in tree.files where file.hasSuffix(".py") || file.hasSuffix(".pyi") {
            var folder = ProjectPath.parent(file)
            while result.insert(folder).inserted { folder = ProjectPath.parent(folder) }
        }
        return result
    }()

    init(tree: FileTree, content: @escaping (String) -> String?, bound: @escaping (String) -> Set<String>) {
        self.tree = tree
        self.content = content
        self.bound = bound
    }

    private func read(_ path: String) -> String? {
        configsRead.insert(path)
        return content(path)
    }

    func resolve(_ raw: RawReference, from source: String) -> Resolution? {
        if case .external = raw.form { return .library(raw.text.components(separatedBy: source.hasSuffix(".swift") ? "." : "/")[0]) }
        if let problem = raw.problem { return ignored(raw.text) && !raw.text.isEmpty ? nil : .missing(problem) }
        let folder = ProjectPath.parent(source)
        switch raw.form {
        case .script: return script(raw.text, source)
        case .url: return url(raw.text, folder)
        case .config: return config(raw.text, folder)
        case .sass: return sass(raw.text, folder, less: source.hasSuffix(".less"))
        case .include: return include(raw.text, source)
        case .require: return require(raw.text, folder)
        case .pyImport: return python(raw.text, source)
        case .pyFrom: return python(raw.text, source)
        case let .pyName(module, _, _, _, _): return pythonName(raw.text, module, source)
        case .goImport: return go(raw.text)
        case .rustMod: return rustModule(raw.text, source)
        case .rustUse: return rustUse(raw.text, source)
        case .jvmImport: return jvm(raw.text)
        case .phpInclude, .shellSource: return loose([raw.text], folder)
        case .luaRequire:
            let path = raw.text.replacingOccurrences(of: ".", with: "/")
            return loose([path + ".lua", path + "/init.lua"], folder).map { $0.target == nil ? .library(raw.text.components(separatedBy: ".")[0]) : $0 }
        case .external: return nil
        }
    }

    private func ignored(_ text: String) -> Bool {
        if (text.hasPrefix("#") && !text.hasPrefix("#{")) || text.hasPrefix("//") { return true }
        guard let colon = text.firstIndex(of: ":") else { return false }
        return !text[..<colon].contains("/") && text[..<colon].count > 1
    }

    static func split(_ text: String) -> (path: String, rest: String) {
        let cut = text.firstIndex { $0 == "#" || $0 == "?" } ?? text.endIndex
        return (String(text[..<cut]), String(text[cut...]))
    }

    private func url(_ text: String, _ folder: String) -> Resolution? {
        guard !ignored(text) else { return nil }
        let path = Self.split(text).path
        guard !path.isEmpty else { return nil }
        if path.hasPrefix("/") {
            guard path != "/" else { return nil }
            let hits = (ProjectPath.ancestors(folder) + ["public", "static"]).compactMap { ProjectPath.join($0, path) }.filter(tree.hasFile)
            return .one(of: hits, limit: .probable, limitReason: "先頭が / のパスは公開するフォルダで変わります") ?? .missing()
        }
        for candidate in [path, path.removingPercentEncoding ?? path] {
            guard let full = ProjectPath.join(folder, candidate) else { return .missing("プロジェクトの外を指しています") }
            if tree.hasFile(full) || tree.hasFolder(full) { return .one(of: [full]) }
        }
        return .missing()
    }

    private func config(_ text: String, _ folder: String) -> Resolution? {
        guard !ignored(text) else { return nil }
        guard let full = ProjectPath.join(folder, text) else { return .missing("プロジェクトの外を指しています") }
        if tree.hasFile(full) || tree.hasFolder(full) { return .one(of: [full]) }
        return .one(of: ["js", "json", "ts"].map { full + "." + $0 }.filter(tree.hasFile)) ?? .missing()
    }

    func scriptHits(_ base: String) -> [String] {
        var hits: [String] = []
        if tree.hasFile(base) { hits.append(base) }
        if let others = Self.mapped[ProjectPath.ext(base)] {
            hits += others.map { ProjectPath.stem(base) + "." + $0 }.filter(tree.files.contains)
        }
        guard hits.isEmpty else { return hits }
        hits = Self.scriptExtensions.map { base + "." + $0 }.filter(tree.hasFile)
        hits += Self.scriptExtensions.map { ProjectPath.child(base, "index." + $0) }.filter(tree.hasFile)
        let real = hits.filter { !$0.hasSuffix(".d.ts") }
        return real.isEmpty ? hits : real
    }

    private func script(_ text: String, _ source: String) -> Resolution? {
        guard !text.isEmpty else { return .missing("指定が空です") }
        if text.hasPrefix("node:") || text.hasPrefix("bun:") { return .library(text) }
        guard !ignored(text) || text.hasPrefix("#") else { return nil }
        if text.hasPrefix("#") { return .missing("package.json の imports で決まります") }
        let path = Self.split(text).path, folder = ProjectPath.parent(source)
        if path == "." || path == ".." || path.hasPrefix("./") || path.hasPrefix("../") {
            guard let base = ProjectPath.join(folder, path) else { return .missing("プロジェクトの外を指しています") }
            return .one(of: scriptHits(base)) ?? .missing("見つかりません", [base])
        }
        if path.hasPrefix("/") {
            let hits = ["", "public", "static"].compactMap { ProjectPath.join($0, path) }.flatMap(scriptHits)
            return .one(of: hits, limit: .probable, limitReason: "先頭が / のパスは公開するフォルダで変わります") ?? .missing()
        }
        let config = scriptConfig(folder)
        if let match = Self.match(path, config?.paths ?? []) {
            let hits = match.targets.compactMap { ProjectPath.join("", $0) }.flatMap(scriptHits)
            if let found = Resolution.one(of: hits) { return found }
            if match.pattern != "*" { return .missing("別名の先が見つかりません") }
        }
        let name = path.hasPrefix("@") ? path.components(separatedBy: "/").prefix(2).joined(separator: "/") : path.components(separatedBy: "/")[0]
        if let package = workspaces.first(where: { $0.name == name }) {
            let rest = String(path.dropFirst(name.count))
            let base = ProjectPath.join(package.folder, rest.isEmpty ? package.main ?? "index" : rest) ?? package.folder
            return Resolution(confidence: .probable, target: scriptHits(base).first ?? package.folder, candidates: [package.folder], reason: "package.json の exports で変わります")
        }
        if let base = config?.base, let full = ProjectPath.join(base, path) {
            let hits = scriptHits(full)
            if let found = Resolution.one(of: hits) { return found }
        }
        if path.hasPrefix("@/") || path.hasPrefix("~/") || path.hasPrefix("~~/") { return .missing("別名の設定が見つかりません") }
        return .library(name)
    }

    static func match(_ path: String, _ paths: [(pattern: String, targets: [String])]) -> (pattern: String, targets: [String])? {
        if let exact = paths.first(where: { $0.pattern == path }) { return exact }
        var best: (pattern: String, targets: [String], length: Int)?
        for item in paths {
            guard let star = item.pattern.firstIndex(of: "*") else { continue }
            let head = String(item.pattern[..<star]), tail = String(item.pattern[item.pattern.index(after: star)...])
            guard path.count >= head.count + tail.count, path.hasPrefix(head), path.hasSuffix(tail), head.count >= best?.length ?? 0 else { continue }
            let middle = String(path.dropFirst(head.count).dropLast(tail.count))
            best = (item.pattern, item.targets.map { $0.replacingOccurrences(of: "*", with: middle) }, head.count)
        }
        return best.map { ($0.pattern, $0.targets) }
    }

    func scriptConfig(_ folder: String) -> ScriptConfig? {
        if let known = scriptConfigs[folder] { return known }
        var found: ScriptConfig?
        if let name = ["tsconfig.json", "jsconfig.json"].first(where: { tree.files.contains(ProjectPath.child(folder, $0)) }) {
            var visited = Set<String>()
            found = load(ProjectPath.child(folder, name), &visited)
        } else if !folder.isEmpty {
            found = scriptConfig(ProjectPath.parent(folder))
        }
        scriptConfigs[folder] = .some(found)
        return found
    }

    private func load(_ path: String, _ visited: inout Set<String>) -> ScriptConfig? {
        guard visited.insert(path).inserted, let text = read(path) else { return nil }
        let entries = JSONScanner.entries(Array(text.utf16)).entries
        let folder = ProjectPath.parent(path)
        var config = ScriptConfig()
        func file(_ spec: String) -> String? {
            guard let full = ProjectPath.join(folder, spec) else { return nil }
            return [full, full + ".json", ProjectPath.child(full, "tsconfig.json")].first(where: tree.files.contains)
        }
        for entry in entries where entry.path.first == "extends" && entry.text.hasPrefix(".") {
            guard let parent = file(entry.text).flatMap({ load($0, &visited) }) else { continue }
            config.base = parent.base ?? config.base
            if !parent.paths.isEmpty { config.paths = parent.paths }
        }
        if let base = entries.first(where: { $0.path == ["compilerOptions", "baseUrl"] }) { config.base = ProjectPath.join(folder, base.text) }
        var own: [(pattern: String, targets: [String])] = []
        for entry in entries where entry.path.count == 4 && entry.path[0] == "compilerOptions" && entry.path[1] == "paths" {
            guard let target = ProjectPath.join(config.base ?? folder, entry.text) else { continue }
            if let index = own.firstIndex(where: { $0.pattern == entry.path[2] }) { own[index].targets.append(target) } else { own.append((entry.path[2], [target])) }
        }
        if !own.isEmpty { config.paths = own }
        if config.paths.isEmpty {
            for entry in entries where entry.path.first == "references" && entry.path.last == "path" {
                guard let other = file(entry.text), ProjectPath.parent(other) == folder, let linked = load(other, &visited) else { continue }
                config.base = config.base ?? linked.base
                for item in linked.paths where !config.paths.contains(where: { $0.pattern == item.pattern }) { config.paths.append(item) }
            }
        }
        return config
    }

    private func sass(_ text: String, _ folder: String, less: Bool) -> Resolution? {
        guard !ignored(text), !text.hasPrefix("sass:") else { return nil }
        if text.hasPrefix("~") { return .library(text.dropFirst().components(separatedBy: "/")[0]) }
        func hits(_ base: String) -> [String] {
            let parent = ProjectPath.parent(base), name = ProjectPath.name(base), ext = ProjectPath.ext(base)
            let names = ["scss", "sass", "css", "less"].contains(ext) ? [name, "_" + name]
                : less ? [name + ".less", name + ".css"] : [name + ".scss", name + ".sass", name + ".css", "_" + name + ".scss", "_" + name + ".sass"]
            let direct = names.map { ProjectPath.child(parent, $0) }.filter(tree.hasFile)
            return direct + ["_index.scss", "index.scss", "_index.sass", "index.sass"].map { ProjectPath.child(base, $0) }.filter(tree.hasFile)
        }
        let path = Self.split(text).path
        guard let base = ProjectPath.join(folder, path) else { return .missing("プロジェクトの外を指しています") }
        if let found = Resolution.one(of: hits(base)) { return found }
        if !path.hasPrefix("."), let other = ProjectPath.join("", path), let found = Resolution.one(of: hits(other), limit: .probable, limitReason: "読み込み先のフォルダの設定で変わります") { return found }
        return .missing()
    }

    private func include(_ text: String, _ source: String) -> Resolution? {
        let ruby = source.hasSuffix(".rb"), folder = ProjectPath.parent(source)
        let path = ruby && !text.hasSuffix(".rb") ? text + ".rb" : text
        guard let full = ProjectPath.join(folder, path) else { return .missing("プロジェクトの外を指しています") }
        if tree.hasFile(full) { return .one(of: [full]) }
        guard !ruby else { return .missing() }
        let hits = (tree.named[ProjectPath.name(path)] ?? []).filter { $0 == path || $0.hasSuffix("/" + path) }.sorted()
        return .one(of: hits, limit: .probable, limitReason: "ヘッダーの検索パスで変わります") ?? .missing()
    }

    private func require(_ text: String, _ folder: String) -> Resolution? {
        let name = text.hasSuffix(".rb") ? text : text + ".rb"
        let hits = (tree.named[ProjectPath.name(name)] ?? []).filter { $0 == "lib/" + name || $0.hasSuffix("/lib/" + name) || $0 == name }.sorted()
        return .one(of: hits, limit: .probable, limitReason: "読み込みパスの設定で変わります") ?? .library(text.components(separatedBy: "/")[0])
    }

    private func loose(_ paths: [String], _ folder: String) -> Resolution? {
        let hits = paths.flatMap { path in [folder, ""].compactMap { ProjectPath.join($0, path) } }.filter(tree.hasFile)
        return .one(of: hits, limit: .probable, limitReason: "実行する場所で変わります") ?? .missing()
    }

    private func modules(_ base: String, _ parts: [String]) -> [String] {
        let path = parts.reduce(base, ProjectPath.child)
        guard !path.isEmpty else { return [] }
        var hits: [String] = []
        if let file = [path + ".py", path + ".pyi"].first(where: tree.files.contains) { hits.append(file) }
        if pythonFolders.contains(path) { hits.append(path) }
        return hits
    }

    func pythonRoots(_ source: String) -> (all: [String], own: String?) {
        let folder = ProjectPath.parent(source)
        var roots = ["", "src"], top: String? = folder
        while let current = top, tree.files.contains(ProjectPath.child(current, "__init__.py")) { top = current.isEmpty ? nil : ProjectPath.parent(current) }
        if let top { roots.insert(top, at: 0) }
        for ancestor in ProjectPath.ancestors(folder) where ["pyproject.toml", "setup.py", "setup.cfg"].contains(where: { tree.files.contains(ProjectPath.child(ancestor, $0)) }) {
            roots += [ancestor, ProjectPath.child(ancestor, "src")]
        }
        var seen = Set<String>()
        roots = roots.filter { seen.insert($0).inserted }
        return (roots, seen.contains(folder) ? nil : folder)
    }

    func python(_ text: String, _ source: String) -> Resolution? {
        let dots = text.prefix { $0 == "." }.count
        let parts = text.dropFirst(dots).components(separatedBy: ".").filter { !$0.isEmpty }
        if dots > 0 {
            var folder = ProjectPath.parent(source)
            for _ in 1..<dots {
                guard !folder.isEmpty else { return .missing("プロジェクトの外を指しています") }
                folder = ProjectPath.parent(folder)
            }
            if parts.isEmpty { return Resolution(confidence: .exact, target: folder, candidates: [folder]) }
            return .one(of: modules(folder, parts), reason: "同じ名前のモジュールとパッケージがあります") ?? .missing()
        }
        guard let first = parts.first else { return .missing() }
        let roots = pythonRoots(source)
        let hits = roots.all.flatMap { modules($0, parts) }
        if let found = Resolution.one(of: hits, limit: Self.standard.contains(first) ? .probable : .exact, limitReason: "標準ライブラリと同じ名前です") { return found }
        if let own = roots.own, let found = Resolution.one(of: modules(own, parts), limit: .probable, limitReason: "パッケージの中では実行方法で変わります") { return found }
        if !Self.standard.contains(first), roots.all.contains(where: { !modules($0, [first]).isEmpty }) { return .missing() }
        return .library(first)
    }

    private func pythonName(_ name: String, _ module: String, _ source: String) -> Resolution? {
        guard let parent = python(module, source), let folder = parent.target, !folder.hasSuffix(".py"), !folder.hasSuffix(".pyi") else { return nil }
        guard var found = Resolution.one(of: modules(folder, [name]), reason: "同じ名前のモジュールとパッケージがあります") else { return nil }
        let start = ProjectPath.child(folder, "__init__.py")
        if start != source, tree.files.contains(start), bound(start).contains(name) {
            found.confidence = .probable
            found.reason = "__init__.py に同じ名前があります"
        }
        if parent.confidence > found.confidence {
            found.confidence = parent.confidence
            found.reason = parent.reason
        }
        return found
    }

    private func go(_ text: String) -> Resolution? {
        for module in goModules where text == module.name || text.hasPrefix(module.name + "/") {
            guard let folder = ProjectPath.join(module.folder, String(text.dropFirst(module.name.count))), tree.hasFolder(folder) else { continue }
            return Resolution(confidence: .probable, target: folder, candidates: [folder], reason: "Go は図に出すだけです")
        }
        return .library(text.contains(".") ? text.components(separatedBy: "/").prefix(3).joined(separator: "/") : text.components(separatedBy: "/")[0])
    }

    private func rustModule(_ text: String, _ source: String) -> Resolution? {
        let folder = ProjectPath.parent(source), name = ProjectPath.name(source)
        let base = ["mod.rs", "lib.rs", "main.rs"].contains(name) ? folder : ProjectPath.stem(source)
        let hits = [text + ".rs", text + "/mod.rs"].map { ProjectPath.child(base, $0) }.filter(tree.hasFile)
        return .one(of: hits, limit: .probable, limitReason: "Rust は図に出すだけです") ?? .missing()
    }

    private func rustUse(_ text: String, _ source: String) -> Resolution? {
        var parts = text.components(separatedBy: "::").filter { !$0.isEmpty }
        guard let first = parts.first else { return nil }
        guard ["crate", "self", "super"].contains(first) else { return .library(first) }
        let folder = ProjectPath.parent(source), name = ProjectPath.name(source)
        var base = ["mod.rs", "lib.rs", "main.rs"].contains(name) ? folder : ProjectPath.stem(source)
        if first == "crate" {
            let crate = ProjectPath.ancestors(folder).first { tree.files.contains(ProjectPath.child($0, "Cargo.toml")) } ?? ""
            base = ProjectPath.child(crate, "src")
        }
        while parts.first == "super" { base = ProjectPath.parent(base); parts.removeFirst() }
        if first != "super" { parts.removeFirst() }
        while !parts.isEmpty {
            let path = parts.reduce(base, ProjectPath.child)
            if let hit = [path + ".rs", path + "/mod.rs"].first(where: tree.hasFile), hit != source {
                return Resolution(confidence: .probable, target: hit, candidates: [hit], reason: "Rust は図に出すだけです")
            }
            parts.removeLast()
        }
        return nil
    }

    private func jvm(_ text: String) -> Resolution? {
        var parts = text.components(separatedBy: ".")
        let whole = parts.last == "*"
        if whole { parts.removeLast() }
        while parts.count > 1 {
            let path = parts.joined(separator: "/")
            let hits = ["java", "kt"].flatMap { ext in (tree.named[parts.last! + "." + ext] ?? []).filter { $0 == path + "." + ext || $0.hasSuffix("/" + path + "." + ext) } }.sorted()
            if let found = Resolution.one(of: hits, limit: .probable, limitReason: "Java / Kotlin は図に出すだけです") { return found }
            guard parts.last?.first?.isUppercase == true || !whole else { break }
            guard parts.last?.first?.isUppercase == true || text.components(separatedBy: ".").count == parts.count else { break }
            parts.removeLast()
        }
        return .library(text.components(separatedBy: ".").prefix(2).joined(separator: "."))
    }
}
