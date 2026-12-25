import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

struct MapFilter: Equatable {
    var kinds = Set(DependencyKind.allCases)
    var probable = true
    var externals = false

    func allows(_ edge: DependencyEdge) -> Bool { kinds.contains(edge.kind) && (probable || edge.confidence == .exact) }
}

struct MapQuery: Equatable {
    static let depth = 2
    static let folderLimit = 300
    var focus: String?
    var filter = MapFilter()
    var toggled: Set<String> = []
    var style = MapStyle.blocks
}

enum MapStyle: Int {
    case orbit, blocks
    var target: Int { self == .orbit ? 420 : 120 }
}

struct MapFacts {
    var cycles: [[String]] = []
    var cyclic: [String: Int] = [:]
    var unused: Set<String> = []
    var files: Set<String> = []
    var users: [String: [String]] = [:]
    var uses: [String: [String]] = [:]
    var externals: [String: [String]] = [:]

    init(_ graph: DependencyGraph) {
        files = MapScene.files(graph)
        var incoming: [String: Set<String>] = [:], outgoing: [String: Set<String>] = [:]
        for edge in graph.edges {
            incoming[edge.to, default: []].insert(edge.from)
            outgoing[edge.from, default: []].insert(edge.to)
        }
        users = incoming.mapValues { $0.sorted() }
        uses = outgoing.mapValues { $0.sorted() }
        for name in graph.externals.keys.sorted() { graph.externals[name]!.forEach { externals[$0, default: []].append(name) } }
        cycles = Self.cycles(graph)
        for (k, cycle) in cycles.enumerated() { cycle.forEach { cyclic[$0] = k } }
        unused = Self.unused(graph)
    }

    static func cycles(_ graph: DependencyGraph) -> [[String]] {
        var next: [String: [String]] = [:]
        for edge in graph.edges where edge.kind == .module || edge.kind == .style { next[edge.from, default: []].append(edge.to) }
        var index: [String: Int] = [:], low: [String: Int] = [:], stack: [String] = [], open = Set<String>(), result: [[String]] = []
        for start in next.keys.sorted() where index[start] == nil {
            var work = [(node: start, child: 0)]
            while let top = work.last {
                let node = top.node
                if top.child == 0 {
                    index[node] = index.count
                    low[node] = index[node]
                    stack.append(node)
                    open.insert(node)
                }
                let children = next[node] ?? []
                if top.child < children.count {
                    work[work.count - 1].child += 1
                    let child = children[top.child]
                    if index[child] == nil { work.append((child, 0)) } else if open.contains(child) { low[node] = min(low[node]!, index[child]!) }
                    continue
                }
                work.removeLast()
                if let parent = work.last?.node { low[parent] = min(low[parent]!, low[node]!) }
                guard low[node] == index[node] else { continue }
                var group: [String] = []
                while let last = stack.popLast() {
                    open.remove(last)
                    group.append(last)
                    if last == node { break }
                }
                if group.count > 1 { result.append(group.sorted()) }
            }
        }
        return result.sorted { $0[0] < $1[0] }
    }

    private static let entries: Set<String> = ["index", "main", "app", "server", "client", "cli", "setup", "conftest", "__init__", "__main__", "manage", "wsgi", "asgi", "gulpfile", "gruntfile", "worker", "sw"]

    static func isEntry(_ path: String) -> Bool {
        let name = ProjectPath.name(path).lowercased(), stem = ProjectPath.stem(name)
        if entries.contains(stem) || name.hasSuffix(".d.ts") || stem.hasPrefix("test_") || stem.hasSuffix("_test") || stem.hasPrefix(".") { return true }
        if [".config", ".test", ".spec", ".stories", "rc"].contains(where: stem.hasSuffix) { return true }
        return path.lowercased().components(separatedBy: "/").dropLast().contains { ["test", "tests", "__tests__", "spec", "bin", "scripts", "pages", "routes", "migrations"].contains($0) }
    }

    static func unused(_ graph: DependencyGraph) -> Set<String> {
        let judged: Set<String> = ["js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx", "vue", "svelte", "py", "css", "scss", "sass", "less", "h", "hpp", "hh", "hxx", "rb"]
        let used = Set(graph.edges.map(\.to))
        let unsure = graph.issues.values.joined().map { $0.text.lowercased() }.filter { !$0.isEmpty }
        return Set(graph.analyzed.filter { path in
            guard judged.contains(ProjectPath.ext(path).lowercased()), !used.contains(path), !isEntry(path), !DependencyParser.isConfig(ProjectPath.name(path)) else { return false }
            let stem = ProjectPath.name(ProjectPath.stem(path)).lowercased(), folder = ProjectPath.name(ProjectPath.parent(path)).lowercased()
            return !unsure.contains { $0.contains(stem) || (!folder.isEmpty && $0.contains(folder + "/")) }
        })
    }
}

struct MapNode: Equatable {
    enum Kind: Equatable { case file, folder, external }
    var id: String
    var kind: Kind
    var title: String
    var group: String
    var files = 1
    var level = 0
    var weight = 0
}

