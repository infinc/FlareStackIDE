import Foundation

struct DependencyEdge: Equatable {
    var from: String
    var to: String
    var kind: DependencyKind
    var confidence: ResolutionConfidence
    var conditional = false
    var count = 1
}

struct DependencyIssue: Equatable {
    var text: String
    var reason: String
    var location: Int
}

struct DependencyGraph {
    var files: [String] = []
    var analyzed: Set<String> = []
    var edges: [DependencyEdge] = []
    var externals: [String: Set<String>] = [:]
    var issues: [String: [DependencyIssue]] = [:]
}

enum ProjectFiles {
    static let skipped: Set<String> = [".git", ".DS_Store", "node_modules", "build", ".build", ".idea", "venv", ".venv", "__pycache__", ".tox", ".mypy_cache",
                                       ".pytest_cache", "dist", "Pods", "DerivedData", "vendor", "target", "graphify-out", ".next", ".nuxt", ".svelte-kit", "coverage"]
    static let limit = 2_000_000

    static func canonical(_ url: URL) -> String {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        return (parent == "/" ? "" : parent) + "/" + url.lastPathComponent
    }

    static func root(_ url: URL) -> URL { URL(fileURLWithPath: url.resolvingSymlinksInPath().path, isDirectory: true) }

    static func list(_ root: URL) -> [(path: String, regular: Bool)] {
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return [] }
        var files: [(String, Bool)] = []
        var info = stat()
        while let path = walker.nextObject() as? String {
            let full = root.path + "/" + path
            guard lstat(full, &info) == 0 else { continue }
            let mode = info.st_mode & S_IFMT
            if skipped.contains(ProjectPath.name(path)) || (mode == S_IFDIR && access(full + "/pyvenv.cfg", F_OK) == 0) {
                if mode == S_IFDIR { walker.skipDescendants() }
                continue
            }
            if mode == S_IFREG { files.append((path, true)) } else if mode == S_IFLNK { files.append((path, false)) }
        }
        return files
    }

    static func skips(_ path: String) -> Bool { path.components(separatedBy: "/").contains(where: skipped.contains) }

    static func outside(_ root: URL) -> (String) -> Bool {
        var known: [String: Bool] = [:]
        return { path in
            guard skips(path) else { return false }
            if let value = known[path] { return value }
            let value = access(root.path + "/" + path, F_OK) == 0
            known[path] = value
            return value
        }
    }
}

final class DependencyProject {
    struct Stamp: Equatable {
        var size: Int64, modified: timespec, changed: timespec, inode: UInt64

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            size = info.st_size
            modified = info.st_mtimespec
            changed = info.st_ctimespec
            inode = info.st_ino
        }

