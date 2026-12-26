import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

enum MapExport {
    static let edgeLimit = 500
    static let textLimit = 50_000
    static let listLimit = 50
    static let topLimit = 10

    static func fits(_ scene: MapScene, _ text: String) -> Bool { scene.links.count <= edgeLimit && text.utf16.count <= textLimit }

    static func mermaid(_ scene: MapScene) -> String {
        var lines = ["flowchart LR"]
        let groups = Dictionary(grouping: scene.nodes.indices) { scene.nodes[$0].group }
        for (k, group) in groups.keys.sorted().enumerated() {
            let indent = group.isEmpty ? "    " : "        "
            if !group.isEmpty { lines.append("    subgraph g\(k)[\"\(escape(group == "external:" ? L10n.translate("外部ライブラリ") : group))\"]") }
            for index in groups[group]! {
                let node = scene.nodes[index], title = escape(node.title)
                switch node.kind {
                case .file: lines.append("\(indent)n\(index)[\"\(title)\"]")
                case .folder: lines.append("\(indent)n\(index)[[\"\(title)/ (\(node.files))\"]]")
                case .external: lines.append("\(indent)n\(index)([\"\(title)\"])")
                }
            }
            if !group.isEmpty { lines.append("    end") }
        }
        for link in scene.links { lines.append("    n\(link.from) \(link.solid ? "-->" : "-.->") n\(link.to)") }
        let cyclic = scene.links.indices.filter { scene.links[$0].cyclic }
        if !cyclic.isEmpty { lines.append("    linkStyle \(cyclic.map(String.init).joined(separator: ",")) stroke:#e5484d,stroke-width:2px") }
        return lines.joined(separator: "\n") + "\n"
    }

    static func report(_ name: String, _ graph: DependencyGraph, _ facts: MapFacts, _ scene: MapScene, home: String = NSHomeDirectory()) -> String {
        let issues = graph.issues.keys.sorted().flatMap { path in graph.issues[path]!.map { (path, $0) } }
        var lines = ["# " + L10n.translate("\(flat(name)) の依存関係"), ""]
        for (title, count) in [("ファイル", MapScene.files(graph).count), ("依存", graph.edges.count), ("循環", facts.cycles.count), ("未使用の候補", facts.unused.count), ("未解決", issues.count)] {
            lines.append("- \(L10n.translate(title)): \(count)")
        }
        func section(_ title: String, _ note: String? = nil, _ items: [String], limit: Int = listLimit) {
            guard !items.isEmpty else { return }
            lines += ["", "## " + L10n.translate(title), ""]
            if let note { lines += [L10n.translate(note), ""] }
            lines += items.prefix(limit).map { "- " + $0 }
            if items.count > limit { lines.append("- " + L10n.translate("ほか \(items.count - limit) 件")) }
        }
        var users: [String: Set<String>] = [:]
        for edge in graph.edges { users[edge.to, default: []].insert(edge.from) }
        let top = users.sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.prefix(topLimit)
        section("多くのファイルから使われているファイル", nil, top.map { "\(code($0.key)): \($0.value.count)" })
        section("循環", nil, facts.cycles.map { $0.map(code).joined(separator: ", ") })
        section("未使用の候補", "参照が見つからないファイルです。消す前に確かめてください。", facts.unused.sorted().map(code))
        section("未解決", nil, issues.map { path, issue in
            let text = String(flat(home.count > 1 ? issue.text.replacingOccurrences(of: home, with: "~") : issue.text).prefix(120))
            return [code(path), text.isEmpty ? nil : code(text), issue.reason.isEmpty ? nil : L10n.translate(issue.reason)].compactMap { $0 }.joined(separator: " — ")
        })
        if !scene.nodes.isEmpty {
            let text = mermaid(scene)
            lines += ["", "## " + L10n.translate("表示中の図"), ""]
            lines += fits(scene, text) ? ["```mermaid", text + "```"] : [L10n.translate("図が大きいため、Mermaid は省きました。")]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func flat(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ") }

    private static func code(_ text: String) -> String {
        let text = flat(text)
        guard text.contains("`") else { return "`\(text)`" }
        let longest = text.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: longest + 1)
        return "\(fence) \(text) \(fence)"
    }

    private static func escape(_ text: String) -> String {
        [("#", "#35;"), ("&", "#amp;"), ("\"", "#quot;"), ("<", "#lt;"), (">", "#gt;"), ("`", "#96;"), ("*", "#42;"), ("__", "#95;#95;")]
            .reduce(flat(text)) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
