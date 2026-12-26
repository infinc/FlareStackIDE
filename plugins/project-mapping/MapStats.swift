import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

struct MapSymbol: Equatable {
    var name: String
    var kind: String
    var line: Int
}

struct MapFileInfo: Equatable {
    var lines = 0
    var symbols: [MapSymbol] = []
}

final class MapScanner {
    static let symbolLimit = 400_000
    private var cache: [String: (date: Date, size: Int, info: MapFileInfo)] = [:]

    func scan(_ root: URL, _ files: [String]) -> [String: MapFileInfo] {
        let known = cache, lock = NSLock(), step = 24
        var fresh: [String: (date: Date, size: Int, info: MapFileInfo)] = [:]
        DispatchQueue.concurrentPerform(iterations: (files.count + step - 1) / step) { part in
            var found: [(String, Date, Int, MapFileInfo)] = []
            for path in files[(part * step)..<min((part + 1) * step, files.count)] {
                autoreleasepool {
                    let url = root.appendingPathComponent(path)
                    guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]), let date = values.contentModificationDate, let size = values.fileSize else { return }
                    if let old = known[path], old.date == date, old.size == size { return found.append((path, date, size, old.info)) }
                    guard let text = ProjectSearch.read(url)?.text else { return }
                    found.append((path, date, size, Self.info(text, ProjectPath.ext(path))))
                }
            }
            lock.lock()
            for (path, date, size, info) in found { fresh[path] = (date, size, info) }
            lock.unlock()
        }
        cache = fresh
        return fresh.mapValues(\.info)
    }

    static func info(_ text: String, _ ext: String) -> MapFileInfo {
        let units = text.utf8
        guard !units.isEmpty else { return MapFileInfo() }
        let lines = units.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } + (units.last == 10 ? 0 : 1)
        let symbols = units.count > symbolLimit ? [] : SymbolIndex.scan(text, extension: ext).map { MapSymbol(name: $0.name, kind: $0.kind, line: $0.line) }
        return MapFileInfo(lines: lines, symbols: symbols)
    }
}

struct MapImpact: Equatable {
    enum Size: Equatable { case none, small, medium, large }
    var levels: [[String]] = []
    var total: Int { levels.reduce(0) { $0 + $1.count } }
    var share = 0.0

    init() {}

    init(_ path: String, _ users: [String: [String]], files: Set<String>) {
        var frontier = files.contains(path) ? [path] : files.filter { ProjectPath.within($0, path) }.sorted()
        var seen = Set(frontier)
        let others = files.count - seen.count
        while true {
            frontier = Set(frontier.flatMap { users[$0] ?? [] }).subtracting(seen).sorted()
            guard !frontier.isEmpty else { break }
            seen.formUnion(frontier)
            levels.append(frontier)
        }
        share = others > 0 ? Double(total) / Double(others) : 0
    }

    var size: Size { total == 0 ? .none : share >= 0.4 || total >= 100 ? .large : share >= 0.1 || total >= 20 ? .medium : .small }
}

enum MapTone: Int, CaseIterable { case folder, language, impact }

struct MapLegendItem: Equatable {
    var key: String
    var title: String
    var color: NSColor
    var count: Int
}

struct MapInk {
    static let palette = [0x7C8CF8, 0x2FB5A5, 0xEE7A6B, 0xD9A23B, 0xA974E6, 0x4AA3E0, 0xDD6A9E, 0x82A845, 0xC38457, 0x5FB6C9].map(rgb)
    static let quiet = rgb(0x8390A2)
    static let heat = [0x8390A2, 0x4AA3E0, 0x7C8CF8, 0xB56BD8, 0xE8618C].map(rgb)
    private static let names = ["js": "JavaScript", "mjs": "JavaScript", "cjs": "JavaScript", "jsx": "JavaScript", "ts": "TypeScript", "mts": "TypeScript", "cts": "TypeScript", "tsx": "TypeScript",
                                "swift": "Swift", "py": "Python", "rb": "Ruby", "go": "Go", "rs": "Rust", "java": "Java", "kt": "Kotlin", "kts": "Kotlin", "php": "PHP", "lua": "Lua", "sh": "Shell", "bash": "Shell", "zsh": "Shell",
                                "css": "CSS", "scss": "CSS", "sass": "CSS", "less": "CSS", "html": "HTML", "htm": "HTML", "md": "Markdown", "markdown": "Markdown", "json": "JSON", "jsonc": "JSON", "vue": "Vue", "svelte": "Svelte",
                                "c": "C / C++", "h": "C / C++", "cc": "C / C++", "cpp": "C / C++", "cxx": "C / C++", "hpp": "C / C++", "hh": "C / C++", "hxx": "C / C++", "m": "Objective-C", "mm": "Objective-C"]