        static func == (a: Stamp, b: Stamp) -> Bool {
            a.size == b.size && a.inode == b.inode && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
                && a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
        }
    }

    private struct Entry { var stamp: Stamp; var digest: String; var parsed: ParsedFile }
    struct Work: Equatable { var parsed = 0; var resolved = 0 }

    private static let settings: Set<String> = ["package.json", "go.mod", "go.work", "Cargo.toml", "pyproject.toml", "setup.py", "setup.cfg", "__init__.py"]
    let root: URL
    private var entries: [String: Entry] = [:]
    private var resolved: [String: [(raw: RawReference, result: Resolution)]] = [:]
    private var lastFiles: Set<String> = []
    private var configsRead: Set<String> = []
    private let lock = NSLock()
    private(set) var work = Work()

    init(_ root: URL) { self.root = ProjectFiles.root(root) }

    static func isSetting(_ path: String) -> Bool {
        let name = ProjectPath.name(path)
        return settings.contains(name) || ConfigParser.isScriptConfig(name)
    }

    func refresh() -> DependencyGraph {
        lock.lock()
        defer { lock.unlock() }
        work = Work()
        let listed = ProjectFiles.list(root)
        let files = Set(listed.map(\.path))
        let sources = listed.filter { $0.regular && DependencyParser.supports(ProjectPath.name($0.path)) || Self.isSetting($0.path) }.map(\.path)

        var stale: [(path: String, stamp: Stamp)] = []
        for path in sources {
            guard let stamp = Stamp(root.path + "/" + path) else { continue }
            if entries[path]?.stamp != stamp { stale.append((path, stamp)) }
        }
        var results = [Entry?](repeating: nil, count: stale.count)
        let known = stale.map { entries[$0.path] }
        results.withUnsafeMutableBufferPointer { buffer in
            let shared = SharedBuffer(buffer)
            DispatchQueue.concurrentPerform(iterations: stale.count) { k in
                autoreleasepool { shared.base[k] = self.load(stale[k].path, stale[k].stamp, known[k]) }
            }
        }
        var changed = Set<String>()
        for (k, item) in stale.enumerated() {
            if let result = results[k], result.digest != known[k]?.digest { changed.insert(item.path) }
            entries[item.path] = results[k]
        }
        work.parsed = changed.count
        let current = Set(sources)
        entries = entries.filter { current.contains($0.key) }

        let everything = files != lastFiles || changed.contains { Self.isSetting($0) || configsRead.contains($0) }
        if everything { resolved = [:] }
        lastFiles = files
        let resolver = DependencyResolver(tree: FileTree(files, outside: ProjectFiles.outside(root)), content: { [root] path in
            (try? Data(contentsOf: root.appendingPathComponent(path))).flatMap { TextFile.read($0)?.text }
        }, bound: { [entries] in entries[$0]?.parsed.bound ?? [] })
        for (path, entry) in entries where resolved[path] == nil || changed.contains(path) {
            resolved[path] = entry.parsed.references.compactMap { raw in resolver.resolve(raw, from: path).map { (raw, $0) } }
            work.resolved += 1
        }
        configsRead = everything ? resolver.configsRead : configsRead.union(resolver.configsRead)
        return graph(files, resolver.tree)
    }

    private func load(_ path: String, _ stamp: Stamp, _ old: Entry?) -> Entry? {
        guard stamp.size <= ProjectFiles.limit, let data = try? Data(contentsOf: root.appendingPathComponent(path)) else {
            var parsed = ParsedFile()
            parsed.failure = "大きすぎるため読み取っていません"
            return Entry(stamp: stamp, digest: "large-\(stamp.size)", parsed: parsed)
        }
        let digest = PluginTrust.sha256(data)
        if let old, old.digest == digest { return Entry(stamp: stamp, digest: digest, parsed: old.parsed) }
        guard let text = TextFile.read(data)?.text else {
            var parsed = ParsedFile()
            parsed.failure = "テキストとして読み取れません"
            return Entry(stamp: stamp, digest: digest, parsed: parsed)
        }
        return Entry(stamp: stamp, digest: digest, parsed: DependencyParser.parse(text, name: ProjectPath.name(path)))
    }

    private func graph(_ files: Set<String>, _ tree: FileTree) -> DependencyGraph {
        var graph = DependencyGraph(files: files.sorted())
        var index: [String: Int] = [:]
        func link(_ from: String, _ to: String, _ kind: DependencyKind, _ confidence: ResolutionConfidence, _ conditional: Bool) {
            guard from != to, files.contains(to) else { return }
            let key = from + "\n" + to + "\n" + kind.rawValue
            if let k = index[key] {
                graph.edges[k].count += 1
                graph.edges[k].confidence = min(graph.edges[k].confidence, confidence)
                graph.edges[k].conditional = graph.edges[k].conditional && conditional
            } else {
                index[key] = graph.edges.count
                graph.edges.append(DependencyEdge(from: from, to: to, kind: kind, confidence: confidence, conditional: conditional))
            }
        }
        for path in entries.keys.sorted() {
            guard let entry = entries[path], DependencyParser.supports(ProjectPath.name(path)) else { continue }
            if let failure = entry.parsed.failure {
                graph.issues[path, default: []].append(DependencyIssue(text: "", reason: failure, location: 0))
                continue
            }
            graph.analyzed.insert(path)
            for (raw, result) in resolved[path] ?? [] {
                if let name = result.external { graph.externals[name, default: []].insert(path); continue }
                guard let target = result.target, result.confidence != .unresolved else {
                    graph.issues[path, default: []].append(DependencyIssue(text: raw.text, reason: result.reason ?? "", location: raw.range.location))
                    continue
                }
                if files.contains(target) { link(path, target, Self.kind(raw.kind, target), result.confidence, raw.conditional); continue }
                if raw.form == .goImport {
                    for file in files where ProjectPath.parent(file) == target && file.hasSuffix(".go") && !file.hasSuffix("_test.go") { link(path, file, raw.kind, .probable, raw.conditional) }
                    continue
                }
                let start = ProjectPath.child(target, "__init__.py")
                if files.contains(start) { link(path, start, raw.kind, result.confidence, raw.conditional) }
            }
        }
        infer(link)
        return graph
    }

    static func kind(_ kind: DependencyKind, _ target: String) -> DependencyKind {
        guard kind == .module else { return kind }
        let ext = ProjectPath.ext(target).lowercased()
        if DependencyParser.styles.contains(ext) { return .style }
        return ["png", "jpg", "jpeg", "gif", "svg", "webp", "avif", "ico", "woff", "woff2", "ttf", "otf", "mp3", "mp4", "webm", "wav", "json", "txt", "wasm", "pdf"].contains(ext) ? .resource : .module
    }

    private func infer(_ link: (String, String, DependencyKind, ResolutionConfidence, Bool) -> Void) {
        for family in [["swift"], ["java", "kt", "kts"]] {
            let members = entries.filter { family.contains(ProjectPath.ext($0.key)) && $0.value.parsed.failure == nil }
            var owners: [String: [String]] = [:]
            for (path, entry) in members { for name in Set(entry.parsed.declared) { owners[name, default: []].append(path) } }
            for (path, entry) in members.sorted(by: { $0.key < $1.key }) {
                for name in entry.parsed.used {
                    guard let found = owners[name], found.count == 1, let owner = found.first, owner != path else { continue }
                    if family.count > 1, entries[owner]?.parsed.package != entry.parsed.package { continue }
                    link(path, owner, .symbol, .probable, false)
                }
            }
        }
    }
}

private struct SharedBuffer<T>: @unchecked Sendable {
    let base: UnsafeMutableBufferPointer<T>
    init(_ base: UnsafeMutableBufferPointer<T>) { self.base = base }
}
