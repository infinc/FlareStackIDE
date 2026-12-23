import Foundation

struct TextEdit: Equatable {
    var range: NSRange
    var text: String

    static func apply(_ edits: [TextEdit], to text: String) -> String {
        let result = NSMutableString(string: text)
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) { result.replaceCharacters(in: edit.range, with: edit.text) }
        return result as String
    }
}

struct RefactorPlan {
    struct File {
        var path: String
        var original: Data
        var text: String
        var format: TextFormat
        var edits: [TextEdit]
        var modified: Date?
    }

    struct Review {
        var path: String
        var line: Int
        var snippet: String
        var reason: String
        var choice: Choice?
    }

    struct Choice {
        var title: String
        var edits: [TextEdit]
    }

    let root: URL
    var moves: [RefactorTransaction.Move]
    var files: [String: File] = [:]
    var reviews: [Review] = []

    var edited: [String] { files.filter { !$0.value.edits.isEmpty }.keys.sorted() }

    func moved(_ path: String) -> String { RefactorTransaction.relocate(path, moves) }

    mutating func accept(_ index: Int) {
        guard reviews.indices.contains(index), let choice = reviews[index].choice, var file = files[reviews[index].path] else { return }
        for edit in choice.edits where !file.edits.contains(where: { NSIntersectionRange($0.range, edit.range).length > 0 }) { file.edits.append(edit) }
        files[file.path] = file
    }

    func replacements() -> [ProjectSearch.Replacement] {
        edited.compactMap { path in
            files[path].map { ProjectSearch.Replacement(url: root.appendingPathComponent(path), original: $0.original, text: TextEdit.apply($0.edits, to: $0.text), format: $0.format, count: $0.edits.count) }
        }
    }

    func transaction(title: String, moving: Bool = true) throws -> RefactorTransaction {
        let absolute = { (path: String) in root.path + "/" + path }
        let writes = try edited.compactMap { files[$0] }.map { file in
            RefactorTransaction.Write(path: absolute(moved(file.path)), original: file.original,
                                      data: try TextFile.encode(TextEdit.apply(file.edits, to: file.text), format: file.format), modified: file.modified)
        }
        return RefactorTransaction(title: title, moves: moving ? moves.map { .init(from: absolute($0.from), to: absolute($0.to)) } : [], writes: writes)
    }
}

enum Refactor {
    @discardableResult
    static func apply(in base: URL, from old: URL, to new: URL, isDirectory: Bool) -> Int {
        let plan = plan(in: base, moves: [(old, new)], moved: true)
        guard !plan.edited.isEmpty, let transaction = try? plan.transaction(title: "", moving: false) else { return 0 }
        do { try transaction.run() } catch { return 0 }
        transaction.discard()
        return plan.edited.count
    }

    @discardableResult
    static func move(in base: URL, from old: URL, to new: URL, isDirectory: Bool) -> Int { apply(in: base, from: old, to: new, isDirectory: isDirectory) }

    static func relative(_ url: URL, to root: URL) -> String? {
        let path = ProjectFiles.canonical(url)
        return path.hasPrefix(root.path + "/") ? String(path.dropFirst(root.path.count + 1)) : nil
    }

    static func plan(in base: URL, moves: [(from: URL, to: URL)], moved: Bool = false) -> RefactorPlan {
        let root = ProjectFiles.root(base)
        let list = moves.compactMap { move -> RefactorTransaction.Move? in
            guard let from = relative(move.from, to: root), let to = relative(move.to, to: root), from != to else { return nil }
            return .init(from: from, to: to)
        }
        guard !list.isEmpty else { return RefactorPlan(root: root, moves: []) }
        return RefactorPlanner(root: root, moves: list, moved: moved).build()
    }
}

final class RefactorPlanner {
    private struct Source { var file: RefactorPlan.File; var parsed: ParsedFile; var known: Bool }

