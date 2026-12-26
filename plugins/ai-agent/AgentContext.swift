import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

enum AgentQuery {
    private static let fileName = try! NSRegularExpression(pattern: "[A-Za-z0-9_./-]*[A-Za-z0-9_-]\\.[A-Za-z][A-Za-z0-9]{0,9}(?![A-Za-z0-9])")
    private static func list(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
    private static let ignored = Set(list(#"""
        the and for are was what where when which who why how does did can could would should you your this that these those with from into about
        tell show explain describe please project overview summary file files code readme hello thanks japanese english have has not use used using there its more
        概要 全体 説明 方法 日本語 英語 場所 一覧 内容 詳細 今日 要約 構成 プロジェクト ファイル コード アプリ ソース
        """#))
    private static let overview = list(#"概要 全体 要約 構成 プロジェクト overview summary project readme"#)
    private static let openFile = [#"このファイル"#, #"開いているファイル"#, "this file", "open file", "current file"]
    private static let words = try! NSRegularExpression(pattern: #"[A-Za-z_][A-Za-z0-9_]{2,}|[\p{Katakana}ー]{3,}|\p{Han}{2,}"#)

    static func terms(_ text: String) -> [String] {
        var seen: Set<String> = []
        return words.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { text[$0].lowercased() } }
            .filter { !ignored.contains($0) && seen.insert($0).inserted }.prefix(12).map { $0 }
    }

    static func wantsOverview(_ text: String) -> Bool {
        let text = text.lowercased()
        return terms(text).isEmpty && overview.contains { text.contains($0) }
    }

    static func meansOpenFile(_ text: String) -> Bool {
        let text = text.lowercased()
        return openFile.contains { text.contains($0) }
    }

    static func named(_ text: String, in files: [String]) -> [String] {
        let text = text.lowercased()
        func mentions(_ name: String) -> Bool {
            var start = text.startIndex
            while let range = text.range(of: name, range: start..<text.endIndex) {
                func joins(_ character: Character?) -> Bool { character.map { $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) } ?? false }
                let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil
                let after = range.upperBound < text.endIndex ? text[range.upperBound] : nil
                if !joins(before), !joins(after) { return true }
                start = range.upperBound
            }
            return false
        }
        let paths = files.filter { $0.contains("/") && mentions($0.lowercased()) }
        if !paths.isEmpty { return Array(paths.prefix(3)) }
        let names = files.filter { let name = ($0 as NSString).lastPathComponent.lowercased(); return name.count > 3 && name.contains(".") && mentions(name) }
        return Array(shallow(names).prefix(3))
    }

    struct Match {
        var paths: [String] = []
        var notes: [String] = []
        var missed = false
    }

    static func fileNames(_ text: String) -> [String] {
        var seen: Set<String> = []
        return fileName.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
            .filter { ($0 as NSString).lastPathComponent.count > 3 && seen.insert($0.lowercased()).inserted }.prefix(3).map { $0 }
    }

    static func match(_ text: String, visible: [String], hidden: [String]) -> Match {
        var match = Match(paths: named(text, in: visible))
        func add(_ path: String) { if match.paths.count < 3, !match.paths.contains(path) { match.paths.append(path) } }
        let names = fileNames(text)
        for name in names {
            let wanted = name.lowercased()
            func same(_ path: String) -> Bool { path.lowercased() == wanted || path.lowercased().hasSuffix("/" + wanted) }
            if match.paths.contains(where: same) { continue }
            if let path = shallow(visible.filter(same)).first ?? shallow(hidden.filter(same)).first {
                add(path)
            } else if let path = nearest(wanted, in: visible + hidden, name: { ($0 as NSString).lastPathComponent }) {
                add(path)
                match.notes.append("The user wrote \"\(name)\". No such file exists; the closest one is \(path), given below.")
            } else {
                match.missed = true
                match.notes.append("No file named \"\(name)\" was found in the project. Tell the user so.")
            }
        }
        guard names.isEmpty, match.paths.isEmpty else { return match }
        func stem(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased() }
        for term in terms(text) where term.count > 4 && term.allSatisfy(\.isASCII) {
            let exact = visible.filter { stem($0) == term }, found = exact.isEmpty ? hidden.filter { stem($0) == term && !$0.contains("/") } : exact
            if (1...3).contains(found.count) { shallow(found).forEach(add) } else if found.isEmpty, term.count > 7,
                      let path = nearest(term, in: (visible + hidden).filter { !$0.contains("/") }, name: stem) { add(path) }
        }
        return match
    }

    private static func shallow(_ paths: [String]) -> [String] {
        paths.sorted { ($0.filter { $0 == "/" }.count, $0) < ($1.filter { $0 == "/" }.count, $1) }
    }

    private static func nearest(_ wanted: String, in paths: [String], name: (String) -> String) -> String? {
        let wanted = (wanted as NSString).lastPathComponent, limit = wanted.count > 7 ? 2 : wanted.count > 4 ? 1 : 0
        var best: (distance: Int, path: String)?
        for path in shallow(paths) {
            let other = name(path).lowercased()
            guard abs(other.count - wanted.count) <= limit, (other as NSString).pathExtension == (wanted as NSString).pathExtension else { continue }
            let distance = distance(Array(wanted), Array(other))
            if distance <= limit, distance < best?.distance ?? .max { best = (distance, path) }
        }
        return best?.path
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (a[i] == b[j] ? 0 : 1))
                diagonal = above
            }
        }
        return row[b.count]
    }
}

extension AgentToolRunner {
    typealias Source = (call: AgentToolCall, output: AgentToolOutput)

    func gather(_ prompt: String, previous: String?, open: String?, budget: Int, cost: (String) -> Int) -> [Source] {
        let everything: [String], files: [String]
        do {
            everything = readable()
            files = try candidates("")
        } catch { return [source("list_files", "", .error(error.localizedDescription))] }
        let hidden = Set(everything).subtracting(files), openName = open.flatMap { files.contains($0) || hidden.contains($0) ? $0 : nil }
        func isAbout(_ text: String) -> Bool {
            !AgentQuery.terms(text).isEmpty || AgentQuery.wantsOverview(text) || AgentQuery.meansOpenFile(text)
                || !AgentQuery.fileNames(text).isEmpty || !AgentQuery.named(text, in: files).isEmpty
        }
        let query = isAbout(prompt) ? prompt : previous ?? prompt
        guard isAbout(query) else { return [] }

        let match = AgentQuery.match(query, visible: files, hidden: hidden.sorted())
        var named = match.paths
        if let openName, AgentQuery.meansOpenFile(query), !named.contains(openName) { named.insert(openName, at: 0) }
        let tree = (files.isEmpty ? "No files." : Self.tree(files, budget: budget / (named.isEmpty ? 4 : 8), cost: cost))
            + match.notes.map { "\n" + $0 }.joined()
        var found = [source("list_files", "", .text(tree))], left = budget - cost(tree), used: Set<String> = []
        let overview = AgentQuery.wantsOverview(query), terms = AgentQuery.terms(query)

        func add(_ path: String, share: Int, terms: [String], prose: Bool = false) {
            guard left > 120, used.insert(path).inserted,
                  let output = excerpt(path, terms: terms, prose: prose, ignored: hidden.contains(path), budget: min(left, max(120, share)), cost: cost) else { return }
            left -= output.chunks.map { cost($0.text) }.reduce(0, +)
            found.append(source("read_file", path, output))
        }

        for (index, path) in named.enumerated() { add(path, share: left / (named.count - index), terms: []) }
        guard named.isEmpty, !match.missed else { return found }
        if !overview {
            if let openName, files.contains(openName) { add(openName, share: left / 3, terms: terms) }
            for path in ranked(files, terms: terms).prefix(4) { add(path, share: left / 2, terms: terms) }
        }
        if found.count == 1, let readme = Self.introduction(files) { add(readme, share: left, terms: [], prose: true) }
        return found
    }

    private func source(_ name: String, _ path: String, _ output: AgentToolOutput) -> Source {
        (AgentToolCall(id: UUID().uuidString, name: name, input: path.isEmpty ? [:] : ["path": path], invalid: nil), output)
    }

    private static func introduction(_ files: [String]) -> String? {
        let top = files.filter { !$0.contains("/") }
        for name in ["readme", "architecture", "package.json", "package.swift", "cargo.toml", "pyproject.toml", "go.mod"] {
            if let found = top.first(where: { $0.lowercased().hasPrefix(name) }) { return found }
        }
        return nil
    }

    static func tree(_ files: [String], budget: Int, cost: (String) -> Int) -> String {
        func collapsed(_ depth: Int) -> [String] {
            var counts: [String: Int] = [:], order: [String] = []
            for file in files {
                let parts = file.components(separatedBy: "/")
                let key = parts.count > depth ? parts.prefix(depth).joined(separator: "/") + "/" : file
                if counts[key] == nil { order.append(key) }
                counts[key, default: 0] += 1
            }
            return order.map { $0.hasSuffix("/") ? "\($0) (\(counts[$0] ?? 0) files)" : $0 }
        }
        if files.count <= 2000 {
            let all = files.joined(separator: "\n")
            if cost(all) <= budget { return all }
        }
        for depth in [2, 1] {
            let text = collapsed(depth).joined(separator: "\n")
            if cost(text) <= budget { return text }
        }
        var left = budget
        let lines = collapsed(1), shown = lines.prefix { left -= cost($0); return left > 0 }
        return shown.joined(separator: "\n") + "\n(\(lines.count - shown.count) more)"
    }

    private func ranked(_ files: [String], terms: [String]) -> [String] {
        guard !terms.isEmpty else { return [] }
        let deadline = Date().addingTimeInterval(10)
        var hits: [(path: String, terms: Set<String>)] = [], counts: [String: Int] = [:]
        for file in files {
            if Date() > deadline { break }
            autoreleasepool {
                let path = file.lowercased()
                var matched = Set(terms.filter { path.contains($0) })
                if let raw = try? text(file), raw.utf8.count <= 400_000 {
                    matched.formUnion(terms.filter { !matched.contains($0) && raw.range(of: $0, options: .caseInsensitive) != nil })
                } else { return }
                guard !matched.isEmpty else { return }
                hits.append((file, matched))
                for term in matched { counts[term, default: 0] += 1 }
            }
        }
        func score(_ hit: (path: String, terms: Set<String>)) -> Double {
            let path = hit.path.lowercased()
            return hit.terms.reduce(0) { sum, term in
                let weight = log(Double(files.count + 1) / Double(counts[term] ?? 1)) + 0.1
                return sum + weight * (path.contains(term) ? 2 : 1)
            }
        }
        return hits.map { ($0.path, score($0)) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.map(\.0)
    }

    private func excerpt(_ path: String, terms: [String], prose: Bool, ignored: Bool, budget: Int, cost: (String) -> Int) -> AgentToolOutput? {
        guard let raw = try? text(path) else { return nil }
        let shows = unredacted.contains(path)
        let rawLines = raw.components(separatedBy: "\n"), lines = (shows ? raw : AgentSecrets.redact(raw).text).components(separatedBy: "\n")
        var order = Array(lines.indices)
        if !terms.isEmpty {
            let scores = lines.map { line in terms.filter { line.range(of: $0, options: .caseInsensitive) != nil }.count }
            let best = lines.indices.filter { scores[$0] > 0 }.sorted { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }
            if !best.isEmpty {
                var seen: Set<Int> = []
                order = best.prefix(40).flatMap { Array(max(0, $0 - 3)...min(lines.count - 1, $0 + 8)) }.filter { seen.insert($0).inserted }
            }
        }
        if prose {
            order = order.filter { let line = lines[$0].trimmingCharacters(in: .whitespaces); return !line.isEmpty && !line.hasPrefix("<") && !line.hasPrefix("![") }
        }
        func numbered(_ index: Int, _ source: [String]) -> String { "\(index + 1)\t\((index < source.count ? source[index] : "").prefix(300))" }
        var left = budget - 40, picked: [Int] = []
        for index in order {
            left -= cost(numbered(index, lines))
            guard left >= 0 else { break }
            picked.append(index)
        }
        guard !picked.isEmpty else { return nil }
        picked.sort()
        func body(_ source: [String]) -> String {
            var text = "", last = picked[0] - 1
            for index in picked {
                if !prose, index != last + 1 { text += "…\n" }
                text += numbered(index, source) + "\n"
                last = index
            }
            return text
        }
        let shown = body(lines), count = shows ? 0 : shown.components(separatedBy: AgentSecrets.marker).count - 1
        let item = AgentSendItem(source: .file, name: path, lines: "\(picked[0] + 1)–\(picked[picked.count - 1] + 1)", bytes: shown.utf8.count, redactions: count, ignored: ignored)
        return AgentToolOutput(chunks: [AgentChunk(item: item, text: shown, raw: count > 0 ? body(rawLines) : nil)])
    }
}