struct MapLink: Equatable {
    var from: Int
    var to: Int
    var kind: DependencyKind
    var solid: Bool
    var count: Int
    var cyclic: Bool
}

struct MapScene: Equatable {
    var nodes: [MapNode] = []
    var links: [MapLink] = []
    var layered = false

    static func files(_ graph: DependencyGraph) -> Set<String> {
        graph.analyzed.union(graph.edges.map(\.to)).union(graph.issues.keys)
    }

    static func near(_ focus: String, _ edges: [DependencyEdge], depth: Int) -> [String: Int] {
        var levels = [focus: 0]
        for forward in [true, false] {
            var next: [String: [String]] = [:]
            for edge in edges { next[forward ? edge.from : edge.to, default: []].append(forward ? edge.to : edge.from) }
            var frontier = [focus]
            for step in 1...max(depth, 1) {
                frontier = Set(frontier.flatMap { next[$0] ?? [] }).filter { levels[$0] == nil }.sorted()
                frontier.forEach { levels[$0] = forward ? step : -step }
            }
        }
        return levels
    }

    static func openFolders(_ files: Set<String>, target: Int = 120) -> Set<String> {
        var children: [String: Set<String>] = [:], inside: Set<String> = []
        for file in files {
            for (child, folder) in zip([file] + ProjectPath.ancestors(ProjectPath.parent(file)), ProjectPath.ancestors(ProjectPath.parent(file))) {
                children[folder, default: []].insert(child)
                inside.insert(folder)
            }
        }
        guard files.count > MapQuery.folderLimit else { return inside }
        var open: Set<String> = [""], total = children[""]?.count ?? 0
        var closed = (children[""] ?? []).filter { inside.contains($0) }
        while let folder = closed.min(by: { (children[$0]!.count, $0) < (children[$1]!.count, $1) }) {
            guard total + children[folder]!.count - 1 <= target else { break }
            total += children[folder]!.count - 1
            open.insert(folder)
            closed.remove(folder)
            closed.formUnion(children[folder]!.filter { inside.contains($0) })
        }
        return open
    }

    init() {}

    init(_ graph: DependencyGraph, _ facts: MapFacts, _ query: MapQuery) {
        let edges = graph.edges.filter(query.filter.allows)
        var shown: [String: String] = [:], levels: [String: Int] = [:]
        if let focus = query.focus {
            layered = true
            levels = Self.near(focus, edges, depth: MapQuery.depth)
            levels.keys.forEach { shown[$0] = $0 }
        } else {
            let files = Self.files(graph), open = Self.openFolders(files, target: query.style.target).symmetricDifference(query.toggled)
            for file in files {
                let chain = ProjectPath.ancestors(ProjectPath.parent(file)).reversed()
                shown[file] = chain.first { !$0.isEmpty && !open.contains($0) } ?? file
            }
        }
        var counts: [String: Int] = [:]
        shown.values.forEach { counts[$0, default: 0] += 1 }
        var index: [String: Int] = [:]
        for id in counts.keys.sorted() {
            index[id] = nodes.count
            let folder = shown[id] == nil
            nodes.append(MapNode(id: id, kind: folder ? .folder : .file, title: ProjectPath.name(id), group: ProjectPath.parent(id), files: counts[id]!, level: levels[id] ?? 0, weight: folder ? counts[id]! : facts.users[id]?.count ?? 0))
        }
        struct Key: Hashable { var from: Int, to: Int, kind: DependencyKind?, solid: Bool? }
        var merged: [Key: Int] = [:]
        for edge in edges {
            guard let a = shown[edge.from].flatMap({ index[$0] }), let b = shown[edge.to].flatMap({ index[$0] }), a != b else { continue }
            let plain = nodes[a].kind == .file && nodes[b].kind == .file, solid = edge.confidence == .exact
            let key = Key(from: a, to: b, kind: plain ? edge.kind : nil, solid: plain ? solid : nil)
            let cyclic = facts.cyclic[edge.from] != nil && facts.cyclic[edge.from] == facts.cyclic[edge.to] && (edge.kind == .module || edge.kind == .style)
            if let k = merged[key] {
                links[k].count += edge.count
                links[k].solid = links[k].solid || solid
                links[k].cyclic = links[k].cyclic || cyclic
            } else {
                merged[key] = links.count
                links.append(MapLink(from: a, to: b, kind: edge.kind, solid: solid, count: edge.count, cyclic: cyclic))
            }
        }
        guard query.filter.externals else { return }
        for name in graph.externals.keys.sorted() {
            var users: [Int: Int] = [:]
            for file in graph.externals[name]! { if let k = shown[file].flatMap({ index[$0] }) { users[k, default: 0] += 1 } }
            guard !users.isEmpty else { continue }
            let node = nodes.count
            nodes.append(MapNode(id: "external:" + name, kind: .external, title: name, group: "external:", level: MapQuery.depth + 1))
            for user in users.keys.sorted() { links.append(MapLink(from: user, to: node, kind: .module, solid: true, count: users[user]!, cyclic: false)) }
        }
    }
}