    private let moves: [RefactorTransaction.Move]
    private let back: [RefactorTransaction.Move]
    private var plan: RefactorPlan
    private var sources: [String: Source] = [:]
    private let before: DependencyResolver
    private let after: DependencyResolver
    private let names: [String]
    private static let binary: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "avif", "ico", "icns", "pdf", "zip", "gz", "tar", "dmg", "dylib", "so", "a", "o", "exe", "ttf", "otf", "ttc",
                                              "woff", "woff2", "mp3", "mp4", "mov", "wav", "m4a", "sqlite", "db", "jar", "class", "pyc", "wasm", "lock", "log", "sig", "svg", "csv", "tsv"]

    init(root: URL, moves: [RefactorTransaction.Move], moved: Bool) {
        self.moves = moves
        let back = moves.reversed().map { RefactorTransaction.Move(from: $0.to, to: $0.from) }
        self.back = back
        plan = RefactorPlan(root: root, moves: moves)
        names = moves.flatMap { [ProjectPath.name($0.from), ProjectPath.name(ProjectPath.stem($0.from))] }
        let forward = { (path: String) in RefactorTransaction.relocate(path, moves) }
        let reverse = { (path: String) in RefactorTransaction.relocate(path, back) }
        let listed = ProjectFiles.list(root).map { (path: moved ? reverse($0.path) : $0.path, regular: $0.regular) }

        let candidates = listed.filter { $0.regular && !Self.binary.contains(ProjectPath.ext($0.path).lowercased()) }.map(\.path)
        var loaded = [Source?](repeating: nil, count: candidates.count)
        loaded.withUnsafeMutableBufferPointer { buffer in
            let shared = LoadBuffer(buffer)
            DispatchQueue.concurrentPerform(iterations: candidates.count) { k in
                autoreleasepool { shared.base[k] = Self.load(candidates[k], root.appendingPathComponent(moved ? forward(candidates[k]) : candidates[k])) }
            }
        }
        for (k, path) in candidates.enumerated() { sources[path] = loaded[k] }

        let disk = ProjectFiles.outside(root)
        let old = Set(listed.map(\.path))
        let state = Box()
        state.sources = sources
        before = DependencyResolver(tree: FileTree(old, outside: { disk(moved ? forward($0) : $0) }),
                                    content: { state.sources[$0]?.file.text }, bound: { state.sources[$0]?.parsed.bound ?? [] })
        after = DependencyResolver(tree: FileTree(Set(old.map(forward)), outside: { path in
            guard !moves.contains(where: { ProjectPath.within(path, $0.from) && !ProjectPath.within(path, $0.to) }) else { return false }
            return disk(moved ? path : reverse(path))
        }), content: { path in state.sources[reverse(path)].map { TextEdit.apply($0.file.edits, to: $0.file.text) } }, bound: { state.sources[reverse($0)]?.parsed.bound ?? [] })
        self.state = state
    }

    private final class Box { var sources: [String: Source] = [:] }
    private let state: Box

    private static func load(_ path: String, _ url: URL) -> Source? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), (values.fileSize ?? 0) <= ProjectFiles.limit,
              let data = try? Data(contentsOf: url), !TextFile.isBinary(data), let read = TextFile.read(data) else { return nil }
        let name = ProjectPath.name(path), known = DependencyParser.supports(name)
        return Source(file: .init(path: path, original: data, text: read.text, format: read.format, edits: [], modified: values.contentModificationDate),
                      parsed: known ? DependencyParser.parse(read.text, name: name) : ParsedFile(), known: known)
    }

    private func forward(_ path: String) -> String { RefactorTransaction.relocate(path, moves) }
    private func affected(_ path: String) -> Bool { moves.contains { ProjectPath.within(path, $0.from) } }

    func build() -> RefactorPlan {
        let order = sources.keys.sorted { (ConfigParser.isScriptConfig(ProjectPath.name($0)) ? 0 : 1, $0) < (ConfigParser.isScriptConfig(ProjectPath.name($1)) ? 0 : 1, $1) }
        for path in order { process(path) }
        plan.reviews.sort { ($0.path, $0.line) < ($1.path, $1.line) }
        return plan
    }

    private func review(_ path: String, _ range: NSRange, _ reason: String, choice: RefactorPlan.Choice? = nil) {
        guard let text = sources[path]?.file.text as NSString? else { return }
        let line = text.lineRange(for: NSRange(location: min(range.location, text.length), length: 0))
        let number = text.substring(to: line.location).utf16.reduce(1) { $0 + ($1 == Unit.newline ? 1 : 0) }
        let snippet = text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plan.reviews.contains(where: { $0.path == path && $0.line == number && $0.reason == reason }) else { return }
        plan.reviews.append(.init(path: path, line: number, snippet: String(snippet.prefix(200)), reason: reason, choice: choice))
    }

    private enum Outcome { case ignore, keep(String), edit(String), review(String) }

    private func outcome(_ raw: RawReference, _ changed: RawReference? = nil, _ path: String) -> Outcome {
        let place = forward(path)
        guard let old = before.resolve(raw, from: path) else { return .ignore }
        let new = after.resolve(changed ?? raw, from: place)
        if let name = old.external {
            guard new?.target != nil else { return .ignore }
            return .review("新しい名前が外部の「\(name)」と重なります")
        }
        switch old.confidence {
        case .exact:
            let target = forward(old.target ?? "")
            return new?.confidence == .exact && new?.target == target ? .keep(target) : .edit(target)
        case .probable:
            guard old.candidates.contains(where: affected) || path != place else { return .ignore }
            if new?.target == old.target.map(forward), new?.confidence == .probable { return .ignore }
            return .review(old.reason ?? "参照先を1つに決められません")
        case .unresolved:
            let folder = ProjectPath.parent(path)
            guard raw.problem != nil else { return .ignore }
            if raw.text.hasPrefix("."), path != place { return .review(old.reason ?? "") }
            guard !raw.text.isEmpty else { return .ignore }
            let slash = raw.text.lastIndex(of: "/").map { String(raw.text[..<$0]) } ?? raw.text
            for base in [folder, ""] {
                guard let hint = ProjectPath.join(base, slash), !hint.isEmpty else { continue }
                if moves.contains(where: { ProjectPath.within($0.from, hint) }) || affected(hint) { return .review(old.reason ?? "") }
            }
            return .ignore
        }
    }

    private func process(_ path: String) {
        guard let source = sources[path] else { return }
        if source.parsed.failure != nil {
            if names.contains(where: { $0.count > 2 && source.file.text.contains($0) }) || (affected(path) && forward(path) != path && source.file.text.contains("./")) {
                review(path, NSRange(location: 0, length: 0), "読み取れないため確認できません（\(source.parsed.failure!)）")
            }
            return
        }
        let kept = plan.reviews.count
        let ext = ProjectPath.ext(path).lowercased()
        var result = ext == "py" || ext == "pyi" ? python(path, source) : general(path, source)
        if !result.edits.isEmpty, !verified(path, source, result.edits, result.expected) {
            plan.reviews.removeSubrange(kept...)
            for edit in result.edits { review(path, edit.range, "書き換えた後の参照先を確かめられません") }
            result.edits = []
        }
        sources[path]?.file.edits = result.edits
        state.sources[path]?.file.edits = result.edits
        plan.files[path] = sources[path]?.file
        mentions(path, source)
    }

    private func verified(_ path: String, _ source: Source, _ edits: [TextEdit], _ expected: [String]) -> Bool {
        let parsed = DependencyParser.parse(TextEdit.apply(edits, to: source.file.text), name: ProjectPath.name(forward(path)))
        guard parsed.failure == nil else { return false }
        var found: [String: Int] = [:]
        for raw in parsed.references {
            guard let result = after.resolve(raw, from: forward(path)), result.confidence == .exact, let target = result.target else { continue }
            found[target, default: 0] += 1
        }
        for target in expected {
            guard let count = found[target], count > 0 else { return false }
            found[target] = count - 1
        }
        return true
    }

    private func general(_ path: String, _ source: Source) -> (edits: [TextEdit], expected: [String]) {
        var edits: [TextEdit] = [], expected: [String] = []
        for raw in source.parsed.references {
            switch outcome(raw, nil, path) {
            case .ignore: continue
            case let .keep(target): expected.append(target)
            case let .review(reason): review(path, raw.range, reason)
            case let .edit(target):
                let old = before.resolve(raw, from: path)?.target ?? ""
                let spec = candidates(raw, path, old, target).first { text in
                    var next = raw
                    next.text = text
                    let found = after.resolve(next, from: forward(path))
                    return found?.confidence == .exact && found?.target == target
                }
                guard let spec, spec != raw.text else { review(path, raw.range, "新しい場所を1つに決められません"); continue }
                edits.append(TextEdit(range: raw.range, text: spec))
                expected.append(target)
            }
        }
        return (edits, expected)
    }

    private func candidates(_ raw: RawReference, _ path: String, _ old: String, _ target: String) -> [String] {
        let folder = ProjectPath.parent(forward(path))
        let (spec, rest) = DependencyResolver.split(raw.text)
        func dotted(_ value: String, _ force: Bool) -> String { force && !value.hasPrefix(".") ? "./" + value : value }
        switch raw.form {
        case .script:
            let forms = scriptForms(spec, old, target)
            let relative = forms.map { dotted(ProjectPath.relative($0, from: folder), true) + rest }
            guard !spec.hasPrefix(".") else { return relative }
            let config = after.scriptConfig(folder)
            let used = DependencyResolver.match(spec, before.scriptConfig(ProjectPath.parent(path))?.paths ?? [])?.pattern
            let paths = (config?.paths ?? []).sorted { a, _ in a.pattern == used }
            var aliased: [String] = []
            for form in forms {
                for item in paths {
                    for place in item.targets {
                        guard let star = place.firstIndex(of: "*") else { if place == form { aliased.append(item.pattern + rest) }; continue }
                        let head = String(place[..<star]), tail = String(place[place.index(after: star)...])
                        guard form.hasPrefix(head), form.hasSuffix(tail), form.count >= head.count + tail.count else { continue }
                        aliased.append(item.pattern.replacingOccurrences(of: "*", with: form.dropFirst(head.count).dropLast(tail.count)) + rest)
                    }
                }
                if let base = config?.base, ProjectPath.within(form, base) { aliased.append(ProjectPath.relative(form, from: base) + rest) }
            }
            return aliased + relative
        case .url, .config:
            var value = dotted(ProjectPath.relative(target, from: folder), spec.hasPrefix("./"))
            if spec.hasSuffix("/"), !value.hasSuffix("/") { value += "/" }
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "()'")
            allowed.formUnion(CharacterSet(charactersIn: Unicode.Scalar(0x80)!...Unicode.Scalar(0x10FFFF)!))
            let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            if case .config = raw.form {
                return (ProjectPath.ext(spec).isEmpty && !ProjectPath.ext(old).isEmpty ? [ProjectPath.stem(value)] : []) + [value]
            }
            return (spec.contains("%") || value.contains(" ") ? [encoded, value] : [value, encoded]).map { $0 + rest }
        case .sass:
            var forms = [target]
            let bare = !["scss", "sass", "css", "less"].contains(ProjectPath.ext(spec))
            if bare { forms.insert(ProjectPath.stem(target), at: 0) }
            if !ProjectPath.name(spec).hasPrefix("_") {
                forms = forms.filter { ProjectPath.name($0).hasPrefix("_") }.map { ProjectPath.child(ProjectPath.parent($0), String(ProjectPath.name($0).dropFirst())) } + forms
            }
            if bare, ["_index", "index"].contains(ProjectPath.name(ProjectPath.stem(target))), !["_index", "index"].contains(ProjectPath.name(spec)) { forms.insert(ProjectPath.parent(target), at: 0) }
            return forms.map { dotted(ProjectPath.relative($0, from: folder), spec.hasPrefix("./")) + rest }
        case .include:
            var value = dotted(ProjectPath.relative(target, from: folder), spec.hasPrefix("./"))
            if path.hasSuffix(".rb"), !raw.text.hasSuffix(".rb"), value.hasSuffix(".rb") { value.removeLast(3) }
            return [value]
        default: return []
        }
    }

    private func scriptForms(_ spec: String, _ old: String, _ target: String) -> [String] {
        let known = ["js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts", "json", "vue", "svelte"]
        let stem = target.hasSuffix(".d.ts") ? String(target.dropLast(5)) : ProjectPath.stem(target)
        let ext = ProjectPath.ext(spec), oldExt = ProjectPath.ext(old)
        var forms: [String] = []
        if known.contains(ext), ext != oldExt {
            let swapped = ["ts": ["js"], "tsx": ["js", "jsx"], "mts": ["mjs"], "cts": ["cjs"]][ProjectPath.ext(target)] ?? []
            forms += swapped.sorted { a, _ in a == ext }.map { stem + "." + $0 }
        } else if ext != oldExt {
            if ProjectPath.name(stem) == "index", ProjectPath.name(spec) != "index" { forms.append(ProjectPath.parent(target)) }
            forms.append(stem)
        }
        return forms + [target]
    }

    private func mentions(_ path: String, _ source: Source) {
        let folder = ProjectPath.parent(path), place = ProjectPath.parent(forward(path))
        let list = source.known ? source.parsed.mentions : Mentions.scan(Array(source.file.text.utf16))
        let modules = moves.filter { $0.from.hasSuffix(".py") || before.tree.hasFolder($0.from) }.flatMap { move -> [String] in
            let name = (move.from.hasSuffix(".py") ? String(move.from.dropLast(3)) : move.from).replacingOccurrences(of: "/", with: ".")
            return name.hasPrefix("src.") ? [name, String(name.dropFirst(4))] : [name]
        }
        for raw in list {
            var text = DependencyResolver.split(raw.text).path
            if let colon = text.lastIndex(of: ":"), text[text.index(after: colon)...].allSatisfy(\.isNumber) { text = String(text[..<colon]) }
            guard !text.isEmpty, !text.hasPrefix("/"), !text.hasPrefix("@") else { continue }
            let hits = [folder, ""].compactMap { ProjectPath.join($0, text) }.filter { !$0.isEmpty && (before.tree.files.contains($0) || before.tree.hasFolder($0)) }
            if hits.contains(where: { affected($0) && forward($0) != $0 }) {
                review(path, raw.range, source.known ? "普通の文字列の中にあるパスです" : "対応していない形式のファイルにあるパスです")
            } else if folder != place, text.hasPrefix("."), let own = ProjectPath.join(folder, text), before.tree.files.contains(own) || before.tree.hasFolder(own),
                      ProjectPath.join(place, text) != forward(own) {
                review(path, raw.range, "移動すると指す場所が変わる文字列です")
            } else if modules.contains(where: { $0.contains(".") && (text == $0 || text.hasPrefix($0 + ".")) }) {
                review(path, raw.range, "普通の文字列の中にあるモジュール名です")
            }
        }
    }

    private struct Rename { var old: [String]; var new: [String]; var ranges: [NSRange]; var edits: [TextEdit]; var choice: [TextEdit]?; var targets: [String]; var top: Bool }

    private func moduleNames(_ target: String, _ path: String, relativeTo old: String, oldTarget: String) -> [String] {
        let base = [".py", ".pyi"].first(where: target.hasSuffix).map { String(target.dropLast($0.count)) } ?? target
        let place = forward(path), folder = ProjectPath.parent(place)
        var names: [String] = []
        if old.hasPrefix(".") {
            var ancestor = folder, dots = "."
            while !ProjectPath.within(base, ancestor) || (base == ancestor && target != ancestor) { ancestor = ProjectPath.parent(ancestor); dots += "." }
            let rest = base == ancestor ? "" : ProjectPath.relative(base, from: ancestor).replacingOccurrences(of: "/", with: ".")
            if dots.count == 1 || !ancestor.isEmpty { names.append(dots + rest) }
        }
        let bare = [".py", ".pyi"].first(where: oldTarget.hasSuffix).map { String(oldTarget.dropLast($0.count)) } ?? oldTarget
        let tail = old.replacingOccurrences(of: ".", with: "/")
        var roots = after.pythonRoots(place).all
        if !old.hasPrefix("."), bare == tail || bare.hasSuffix("/" + tail) { roots.insert(forward(String(bare.dropLast(tail.count).dropLast(bare == tail ? 0 : 1))), at: 0) }
        for root in roots where ProjectPath.within(base, root) && base != root {
            names.append(ProjectPath.relative(base, from: root).replacingOccurrences(of: "/", with: "."))
        }
        return names
    }

    private static let keywords: Set<String> = ["False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif", "else", "except", "finally", "for",
                                                "from", "global", "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield"]

    private static func identifier(_ name: String) -> Bool {
        name.components(separatedBy: ".").filter { !$0.isEmpty }.allSatisfy { part in
            !keywords.contains(part) && part.utf16.allSatisfy { Unit.isWord($0) && $0 != Unit.dollar } && !Unit.isDigit(part.utf16.first!)
        }
    }

    private func python(_ path: String, _ source: Source) -> (edits: [TextEdit], expected: [String]) {
        var edits: [TextEdit] = [], expected: [String] = [], modules: [Int: String] = [:], renames: [String: Rename] = [:]
        let place = forward(path)

        func module(_ target: String, _ raw: RawReference) -> String? {
            let old = before.python(raw.text, path)?.target ?? ""
            return moduleNames(target, path, relativeTo: raw.text, oldTarget: old).first {
                guard Self.identifier($0), let found = after.python($0, place) else { return false }
                return found.confidence == .exact && found.target == target
            }
        }
        func rename(_ old: [String], _ new: [String], _ raw: RawReference, _ own: [TextEdit], _ choice: [TextEdit]?, _ target: String, _ top: Bool) {
            let key = old.joined(separator: ".") + ">" + new.joined(separator: ".")
            var item = renames[key] ?? Rename(old: old, new: new, ranges: [], edits: [], choice: choice == nil ? nil : [], targets: [], top: true)
            item.ranges.append(raw.range)
            item.edits += own
            if let choice { item.choice? += choice } else { item.choice = nil }
            item.targets.append(target)
            item.top = item.top && top
            renames[key] = item
        }
        let failed = "新しい場所を1つに決められません"

        for raw in source.parsed.references {
            var changed = raw
            if case let .pyName(module, range, alias, alone, top) = raw.form, let renamed = modules[range.location] {
                _ = module
                changed.form = .pyName(module: renamed, moduleRange: range, alias: alias, alone: alone, top: top)
            }
            switch outcome(raw, changed, path) {
            case .ignore: continue
            case let .keep(target): expected.append(target)
            case let .review(reason): review(path, raw.range, reason)
            case let .edit(target):
                let last = ProjectPath.name(ProjectPath.stem(target))
                switch raw.form {
                case .pyFrom:
                    guard let name = module(target, raw) else { review(path, raw.range, Self.identifier(last) ? failed : "Python の名前として使えません"); continue }
                    modules[raw.range.location] = name
                    edits.append(TextEdit(range: raw.range, text: name))
                    expected.append(target)
                case let .pyImport(alias, alone, top, statement):
                    guard let name = module(target, raw) else { review(path, raw.range, Self.identifier(last) ? failed : "Python の名前として使えません"); continue }
                    if alias != nil {
                        edits.append(TextEdit(range: raw.range, text: name))
                        expected.append(target)
                        continue
                    }
                    let old = raw.text.components(separatedBy: "."), new = name.components(separatedBy: ".")
                    let named = old.count == 1 ? [TextEdit(range: raw.range, text: name + " as " + raw.text)] : nil
                    if old.count == 1, new.count > 1 {
                        guard alone else { review(path, raw.range, "ほかの import と同じ文にあります", choice: named.map { .init(title: "import \(name) as \(raw.text) にする", edits: $0) }); continue }
                        let text = "from \(new.dropLast().joined(separator: ".")) import \(new.last!)"
                        rename(old, [new.last!], raw, [TextEdit(range: statement, text: text)], named, target, top)
                    } else {
                        rename(old, new, raw, [TextEdit(range: raw.range, text: name)], named, target, top)
                    }
                case let .pyName(_, range, alias, alone, top):
                    guard Self.identifier(last) else { review(path, raw.range, "Python の名前として使えません"); continue }
                    let holder = modules[range.location] ?? { if case let .pyName(module, _, _, _, _) = raw.form { return module }; return "" }()
                    var own = [TextEdit(range: raw.range, text: last)]
                    var probe = raw
                    probe.text = last
                    probe.form = .pyName(module: holder, moduleRange: range, alias: alias, alone: alone, top: top)
                    let direct = after.resolve(probe, from: place)
                    if direct?.confidence != .exact || direct?.target != target {
                        guard alone else { review(path, raw.range, "ほかの名前と一緒に import しています"); continue }
                        var parent = raw
                        parent.text = holder
                        parent.form = .pyFrom(names: 1, statement: range)
                        guard modules[range.location] == nil, let name = module(ProjectPath.parent(target), parent) else { review(path, raw.range, "import の書き方が変わるため自動では直せません"); continue }
                        own.append(TextEdit(range: range, text: name))
                        if let holder = before.python(holder, path)?.target, let index = expected.firstIndex(of: forward(holder)) { expected.remove(at: index) }
                    }
                    own = own.filter { $0.text != (source.file.text as NSString).substring(with: $0.range) }
                    if alias != nil || last == raw.text {
                        edits += own
                        expected.append(target)
                    } else {
                        let named = own.map { $0.range == raw.range ? TextEdit(range: $0.range, text: last + " as " + raw.text) : $0 }
                        rename([raw.text], [last], raw, own, named, target, top)
                    }
                default: continue
                }
            }
        }
        guard !renames.isEmpty else { return (edits, expected) }
        let lexer = PythonLexer(Array(source.file.text.utf16))
        lexer.run()
        for (_, item) in renames.sorted(by: { $0.key < $1.key }) {
            let usage = usages(item, lexer, source, renames)
            if let reason = usage.reason {
                let title = item.choice?.first { $0.text.contains(" as ") }.map { "\($0.text) にする" } ?? ""
                review(path, usage.range ?? item.ranges[0], reason, choice: item.choice.map { .init(title: title, edits: $0) })
                continue
            }
            edits += item.edits + usage.edits
            expected += item.targets
        }
        return (edits, expected)
    }

    private func usages(_ item: Rename, _ lexer: PythonLexer, _ source: Source, _ all: [String: Rename]) -> (edits: [TextEdit], reason: String?, range: NSRange?) {
        let tokens = lexer.tokens
        if item.old == item.new { return ([], nil, nil) }
        guard item.top else { return ([], "import が関数や条件の中にあるため、使用箇所を確かめられません", nil) }
        var imports = Set<Int>()
        for statement in lexer.statements where tokens[statement.tokens.lowerBound].isWord("import") || tokens[statement.tokens.lowerBound].isWord("from") { imports.formUnion(statement.tokens) }
        var edits: [TextEdit] = []
        let old = item.old, new = item.new
        let others = source.parsed.references.contains { raw in
            guard !item.ranges.contains(raw.range) else { return false }
            switch raw.form {
            case let .pyImport(alias, _, _, _): return (alias ?? raw.text.components(separatedBy: ".")[0]) == old[0]
            case .pyFrom, .pyName: return false
            default: return false
            }
        } || importedNames(tokens, lexer.statements).contains { $0.name == old[0] && !item.ranges.contains($0.range) }
        for k in tokens.indices where tokens[k].kind == .word && !imports.contains(k) {
            if k > 0, tokens[k - 1].isPunct(".") { continue }
            let word = tokens[k].text
            if new[0] != old[0], word == new[0] { return ([], "新しい名前「\(new[0])」がファイルの中で使われています", tokens[k].range) }
            if ["eval", "exec", "globals", "locals", "vars"].contains(word), k + 1 < tokens.count, tokens[k + 1].isPunct("(") { return ([], "\(word) があるため、使用箇所を確かめられません", tokens[k].range) }
            guard word == old[0] else { continue }
            guard k + 1 < tokens.count, tokens[k + 1].isPunct("."), k + 2 < tokens.count, tokens[k + 2].kind == .word else {
                return ([], "同じ名前「\(word)」の変数・引数か、名前だけの使用があります", tokens[k].range)
            }
            var last = k, matched = true
            for part in old.dropFirst() {
                guard last + 2 < tokens.count, tokens[last + 1].isPunct("."), tokens[last + 2].isWord(part) else { matched = false; break }
                last += 2
            }
            guard matched else {
                if others { continue }
                return ([], "「\(word)」の別の使い方があります", tokens[k].range)
            }
            if old.count == 1, others { return ([], "同じ名前「\(word)」を別の import でも使っています", tokens[k].range) }
            edits.append(TextEdit(range: NSRange(location: tokens[k].range.location, length: NSMaxRange(tokens[last].range) - tokens[k].range.location), text: new.joined(separator: ".")))
        }
        if new[0] != old[0], importedNames(tokens, lexer.statements).contains(where: { $0.name == new[0] && !item.ranges.contains($0.range) }) { return ([], "新しい名前「\(new[0])」を別の import で使っています", nil) }
        for k in imports where tokens[k].isPunct("*") { return ([], "import * があるため、使用箇所を確かめられません", tokens[k].range) }
        let name = old.joined(separator: "."), exports = tokens.contains { $0.isWord("__all__") }
        for token in tokens where token.kind == .string {
            if exports, token.text == old[0] { return ([], "__all__ に同じ名前があります", token.range) }
            var search = token.text.startIndex..<token.text.endIndex
            while let found = token.text.range(of: name, range: search) {
                search = found.upperBound..<token.text.endIndex
                let head = found.lowerBound == token.text.startIndex ? nil : token.text[token.text.index(before: found.lowerBound)]
                let tail = token.text[found.upperBound...]
                if let head, head.isLetter || head.isNumber || head == "_" || head == "." || head == "/" { continue }
                let dotted = tail.first == "." && (tail.dropFirst().first.map { $0.isLetter || $0 == "_" } ?? false) && !tail.hasPrefix(".py")
                let formatted = !token.clean && lexer.formatted.contains(token.text) && !(tail.first.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false)
                if dotted || formatted { return ([], "文字列の中に「\(name)」があります", token.range) }
            }
        }
        return (edits, nil, nil)
    }

    private func importedNames(_ tokens: [LexToken], _ statements: [PythonLexer.Statement]) -> [(name: String, range: NSRange)] {
        var result: [(String, NSRange)] = []
        for statement in statements {
            let list = Array(tokens[statement.tokens])
            guard list[0].isWord("from"), let start = list.firstIndex(where: { $0.isWord("import") }) else { continue }
            var k = start + 1
            while k < list.count {
                guard list[k].kind == .word else { k += 1; continue }
                if k + 2 < list.count, list[k + 1].isWord("as") { result.append((list[k + 2].text, list[k].range)); k += 3 } else { result.append((list[k].text, list[k].range)); k += 1 }
            }
        }
        return result
    }
}

private struct LoadBuffer<T>: @unchecked Sendable {
    let base: UnsafeMutableBufferPointer<T>
    init(_ base: UnsafeMutableBufferPointer<T>) { self.base = base }
}