    var tone = MapTone.folder
    private(set) var items: [MapLegendItem] = []
    private(set) var keys: [String: String] = [:]
    private var colors: [String: NSColor] = [:]

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    init() {}

    init(_ tone: MapTone, _ files: Set<String>, _ facts: MapFacts) {
        self.tone = tone
        switch tone {
        case .folder:
            let groups = Self.folders(files)
            for file in files { keys[file] = groups[ProjectPath.parent(file)] }
        case .language: for file in files { keys[file] = Self.language(file) }
        case .impact: for file in files { keys[file] = String(Self.heatLevel(facts.users[file]?.count ?? 0)) }
        }
        var counts: [String: Int] = [:]
        keys.values.forEach { counts[$0, default: 0] += 1 }
        if tone == .impact {
            for (k, title) in ["0", "1〜2", "3〜7", "8〜19", "20 以上"].enumerated() {
                colors[String(k)] = Self.heat[k]
                items.append(MapLegendItem(key: String(k), title: title, color: Self.heat[k], count: counts[String(k)] ?? 0))
            }
            return
        }
        let ranked = counts.keys.sorted { (counts[$1]!, $0) < (counts[$0]!, $1) }
        for (k, key) in ranked.prefix(Self.palette.count).sorted().enumerated() { colors[key] = Self.palette[k] }
        items = ranked.map { key in
            MapLegendItem(key: key, title: key.isEmpty ? (tone == .folder ? "/" : "その他") : key, color: colors[key] ?? Self.quiet, count: counts[key]!)
        }
    }

    static func language(_ path: String) -> String {
        let ext = ProjectPath.ext(path).lowercased()
        return names[ext] ?? ext.uppercased()
    }

    static func heatLevel(_ users: Int) -> Int { users == 0 ? 0 : users < 3 ? 1 : users < 8 ? 2 : users < 20 ? 3 : 4 }

    static func folders(_ files: Set<String>) -> [String: String] {
        var groups: [String: [String]] = [:], result: [String: String] = [:]
        for file in files { groups[ProjectPath.parent(file), default: []].append(file) }
        var buckets: [String: [String]] = ["": Array(groups.keys)], done = Set<String>()
        func size(_ key: String) -> Int { buckets[key]!.reduce(0) { $0 + groups[$1]!.count } }
        while let key = buckets.keys.filter({ !done.contains($0) }).max(by: { (size($0), $1) < (size($1), $0) }) {
            guard key.isEmpty || size(key) * 4 > files.count else { break }
            done.insert(key)
            let skip = key.isEmpty ? 0 : key.count + 1
            let parts = Dictionary(grouping: buckets[key]!) { folder in
                folder == key ? key : ProjectPath.child(key, String(folder.dropFirst(skip).prefix { $0 != "/" }))
            }
            guard key.isEmpty || buckets.count + parts.count - 1 <= palette.count + 2 else { continue }
            buckets[key] = nil
            for (name, members) in parts { buckets[name] = members }
        }
        for (key, members) in buckets { members.forEach { result[$0] = key } }
        return result
    }

    func color(_ file: String) -> NSColor { keys[file].flatMap { colors[$0] } ?? Self.quiet }

    func tones(_ folders: [String]) -> [String: NSColor] {
        guard tone == .folder else { return [:] }
        let wanted = Set(folders)
        var inside: [String: [String: Int]] = [:]
        for (file, key) in keys { for folder in ProjectPath.ancestors(ProjectPath.parent(file)) where wanted.contains(folder) { inside[folder, default: [:]][key, default: 0] += 1 } }
        return inside.compactMapValues { $0.max { ($0.value, $1.key) < ($1.value, $0.key) }.flatMap { colors[$0.key] } }
    }

    func colors(_ scene: MapScene) -> [NSColor] {
        let folders = Set(scene.nodes.filter { $0.kind == .folder }.map(\.id))
        var inside: [String: [String: Int]] = [:]
        if !folders.isEmpty {
            for (file, key) in keys {
                if let folder = ProjectPath.ancestors(ProjectPath.parent(file)).first(where: folders.contains) { inside[folder, default: [:]][key, default: 0] += 1 }
            }
        }
        return scene.nodes.map { node in
            switch node.kind {
            case .external: return Self.quiet
            case .file: return color(node.id)
            case .folder:
                let found = inside[node.id] ?? [:]
                let key = tone == .impact ? found.keys.max() : found.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
                return key.flatMap { colors[$0] } ?? Self.quiet
            }
        }
    }
}
