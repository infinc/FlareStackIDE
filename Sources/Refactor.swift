import Foundation

enum Refactor {
    private static let skipped: Set<String> = [".git", ".DS_Store", "node_modules", "build", ".build", ".idea", "venv", ".venv",
                                                "__pycache__", ".tox", ".mypy_cache", ".pytest_cache", "dist", "Pods", "DerivedData", "vendor", "target"]
    private static let importLine = try! NSRegularExpression(
        pattern: #"^\s*(import|from|#include|#import|@import|require|use|using|include)\b.*$|^.*\b(require|import)\s*\(.*$"#,
        options: [.anchorsMatchLines])
    private static let scriptExtensions: Set<String> = ["js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx", "vue", "svelte"]
    private static let bareImportExtensions: Set<String> = ["css", "scss", "sass", "less", "styl", "rb", "lua"]
    private static let importOpening = try! NSRegularExpression(pattern: #"\b(from|import|require|require\.resolve)\s*\(?\s*["'`]$"#)

    static func apply(in base: URL, from old: URL, to new: URL, isDirectory: Bool) -> Int {
        var changed = relocated(in: base, from: old, to: new, isDirectory: isDirectory)
        guard !isDirectory else { return changed.count }
        let oldName = old.lastPathComponent, newName = new.lastPathComponent
        let oldStem = old.deletingPathExtension().lastPathComponent
        let newStem = new.deletingPathExtension().lastPathComponent
        let e = NSRegularExpression.escapedPattern(for:)
        let root = canonical(base), oldDir = (canonical(old) as NSString).deletingLastPathComponent
        let python = old.pathExtension == "py" && new.pathExtension == "py" && oldStem != newStem

        var rules: [(NSRegularExpression, String)] = [], stemRules: [(NSRegularExpression, String)] = []
        if let regex = try? NSRegularExpression(pattern: #"(?<![\w.\-/])"# + e(oldName) + #"(?![\w\-])"#) {
            rules.append((regex, newName))
        }
        if oldStem != newStem, !oldStem.isEmpty,
           let regex = try? NSRegularExpression(pattern: #"(?<=["'])"# + e(oldStem) + #"(?=["'])"#) {
            stemRules.append((regex, newStem))
        }

        for file in textFiles(in: base) {
            let dir = (canonical(file) as NSString).deletingLastPathComponent
            let own = file.pathExtension.lowercased()
            let isPython = own == "py"
            guard isPython ? python : dir == oldDir && !scriptExtensions.contains(own) else { continue }
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let result = isPython
                ? rewritePython(text, from: oldStem, to: newStem, dir: dir, oldDir: oldDir, root: root)
                : rewriteImports(text, rules + (bareImportExtensions.contains(own) ? stemRules : []))
            guard result != text, save(result, to: file, previous: text) else { continue }
            changed.insert(file.standardizedFileURL)
        }
        return changed.count
    }

    static func rewritePython(_ text: String, from oldStem: String, to newStem: String, dir: String, oldDir: String, root: String) -> String {
        let e = NSRegularExpression.escapedPattern(for:)
        guard let fromLine = try? NSRegularExpression(pattern: #"^(\s*from\s+)([\w.]+)(\s+import\s+)(.*)$"#, options: [.anchorsMatchLines]),
              let importLine = try? NSRegularExpression(pattern: #"^(\s*import\s+)(.*)$"#, options: [.anchorsMatchLines]),
              let word = try? NSRegularExpression(pattern: #"(?<![\w.])"# + e(oldStem) + #"(?![\w.])"#) else { return text }
        let template = NSRegularExpression.escapedTemplate(for: newStem)
        let sibling = dir == oldDir
        func names(_ part: String) -> String {
            word.stringByReplacingMatches(in: part, range: NSRange(location: 0, length: (part as NSString).length), withTemplate: template)
        }
        func folder(_ module: String) -> String? {
            guard module.hasPrefix(".") else { return root + "/" + module.replacingOccurrences(of: ".", with: "/") }
            let dots = module.prefix { $0 == "." }.count
            var path = dir
            for _ in 1..<dots { path = (path as NSString).deletingLastPathComponent }
            let rest = module.dropFirst(dots)
            return rest.isEmpty ? path : path + "/" + rest.replacingOccurrences(of: ".", with: "/")
        }

        let ns = text as NSString
        var result = text
        for match in fromLine.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let head = ns.substring(with: match.range(at: 1)), module = ns.substring(with: match.range(at: 2))
            let glue = ns.substring(with: match.range(at: 3)), list = ns.substring(with: match.range(at: 4))
            var newModule = module, newList = list
            let target = folder(module)
            if target == oldDir {
                newList = names(list)
            } else if module.hasPrefix("."), target == oldDir + "/" + oldStem {
                newModule = String(module.dropLast(oldStem.count)) + newStem
            } else if sibling, module == oldStem {
                newModule = newStem
            }
            guard newModule != module || newList != list, let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: head + newModule + glue + newList)
        }
        guard sibling else { return result }
        let current = result as NSString
        for match in importLine.matches(in: result, range: NSRange(location: 0, length: current.length)).reversed() {
            let head = current.substring(with: match.range(at: 1)), list = current.substring(with: match.range(at: 2))
            let replaced = names(list)
            guard replaced != list, let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: head + replaced)
        }
        return result
    }

    @discardableResult
    private static func save(_ text: String, to file: URL, previous: String) -> Bool {
        guard let data = try? TextFile.write(text, to: file, format: TextFormat(), atomically: true) else { return false }
        LocalHistory.record(file, data: data, merge: false, previous: Data(previous.utf8))
        return true
    }

    private static let pathToken = try! NSRegularExpression(pattern: #"(?<=["'`(<])[^"'`()<>\s]+(?=["'`)>])"#)

    static func move(in base: URL, from old: URL, to new: URL, isDirectory: Bool) -> Int {
        relocated(in: base, from: old, to: new, isDirectory: isDirectory).count
    }

    private static func relocated(in base: URL, from old: URL, to new: URL, isDirectory: Bool) -> Set<URL> {
        let root = canonical(base), oldPath = canonical(old), newPath = canonical(new)
        let forward = { (path: String) in relocate(path, oldPath, newPath) }
        let back = { (path: String) in relocate(path, newPath, oldPath) }
        let oldBare = isDirectory ? nil : (oldPath as NSString).deletingPathExtension
        let newBare = (newPath as NSString).deletingPathExtension
        let exists = { (path: String) in FileManager.default.fileExists(atPath: path) }

        var changed: Set<URL> = []
        for file in textFiles(in: base) {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let here = canonical(file)
            let dir = (here as NSString).deletingLastPathComponent
            let oldDir = (back(here) as NSString).deletingLastPathComponent
            let selfMoved = back(here) != here
            let own = file.pathExtension
            let isScript = scriptExtensions.contains(own.lowercased())

            func target(_ token: String, from folder: String) -> String? {
                let path = normalize(folder + "/" + token)
                if path == oldPath || path.hasPrefix(oldPath + "/") { return forward(path) }
                let pathLike = token.hasPrefix(".") || token.contains("/")
                if path == oldBare, pathLike { return newBare }
                guard selfMoved, folder == oldDir, pathLike || token.contains(".") else { return nil }
                return exists(path) || (pathLike && exists(path + "." + own)) ? path : nil
            }

            func rewritten(_ token: String) -> String? {
                guard !token.contains("://"), !token.hasPrefix("/"), !token.hasPrefix("#"), !token.hasPrefix("@") else { return nil }
                let cut = token.firstIndex { $0 == "#" || $0 == "?" } ?? token.endIndex
                let path = String(token[..<cut]), rest = token[cut...]
                guard path.contains("/") || path.contains(".") else { return nil }
                if let found = target(path, from: oldDir) {
                    var result = relative(found, from: dir)
                    if path.hasPrefix("."), !result.hasPrefix(".") { result = "./" + result }
                    return result == path ? nil : result + rest
                }
                if !path.hasPrefix("."), let found = target(path, from: root), found.hasPrefix(root + "/") {
                    let result = String(found.dropFirst(root.count + 1))
                    return result == path ? nil : result + rest
                }
                return nil
            }

            let ns = text as NSString
            var result = text
            for match in pathToken.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
                guard let range = Range(match.range, in: text) else { continue }
                let token = String(text[range])
                if isScript, !token.hasPrefix("."), !token.contains("/") {
                    let from = max(0, match.range.location - 40)
                    let before = NSRange(location: from, length: match.range.location - from)
                    if importOpening.firstMatch(in: text, range: before) != nil { continue }
                }
                guard let value = rewritten(token),
                      let current = Range(match.range, in: result) else { continue }
                result.replaceSubrange(current, with: value)
            }
            if file.pathExtension == "py" { result = moveModules(result, root: root, oldPath: oldPath, newPath: newPath, isDirectory: isDirectory) }
            guard result != text, save(result, to: file, previous: text) else { continue }
            changed.insert(file.standardizedFileURL)
        }
        return changed
    }

    private static func moveModules(_ text: String, root: String, oldPath: String, newPath: String, isDirectory: Bool) -> String {
        func module(_ path: String) -> String? {
            guard path.hasPrefix(root + "/") else { return nil }
            let inner = String(path.dropFirst(root.count + 1))
            return (isDirectory ? inner : (inner as NSString).deletingPathExtension).replacingOccurrences(of: "/", with: ".")
        }
        guard isDirectory || oldPath.hasSuffix(".py"), let oldName = module(oldPath), let newName = module(newPath), oldName != newName else { return text }
        let e = NSRegularExpression.escapedPattern(for:)
        let split = { (name: String) -> (String, String) in
            let parts = name.components(separatedBy: ".")
            return (parts.dropLast().joined(separator: "."), parts.last ?? name)
        }
        let (oldParent, stem) = split(oldName), (newParent, _) = split(newName)
        var result = text
        func replace(_ pattern: String, _ value: String) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                    withTemplate: NSRegularExpression.escapedTemplate(for: value))
        }
        if oldName.contains(".") {
            replace(#"(?<![\w.])"# + e(oldName) + #"(?!\w)"#, newName)
        } else {
            replace(#"(?m)^from\s+"# + e(oldName) + #"(?=\s+import\b)"#, "from \(newName)")
            replace(#"(?m)^import\s+"# + e(oldName) + #"[ \t]*$"#, newParent.isEmpty ? "import \(newName)" : "from \(newParent) import \(stem)")
        }
        if !oldParent.isEmpty, !newParent.isEmpty, oldParent != newParent {
            replace(#"(?m)^from\s+"# + e(oldParent) + #"\s+import\s+"# + e(stem) + #"[ \t]*$"#, "from \(newParent) import \(stem)")
        }
        return result
    }

    private static func canonical(_ url: URL) -> String {
        url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
    }

    private static func relocate(_ path: String, _ from: String, _ to: String) -> String {
        if path == from { return to }
        return path.hasPrefix(from + "/") ? to + path.dropFirst(from.count) : path
    }

    private static func normalize(_ path: String) -> String {
        var parts: [String] = []
        for part in path.components(separatedBy: "/") where part != "." && !part.isEmpty {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    private static func relative(_ path: String, from folder: String) -> String {
        let to = path.components(separatedBy: "/"), from = folder.components(separatedBy: "/")
        var shared = 0
        while shared < min(to.count, from.count), to[shared] == from[shared] { shared += 1 }
        return (Array(repeating: "..", count: from.count - shared) + to[shared...]).joined(separator: "/")
    }

    private static func rewriteImports(_ text: String, _ rules: [(NSRegularExpression, String)]) -> String {
        var result = text
        for (regex, replacement) in rules {
            let template = NSRegularExpression.escapedTemplate(for: replacement)
            let ns = result as NSString
            var pieces: [String] = []
            var cursor = 0
            for match in importLine.matches(in: result, range: NSRange(location: 0, length: ns.length)) {
                pieces.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
                let line = ns.substring(with: match.range)
                pieces.append(regex.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: (line as NSString).length), withTemplate: template))
                cursor = match.range.location + match.range.length
            }
            pieces.append(ns.substring(from: cursor))
            result = pieces.joined()
        }
        return result
    }

    private static func textFiles(in base: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return [] }
        var files: [URL] = []
        for case let url as URL in walker {
            if skipped.contains(url.lastPathComponent) || FileManager.default.fileExists(atPath: url.appendingPathComponent("pyvenv.cfg").path) {
                walker.skipDescendants()
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) < 2_000_000,
                  let data = try? Data(contentsOf: url), !data.contains(0) else { continue }
            files.append(url)
        }
        return files
    }
}
