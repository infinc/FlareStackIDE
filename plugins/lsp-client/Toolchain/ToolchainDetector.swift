import Foundation

enum ToolDetector {
    static func external(_ candidates: [String], excluding root: URL, find: (String) -> String?) -> String? {
        let managed = root.resolvingSymlinksInPath().path + "/"
        for name in candidates {
            guard let path = find(name) else { continue }
            if !URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(managed) { return path }
        }
        return nil
    }
}
