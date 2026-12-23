import Foundation

enum ToolDependency {
    static func order(_ id: String, registry: ToolRegistry) throws -> [ToolSpec] {
        var result: [ToolSpec] = []
        var visiting: Set<String> = []
        func visit(_ id: String) throws {
            guard !result.contains(where: { $0.id == id }) else { return }
            guard let spec = registry.tool(id) else { throw ToolError("\(id) は一覧にありません") }
            guard visiting.insert(id).inserted else { throw ToolError("ツールの依存関係が循環しています（\(id)）") }
            try (spec.requires ?? []).forEach(visit)
            result.append(spec)
        }
        try visit(id)
        return result
    }

    static func dependents(of id: String, installed: [String: ToolRecord]) -> [String] {
        installed.values.filter { $0.requires.contains(id) }.map(\.id).sorted()
    }

    static func satisfies(_ version: String, minimum: String) -> Bool {
        version.compare(minimum, options: .numeric) != .orderedAscending
    }
}
