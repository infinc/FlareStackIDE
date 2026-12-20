import Foundation

struct Project: Codable, Equatable {
    var name: String
    var path: String

    var url: URL { URL(fileURLWithPath: path) }
}

enum ProjectStore {
    private static let key = "projects"

    static var all: [Project] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let list = try? JSONDecoder().decode([Project].self, from: data) else { return [] }
            return list
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key)
        }
    }

    private static let pinKey = "ProjectsPinned"

    static var pinned: [String] {
        get { UserDefaults.standard.stringArray(forKey: pinKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: pinKey) }
    }

    static func isPinned(_ project: Project) -> Bool { pinned.contains(project.path) }

    static var ordered: [Project] {
        let pins = Set(pinned)
        let list = all
        return list.filter { pins.contains($0.path) } + list.filter { !pins.contains($0.path) }
    }

    static func togglePin(_ project: Project) {
        pinned = isPinned(project) ? pinned.filter { $0 != project.path } : pinned + [project.path]
    }

    static func move(_ project: Project, by offset: Int) {
        let pins = Set(pinned)
        let group = ordered.filter { pins.contains($0.path) == pins.contains(project.path) }
        guard let index = group.firstIndex(of: project), group.indices.contains(index + offset) else { return }
        var moved = group
        moved.swapAt(index, index + offset)
        let others = ordered.filter { pins.contains($0.path) != pins.contains(project.path) }
        all = pins.contains(project.path) ? moved + others : others + moved
    }

    static func touch(_ project: Project) {
        var list = all.filter { $0.path != project.path }
        list.insert(project, at: 0)
        all = list
    }

    static func remove(_ project: Project) {
        all = all.filter { $0.path != project.path }
        pinned = pinned.filter { $0 != project.path }
    }

    static func rename(_ project: Project, to name: String) {
        all = all.map { $0.path == project.path ? Project(name: name, path: $0.path) : $0 }
    }
}
