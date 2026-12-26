import Foundation

struct Snippet: Codable {
    var id = UUID().uuidString
    var trigger = ""
    var languages: [String] = []
    var body = ""

    private enum CodingKeys: String, CodingKey { case id, trigger, languages, body }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        trigger = try values.decode(String.self, forKey: .trigger)
        languages = try values.decodeIfPresent([String].self, forKey: .languages) ?? []
        body = try values.decode(String.self, forKey: .body)
    }
}

enum ProjectSnippets {
    static let relativePath = ".flarestack/snippets.json"

    static func load(root: URL) -> [Snippet] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(relativePath)) else { return [] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [Snippet] {
        (try? JSONDecoder().decode([Snippet].self, from: data)) ?? []
    }
}

enum SnippetMerge {
    static func merge(user: [Snippet], project: [Snippet], builtin: [Snippet], ext: String) -> [Snippet] {
        func usable(_ list: [Snippet]) -> [Snippet] {
            list.filter { !$0.trigger.isEmpty && !$0.body.isEmpty && ($0.languages.isEmpty || $0.languages.contains(ext)) }
        }
        var result: [Snippet] = []
        var triggers = Set<String>()
        for list in [usable(user), usable(project), usable(builtin)] {
            let taken = triggers
            result += list.filter { !taken.contains($0.trigger) }
            triggers.formUnion(list.map(\.trigger))
        }
        return result
    }
}
