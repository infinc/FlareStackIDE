import Foundation

final class StyleLexer: LexerBase {
    private let lineComments: Bool
    private(set) var urls: [(range: NSRange, clean: Bool)] = []

    init(_ units: [UInt16], from: Int = 0, to: Int? = nil, lineComments: Bool) {
        self.lineComments = lineComments
        super.init(units, from: from, to: to)
    }

    func run() {
        while i < limit {
            let c = units[i]
            if Unit.isSpace(c) { i += 1; continue }
            if c == Unit.slash, at(i + 1) == Unit.star {
                guard let close = find("*/", from: i + 2) else { return fail("コメントが閉じていません") }
                i = close + 2
                continue
            }
            if lineComments, c == Unit.slash, at(i + 1) == Unit.slash { skipLine(); continue }
            if c == Unit.quote || c == Unit.apostrophe {
                guard string() else { return fail("文字列が閉じていません") }
                continue
            }
            if Unit.isWord(c) || c == Unit.dash {
                let start = i
                while i < limit, Unit.isWord(units[i]) || units[i] == Unit.dash { i += 1 }
                add(.word, start, i)
                if at(i) == Unit.open, text(start, i).lowercased() == "url" { guard url() else { return } }
                continue
            }
            add(.punct, i, i + 1)
            i += 1
        }
    }

    private func string() -> Bool {
        let quote = units[i], start = i + 1
        var k = start, clean = true
        while k < limit, units[k] != quote {
            if units[k] == Unit.newline { return false }
            if units[k] == Unit.backslash { clean = false; k += 1 }
            if units[k] == Unit.hash, at(k + 1) == Unit.braceOpen { clean = false }
            k += 1
        }
        guard k < limit else { return false }
        add(.string, start, k, clean: clean)
        i = k + 1
        return true
    }

    private func url() -> Bool {
        i += 1
        while Unit.isSpace(at(i)) { i += 1 }
        if at(i) == Unit.quote || at(i) == Unit.apostrophe {
            guard string() else { fail("文字列が閉じていません"); return false }
            let token = tokens.removeLast()
            tokens.append(LexToken(kind: .literal, range: token.range, text: token.text, clean: token.clean))
        } else {
            let start = i
            var clean = true
            while i < limit, units[i] != Unit.close, !Unit.isSpace(units[i]) {
                if [Unit.backslash, Unit.dollar, Unit.open, 64].contains(units[i]) || (units[i] == Unit.hash && at(i + 1) == Unit.braceOpen) { clean = false }
                i += 1
            }
            guard i < limit else { fail("url() が閉じていません"); return false }
            tokens.append(LexToken(kind: .literal, range: NSRange(location: start, length: i - start), text: text(start, i), clean: clean))
        }
        while i < limit, units[i] != Unit.close { i += 1 }
        i += 1
        return true
    }
}

enum StyleParser {
    static func parse(_ units: [UInt16], from: Int = 0, to: Int? = nil, ext: String) -> ParsedFile {
        let lexer = StyleLexer(units, from: from, to: to, lineComments: ext != "css")
        lexer.run()
        var file = ParsedFile()
        guard lexer.failure == nil else {
            file.failure = lexer.failure
            return file
        }
        let form: RawReference.Form = ext == "css" ? .url : .sass
        var rule = ""
        for (k, token) in lexer.tokens.enumerated() {
            if token.isPunct("@"), k + 1 < lexer.tokens.count, lexer.tokens[k + 1].kind == .word { rule = lexer.tokens[k + 1].text }
            if token.isPunct(";") || token.isPunct("{") || token.isPunct("}") { rule = "" }
            if token.isWord("with"), rule == "use" || rule == "forward" { rule = "with" }
            let imports = ["import", "use", "forward", "plugin"].contains(rule)
            let problem = token.clean ? nil : "参照先が実行時に決まります"
            if token.kind == .literal {
                guard !token.text.isEmpty else { continue }
                file.references.append(RawReference(range: token.range, text: token.text, form: rule == "import" ? form : .url,
                                                    kind: rule == "import" ? .style : .resource, problem: problem))
            } else if token.kind == .string, imports {
                file.references.append(RawReference(range: token.range, text: token.text, form: form, kind: .style, problem: problem))
            } else if token.kind == .string, token.clean, rule != "charset" {
                Mentions.add(token.text, token.range, to: &file)
            }
        }
        return file
    }
}

enum MarkupParser {
    private static let raw: Set<String> = ["script", "style", "textarea", "title"]
    private static let sources: [String: [String: DependencyKind]] = [
        "script": ["src": .module], "img": ["src": .resource, "srcset": .resource], "source": ["src": .resource, "srcset": .resource],
        "video": ["src": .resource, "poster": .resource], "audio": ["src": .resource], "track": ["src": .resource], "iframe": ["src": .link],
        "embed": ["src": .resource], "object": ["data": .resource], "a": ["href": .link], "area": ["href": .link], "link": ["href": .resource],
        "input": ["src": .resource], "image": ["href": .resource, "xlink:href": .resource], "use": ["href": .resource, "xlink:href": .resource],
    ]

    static func parse(_ units: [UInt16], component: Bool = false, svelte: Bool = false, codeBlocks: Bool = true) -> ParsedFile {
        let base = LexerBase(units)
        var file = ParsedFile()
        var based = false
        func merge(_ other: ParsedFile) {
            if let failure = other.failure { file.failure = file.failure ?? failure }
            file.references += other.references
            file.mentions += other.mentions
        }
        var i = 0
        while i < units.count {
            guard units[i] == Unit.less else { i += 1; continue }
            if base.matches("<!--", at: i) {
                guard let close = base.find("-->", from: i + 4) else { file.failure = "コメントが閉じていません"; return file }
                i = close + 3
                continue
            }
            guard Unit.isLetter(base.at(i + 1)) else { i += 1; continue }
            var k = i + 1
            while Unit.isWord(base.at(k)) || base.at(k) == Unit.dash || base.at(k) == 58 { k += 1 }
            let tag = base.text(i + 1, k).lowercased()
            var attributes: [(name: String, range: NSRange)] = []
            var closed = false
            while k < units.count {
                let c = units[k]
                if c == Unit.greater { k += 1; closed = true; break }
                if Unit.isSpace(c) || c == Unit.slash { k += 1; continue }
                if svelte, c == Unit.braceOpen { k = skipBraces(units, k); continue }
                let start = k
                while k < units.count, !Unit.isSpace(units[k]), ![Unit.equal, Unit.greater, Unit.slash].contains(units[k]) { k += 1 }
                if k == start { k += 1; continue }
                let name = base.text(start, k).lowercased()
                var p = k
                while Unit.isSpace(base.at(p)) { p += 1 }
                guard base.at(p) == Unit.equal else { continue }
                p += 1
                while Unit.isSpace(base.at(p)) { p += 1 }
                let quote = base.at(p)
                if quote == Unit.quote || quote == Unit.apostrophe {
                    var e = p + 1
                    while e < units.count, units[e] != quote { e += 1 }
                    guard e < units.count else { file.failure = "属性が閉じていません"; return file }
                    attributes.append((name, NSRange(location: p + 1, length: e - p - 1)))
                    k = e + 1
                } else if svelte, quote == Unit.braceOpen {
                    k = skipBraces(units, p)
                } else {
                    var e = p
                    while e < units.count, !Unit.isSpace(units[e]), units[e] != Unit.greater { e += 1 }
                    attributes.append((name, NSRange(location: p, length: e - p)))
                    k = e
                }
            }
            guard closed else { file.failure = file.failure ?? "タグが閉じていません"; return file }
            let value = { (name: String) in attributes.first { $0.name == name }.map { base.text($0.range.location, NSMaxRange($0.range)) } }
            if tag == "base", value("href") != nil { based = true }
            for attribute in attributes {
                let text = base.text(attribute.range.location, NSMaxRange(attribute.range))
                if attribute.name == "style" {
                    var style = StyleParser.parse(units, from: attribute.range.location, to: NSMaxRange(attribute.range), ext: "css")
                    style.failure = nil
                    merge(style)
                    continue
                }
                guard var kind = sources[tag]?[attribute.name] else {
                    Mentions.add(text, attribute.range, to: &file)
                    continue
                }
                if tag == "link" {
                    let rel = (value("rel") ?? "").lowercased()
                    kind = rel.contains("stylesheet") ? .style : rel.contains("modulepreload") ? .module : ["canonical", "alternate", "next", "prev"].contains(rel) ? .link : .resource
                }
                if attribute.name == "srcset" {
                    var start = attribute.range.location
                    for part in text.components(separatedBy: ",") {
                        let lead = part.prefix { $0.isWhitespace }.utf16.count
                        let path = part.dropFirst(part.prefix { $0.isWhitespace }.count).prefix { !$0.isWhitespace }
                        append(String(path), NSRange(location: start + lead, length: path.utf16.count), kind)
                        start += part.utf16.count + 1
                    }
                    continue
                }
                let lead = text.prefix { $0.isWhitespace }
                let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
                append(body, NSRange(location: attribute.range.location + lead.utf16.count, length: body.utf16.count), kind)
            }
            i = k
            guard raw.contains(tag) else { continue }
            var end = k
            while end < units.count, !(units[end] == Unit.less && base.at(end + 1) == Unit.slash && base.text(end + 2, end + 2 + tag.utf16.count).lowercased() == tag) { end += 1 }
            guard codeBlocks else { i = end; continue }
            if tag == "script" {
                let type = (value("type") ?? "").lowercased(), lang = (value("lang") ?? "js").lowercased()
                if ["", "module", "text/javascript", "application/javascript", "text/babel"].contains(type) {
                    merge(ScriptParser.parse(units, from: k, to: end, ext: ["ts", "typescript"].contains(lang) ? "ts" : lang == "tsx" ? "tsx" : "js"))
                }
            } else if tag == "style" {
                merge(StyleParser.parse(units, from: k, to: end, ext: (value("lang") ?? "css").lowercased()))
            }
            i = end
        }
        if based {
            for k in file.references.indices where file.references[k].form == .url { file.references[k].problem = "<base> で基準の場所が変わっています" }
        }
        return file

        func append(_ text: String, _ range: NSRange, _ kind: DependencyKind) {
            guard !text.isEmpty else { return }
            let dynamic = ["{{", "<%", "${", "{%", "<?"].contains { text.contains($0) } || (svelte && text.contains("{"))
            let entity = text.contains("&") && text.contains(";")
            let alias = component && (text.hasPrefix("@") || text.hasPrefix("~"))
            file.references.append(RawReference(range: range, text: text, form: alias ? .script : .url, kind: kind,
                                                problem: dynamic ? "参照先が実行時に決まります" : entity ? "文字参照を含みます" : nil))
        }
    }

    private static func skipBraces(_ units: [UInt16], _ start: Int) -> Int {
        var depth = 0, k = start
        while k < units.count {
            if units[k] == Unit.braceOpen { depth += 1 } else if units[k] == Unit.braceClose { depth -= 1 }
            k += 1
            if depth == 0 { break }
        }
        return k
    }
}

enum MarkdownParser {
    static func parse(_ units: [UInt16]) -> ParsedFile {
        var masked = units
        var file = ParsedFile()
        let base = LexerBase(units)
        func blank(_ from: Int, _ to: Int) { for k in from..<min(to, units.count) where units[k] != Unit.newline { masked[k] = Unit.space } }

        var line = 0, fence: (unit: UInt16, count: Int)?
        while line < units.count {
            var end = line
            while end < units.count, units[end] != Unit.newline { end += 1 }
            var k = line
            while k < end, units[k] == Unit.space || units[k] == Unit.tab || units[k] == Unit.greater { k += 1 }
            let mark = base.at(k)
            var count = 0
            if mark == Unit.backtick || mark == 126 { while k + count < end, units[k + count] == mark { count += 1 } }
            if let open = fence {
                blank(line, end)
                if mark == open.unit, count >= open.count, units[(k + count)..<end].allSatisfy(Unit.isSpace) { fence = nil }
            } else if count >= 3, mark == 126 || !units[(k + count)..<end].contains(Unit.backtick) {
                fence = (mark, count)
                blank(line, end)
            }
            line = end + 1
        }
        var i = 0
        while i < masked.count {
            guard masked[i] == Unit.backtick else { i += 1; continue }
            var count = 0
            while i + count < masked.count, masked[i + count] == Unit.backtick { count += 1 }
            var k = i + count, end: Int?
            while k < masked.count {
                guard masked[k] == Unit.backtick else {
                    if masked[k] == Unit.newline, k + 1 < masked.count, masked[k + 1] == Unit.newline { break }
                    k += 1
                    continue
                }
                var run = 0
                while k + run < masked.count, masked[k + run] == Unit.backtick { run += 1 }
                if run == count { end = k; break }
                k += run
            }
            guard let end else { i += count; continue }
            Mentions.add(base.text(i + count, end), NSRange(location: i + count, length: end - i - count), to: &file)
            blank(i, end + count)
            i = end + count
        }
        let html = MarkupParser.parse(masked, codeBlocks: false)
        file.references += html.references
        i = 0
        while i + 3 < masked.count, let start = LexerBase(masked, from: i).find("<!--", from: i) {
            let end = LexerBase(masked).find("-->", from: start).map { $0 + 3 } ?? masked.count
            blank(start, end)
            i = end
        }
        i = 0
        while i < masked.count {
            defer { i += 1 }
            guard masked[i] == Unit.squareClose, i == 0 || masked[i - 1] != Unit.backslash else { continue }
            let next = i + 1 < masked.count ? masked[i + 1] : 0
            var k = i + 2
            if next == Unit.open {
                while k < masked.count, Unit.isSpace(masked[k]) { k += 1 }
            } else if next == 58, definition(masked, i) {
                while k < masked.count, masked[k] == Unit.space || masked[k] == Unit.tab { k += 1 }
            } else { continue }
            var end = k
            if k < masked.count, masked[k] == Unit.less {
                k += 1
                end = k
                while end < masked.count, masked[end] != Unit.greater, masked[end] != Unit.newline { end += 1 }
            } else {
                var depth = 0
                while end < masked.count, !Unit.isSpace(masked[end]) {
                    if masked[end] == Unit.open { depth += 1 } else if masked[end] == Unit.close { if depth == 0, next == Unit.open { break }; depth -= 1 }
                    end += 1
                }
            }
            guard end > k, end <= masked.count else { continue }
            let text = base.text(k, end)
            file.references.append(RawReference(range: NSRange(location: k, length: end - k), text: text, form: .url, kind: image(masked, i) ? .resource : .link,
                                                problem: text.contains("\\") ? "エスケープを含みます" : nil))
        }
        return file
    }

    private static func definition(_ units: [UInt16], _ close: Int) -> Bool {
        var k = close - 1
        while k >= 0, units[k] != Unit.newline, units[k] != Unit.squareOpen { k -= 1 }
        guard k >= 0, units[k] == Unit.squareOpen else { return false }
        k -= 1
        while k >= 0, units[k] == Unit.space { k -= 1 }
        return k < 0 || units[k] == Unit.newline
    }

    private static func image(_ units: [UInt16], _ close: Int) -> Bool {
        var k = close - 1, depth = 1
        while k >= 0, depth > 0 {
            if units[k] == Unit.squareClose { depth += 1 } else if units[k] == Unit.squareOpen { depth -= 1 }
            if depth == 0 { return k > 0 && units[k - 1] == Unit.bang }
            if units[k] == Unit.newline, k > 0, units[k - 1] == Unit.newline { return false }
            k -= 1
        }
        return false
    }
}

struct JSONEntry {
    var path: [String]
    var text: String
    var range: NSRange
    var clean: Bool
}

final class JSONScanner: LexerBase {
    private(set) var entries: [JSONEntry] = []

    func run() {
        value([])
        blank()
        if failure == nil, i < limit { fail("JSON を読み取れません") }
    }

    private func blank() {
        while i < limit {
            if Unit.isSpace(units[i]) { i += 1; continue }
            if units[i] == Unit.slash, at(i + 1) == Unit.slash { skipLine(); continue }
            if units[i] == Unit.slash, at(i + 1) == Unit.star {
                guard let close = find("*/", from: i + 2) else { return fail("コメントが閉じていません") }
                i = close + 2
                continue
            }
            return
        }
    }

    private func string() -> (range: NSRange, clean: Bool)? {
        let start = i + 1
        var k = start, clean = true
        while k < limit, units[k] != Unit.quote {
            if units[k] == Unit.newline { return nil }
            if units[k] == Unit.backslash { clean = false; k += 1 }
            k += 1
        }
        guard k < limit else { return nil }
        i = k + 1
        return (NSRange(location: start, length: k - start), clean)
    }

    private func value(_ path: [String]) {
        blank()
        guard i < limit, path.count < 60 else { return fail("JSON を読み取れません") }
        switch units[i] {
        case Unit.quote:
            guard let found = string() else { return fail("文字列が閉じていません") }
            entries.append(JSONEntry(path: path, text: text(found.range.location, NSMaxRange(found.range)), range: found.range, clean: found.clean))
        case Unit.braceOpen, Unit.squareOpen:
            let object = units[i] == Unit.braceOpen, close = object ? Unit.braceClose : Unit.squareClose
            i += 1
            var index = 0
            while true {
                blank()
                guard i < limit else { return fail("JSON を読み取れません") }
                if units[i] == close { i += 1; return }
                var key = String(index)
                if object {
                    guard units[i] == Unit.quote, let found = string() else { return fail("JSON を読み取れません") }
                    key = text(found.range.location, NSMaxRange(found.range))
                    blank()
                    guard at(i) == 58 else { return fail("JSON を読み取れません") }
                    i += 1
                }
                value(path + [key])
                guard failure == nil else { return }
                blank()
                index += 1
                if at(i) == 44 { i += 1 } else if at(i) != close { return fail("JSON を読み取れません") }
            }
        default:
            let start = i
            while i < limit, Unit.isWord(units[i]) || [Unit.dash, Unit.dot, 43].contains(units[i]) { i += 1 }
            if i == start { fail("JSON を読み取れません") }
        }
    }

    static func entries(_ units: [UInt16]) -> (entries: [JSONEntry], failure: String?) {
        let scanner = JSONScanner(units)
        scanner.run()
        return (scanner.entries, scanner.failure)
    }
}

enum ConfigParser {
    static func isScriptConfig(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.hasSuffix(".json") && (name.hasPrefix("tsconfig") || name.hasPrefix("jsconfig"))
    }

    static func parse(_ units: [UInt16], name: String) -> ParsedFile {
        let scan = JSONScanner.entries(units)
        var file = ParsedFile()
        guard scan.failure == nil else {
            file.failure = scan.failure
            return file
        }
        let package = name == "package.json", script = isScriptConfig(name)
        for entry in scan.entries {
            let head = entry.path.first ?? ""
            let known: Bool
            if package {
                known = ["main", "module", "types", "typings", "source", "style", "sass", "unpkg", "jsdelivr", "bin", "exports", "files", "man", "icon"].contains(head)
                    || (head == "browser" && !entry.text.isEmpty) || (head == "imports" && entry.text.hasPrefix("."))
            } else if script {
                let option = entry.path.count > 1 ? entry.path[1] : ""
                known = ["files", "include", "exclude", "extends"].contains(head) || (head == "references" && entry.path.last == "path")
                    || (head == "compilerOptions" && ["baseUrl", "paths", "rootDir", "rootDirs", "typeRoots"].contains(option))
            } else { known = false }
            guard known, entry.clean else {
                if entry.clean { Mentions.add(entry.text, entry.range, to: &file) }
                continue
            }
            if head == "extends", !entry.text.hasPrefix(".") { continue }
            var text = entry.text
            if let star = text.firstIndex(where: { "*?{".contains($0) }) {
                guard let slash = text[..<star].lastIndex(of: "/") else { continue }
                text = String(text[..<slash])
            }
            guard !text.isEmpty, text != ".", text != "./", !text.hasPrefix("!") else { continue }
            file.references.append(RawReference(range: NSRange(location: entry.range.location, length: text.utf16.count), text: text, form: .config,
                                                kind: package ? .module : .link))
        }
        return file
    }
}

struct PlainSyntax {
    var hash = false
    var slashes = true
    var backtick = false
    var nested = false
    var triple = false
    var dashes = false
    var apostrophes = false
    var lifetimes = false
    var raw = false
}

final class PlainLexer: LexerBase {
    private let syntax: PlainSyntax

    init(_ units: [UInt16], _ syntax: PlainSyntax) {
        self.syntax = syntax
        super.init(units)
    }

    func run() {
        while i < limit {
            let c = units[i]
            if c == Unit.newline { add(.newline, i, i + 1); i += 1; continue }
            if Unit.isSpace(c) { i += 1; continue }
            if syntax.slashes, c == Unit.slash, at(i + 1) == Unit.slash { skipLine(); continue }
            if syntax.hash, c == Unit.hash { skipLine(); continue }
            if syntax.dashes, c == Unit.dash, at(i + 1) == Unit.dash {
                if at(i + 2) == Unit.squareOpen, at(i + 3) == Unit.squareOpen {
                    guard let close = find("]]", from: i + 4) else { return fail("コメントが閉じていません") }
                    i = close + 2
                } else { skipLine() }
                continue
            }
            if syntax.slashes, c == Unit.slash, at(i + 1) == Unit.star { guard comment() else { return fail("コメントが閉じていません") }; continue }
            if syntax.raw, c == Unit.hash {
                var k = i
                while at(k) == Unit.hash { k += 1 }
                if at(k) == Unit.quote {
                    let marks = String(repeating: "#", count: k - i)
                    guard let close = find("\"" + marks, from: k + 1) else { return fail("文字列が閉じていません") }
                    add(.string, k + 1, close, clean: false)
                    i = close + 1 + marks.utf16.count
                    continue
                }
            }
            if c == Unit.quote || (c == Unit.backtick && syntax.backtick) || (c == Unit.apostrophe && syntax.apostrophes) {
                guard string(c) else { return fail("文字列が閉じていません") }
                continue
            }
            if c == Unit.apostrophe {
                if at(i + 1) == Unit.backslash {
                    i += 3
                    while i < limit, units[i] != Unit.apostrophe, units[i] != Unit.newline { i += 1 }
                    i += 1
                } else if at(i + 2) == Unit.apostrophe { i += 3 } else if at(i + 3) == Unit.apostrophe, !syntax.lifetimes { i += 4 } else { i += 1 }
                continue
            }
            if Unit.isWord(c) {
                let start = i
                skipWord()
                if at(i) == Unit.quote, text(start, i).hasSuffix("R"), !syntax.lifetimes, !syntax.triple, !syntax.hash {
                    var k = i + 1
                    while k < limit, units[k] != Unit.open { k += 1 }
                    guard let close = find(")" + text(i + 1, k) + "\"", from: k) else { return fail("文字列が閉じていません") }
                    i = close + 2 + (k - i - 1)
                    continue
                }
                add(.word, start, i)
                continue
            }
            add(.punct, i, i + 1)
            i += 1
        }
    }

    private func comment() -> Bool {
        var depth = 0
        while i < limit {
            if units[i] == Unit.slash, at(i + 1) == Unit.star { depth += 1; i += 2; continue }
            if units[i] == Unit.star, at(i + 1) == Unit.slash {
                depth -= 1
                i += 2
                if depth == 0 || !syntax.nested { return true }
                continue
            }
            i += 1
        }
        return false
    }

    private func string(_ quote: UInt16) -> Bool {
        let triple = syntax.triple && quote == Unit.quote && at(i + 1) == quote && at(i + 2) == quote
        let start = i + (triple ? 3 : 1)
        var k = start, clean = true
        while k < limit {
            if units[k] == Unit.backslash, quote != Unit.backtick { clean = false; k += 2; continue }
            if units[k] == Unit.dollar, quote == Unit.quote, syntax.hash { clean = false }
            if units[k] == quote, !triple || (at(k + 1) == quote && at(k + 2) == quote) { break }
            if units[k] == Unit.newline, !triple, quote != Unit.backtick, !syntax.hash, !syntax.lifetimes { return false }
            k += 1
        }
        guard k < limit else { return false }
        add(.string, start, k, clean: clean)
        i = k + (triple ? 3 : 1)
        return true
    }
}

enum NativeParser {
    static func parse(_ units: [UInt16]) -> ParsedFile {
        let lexer = PlainLexer(units, PlainSyntax())
        lexer.run()
        var file = ParsedFile()
        guard lexer.failure == nil else {
            file.failure = lexer.failure
            return file
        }
        let tokens = lexer.tokens
        var taken = Set<Int>(), branches: [Bool] = [], directives = 0
        for k in tokens.indices where tokens[k].isPunct("#") && (k == 0 || tokens[k - 1].kind == .newline) && k + 1 < tokens.count {
            let name = tokens[k + 1].text
            directives += 1
            switch name {
            case "ifndef":
                var next = k + 2
                while next < tokens.count, tokens[next].kind != .newline { next += 1 }
                let guarded = directives == 1 && next + 2 < tokens.count && tokens[next + 1].isPunct("#") && tokens[next + 2].isWord("define")
                branches.append(!guarded)
            case "if", "ifdef": branches.append(true)
            case "endif": _ = branches.popLast()
            case "include", "import", "include_next":
                guard k + 2 < tokens.count else { continue }
                let target = tokens[k + 2], conditional = branches.contains(true)
                if target.kind == .string {
                    taken.insert(target.range.location)
                    file.references.append(RawReference(range: target.range, text: target.text, form: .include, conditional: conditional))
                } else if target.isPunct("<") {
                    var end = k + 3
                    while end < tokens.count, !tokens[end].isPunct(">"), tokens[end].kind != .newline { end += 1 }
                    guard end < tokens.count, end > k + 3 else { continue }
                    let from = NSMaxRange(target.range), to = tokens[end].range.location
                    file.references.append(RawReference(range: NSRange(location: from, length: to - from), text: lexer.text(from, to), form: .external, conditional: conditional))
                } else {
                    file.references.append(RawReference(range: target.range, text: "", form: .include, conditional: conditional, problem: "マクロで決まる include です"))
                }
            default: continue
            }
        }
        for token in tokens where token.kind == .string && token.clean && !taken.contains(token.range.location) { Mentions.add(token.text, token.range, to: &file) }
        return file
    }
}

final class RubyLexer: LexerBase {
    func run() {
        var pending: [String] = []
        while i < limit {
            let c = units[i]
            if c == Unit.newline {
                add(.newline, i, i + 1)
                i += 1
                for name in pending {
                    while i < limit {
                        let start = i
                        skipLine()
                        let line = text(start, i).trimmingCharacters(in: .whitespaces)
                        i += 1
                        if line == name { break }
                        if i >= limit { return fail("ヒアドキュメントが閉じていません") }
                    }
                }
                pending = []
                if matches("=begin", at: i) {
                    guard let close = find("\n=end", from: i) else { return fail("コメントが閉じていません") }
                    i = close + 5
                    skipLine()
                }
                if matches("__END__", at: i) { i = limit }
                continue
            }
            if Unit.isSpace(c) { i += 1; continue }
            if c == Unit.hash { skipLine(); continue }
            if c == Unit.quote || c == Unit.apostrophe || c == Unit.backtick { guard string(c, c) else { return fail("文字列が閉じていません") }; continue }
            if c == Unit.less, at(i + 1) == Unit.less, let name = heredoc() { pending.append(name); continue }
            if c == 37, !operand {
                var k = i + 1
                if Unit.isLetter(at(k)) { k += 1 }
                let open = at(k)
                let pairs: [UInt16: UInt16] = [Unit.open: Unit.close, Unit.squareOpen: Unit.squareClose, Unit.braceOpen: Unit.braceClose, Unit.less: Unit.greater, 124: 124, Unit.bang: Unit.bang]
                if let close = pairs[open] {
                    i = k
                    guard string(open, close) else { return fail("文字列が閉じていません") }
                    continue
                }
            }
            if c == Unit.slash, !operand {
                guard string(c, c) else { return fail("正規表現が閉じていません") }
                continue
            }
            if c == 63, !operand, Unit.isWord(at(i + 1)) || at(i + 1) == Unit.quote, !Unit.isWord(at(i + 2)) { i += 2; continue }
            if Unit.isWord(c) {
                let start = i
                skipWord()
                add(.word, start, i)
                continue
            }
            add(.punct, i, i + 1)
            i += 1
        }
    }

    private var operand: Bool {
        guard let last = tokens.last else { return false }
        switch last.kind {
        case .word: return !["if", "unless", "when", "and", "or", "not", "return", "puts", "while", "until", "in", "then", "elsif"].contains(last.text)
        case .punct: return [")", "]", "}"].contains(last.text)
        case .newline: return false
        default: return true
        }
    }

    private func heredoc() -> String? {
        var k = i + 2
        if at(k) == Unit.dash || at(k) == 126 { k += 1 }
        let quote = at(k)
        if quote == Unit.quote || quote == Unit.apostrophe {
            var e = k + 1
            while e < limit, units[e] != quote, units[e] != Unit.newline { e += 1 }
            guard at(e) == quote, e > k + 1 else { return nil }
            i = e + 1
            return text(k + 1, e)
        }
        guard at(k) >= 65, at(k) <= 90 else { return nil }
        let start = k
        while Unit.isWord(at(k)) { k += 1 }
        i = k
        return text(start, k)
    }

    private func string(_ open: UInt16, _ close: UInt16) -> Bool {
        let start = i + 1
        var k = start, depth = 1, clean = true
        while k < limit {
            if units[k] == Unit.backslash { clean = false; k += 2; continue }
            if units[k] == Unit.hash, at(k + 1) == Unit.braceOpen, open != Unit.apostrophe {
                clean = false
                var braces = 0
                while k < limit {
                    if units[k] == Unit.braceOpen { braces += 1 } else if units[k] == Unit.braceClose { braces -= 1; if braces == 0 { break } }
                    k += 1
                }
                k += 1
                continue
            }
            if units[k] == close { depth -= 1 } else if units[k] == open { depth += 1 }
            if depth == 0 { break }
            k += 1
        }
        guard k < limit else { return false }
        add(.string, start, k, clean: clean)
        i = k + 1
        return true
    }
}

enum RubyParser {
    static func parse(_ units: [UInt16]) -> ParsedFile {
        let lexer = RubyLexer(units)
        lexer.run()
        var file = ParsedFile()
        guard lexer.failure == nil else {
            file.failure = lexer.failure
            return file
        }
        let tokens = lexer.tokens
        var taken = Set<Int>()
        for k in tokens.indices where tokens[k].kind == .word && (tokens[k].text == "require_relative" || tokens[k].text == "require") {
            guard k == 0 || tokens[k - 1].kind == .newline || tokens[k - 1].kind == .word || tokens[k - 1].isPunct(";") else { continue }
            var next = k + 1
            if next < tokens.count, tokens[next].isPunct("(") { next += 1 }
            guard next < tokens.count, tokens[next].kind != .newline else { continue }
            let token = tokens[next]
            let after = next + 1 < tokens.count ? tokens[next + 1] : nil
            let ends = after == nil || after!.kind == .newline || after!.isPunct(")") || after!.isPunct(";") || after!.isWord("if") || after!.isWord("unless")
            let literal = token.kind == .string && token.clean && ends
            taken.insert(token.range.location)
            file.references.append(RawReference(range: token.range, text: token.kind == .string ? token.text : "",
                                                form: tokens[k].text == "require" ? .require : .include,
                                                conditional: after?.isWord("if") == true || after?.isWord("unless") == true,
                                                problem: literal ? nil : "参照先が実行時に決まります"))
        }
        for token in tokens where token.kind == .string && token.clean && !taken.contains(token.range.location) { Mentions.add(token.text, token.range, to: &file) }
        return file
    }
}

enum DisplayParser {
    static func parse(_ units: [UInt16], ext: String) -> ParsedFile {
        var syntax = PlainSyntax()
        switch ext {
        case "swift": syntax.nested = true; syntax.triple = true; syntax.raw = true
        case "go": syntax.backtick = true
        case "rs": syntax.nested = true; syntax.lifetimes = true; syntax.raw = true
        case "java": syntax.triple = true
        case "kt", "kts": syntax.triple = true; syntax.nested = true
        case "php": syntax.hash = true; syntax.apostrophes = true
        case "lua": syntax.slashes = false; syntax.dashes = true; syntax.apostrophes = true
        default: syntax.slashes = false; syntax.hash = true; syntax.apostrophes = true
        }
        let lexer = PlainLexer(units, syntax)
        lexer.run()
        var file = ParsedFile()
        guard lexer.failure == nil else {
            file.failure = lexer.failure
            return file
        }
        let tokens = lexer.tokens
        var taken = Set<Int>()
        func starts(_ k: Int) -> Bool { k == 0 || tokens[k - 1].kind == .newline || tokens[k - 1].isPunct(";") || tokens[k - 1].isPunct("{") || tokens[k - 1].isPunct("}") }
        func path(_ start: Int, _ separators: Set<String>) -> (text: String, range: NSRange, next: Int)? {
            var k = start, text = ""
            while k < tokens.count, tokens[k].kind == .word || separators.contains(tokens[k].text), tokens[k].kind != .newline {
                text += tokens[k].text
                k += 1
            }
            guard k > start else { return nil }
            return (text, NSRange(location: tokens[start].range.location, length: NSMaxRange(tokens[k - 1].range) - tokens[start].range.location), k)
        }
        func add(_ token: LexToken, _ form: RawReference.Form) {
            taken.insert(token.range.location)
            file.references.append(RawReference(range: token.range, text: token.text, form: form, problem: token.clean ? nil : "参照先が実行時に決まります"))
        }
        var depth = 0
        for k in tokens.indices {
            let token = tokens[k]
            if token.isPunct("{") { depth += 1 } else if token.isPunct("}") { depth -= 1 }
            let next = k + 1 < tokens.count ? tokens[k + 1] : nil
            guard let next else { continue }
            switch ext {
            case "swift", "java", "kt", "kts":
                if token.kind == .word, let c = token.text.utf16.first, c >= 65, c <= 90 { file.used.insert(token.text) }
                if token.isWord("package"), starts(k), let name = path(k + 1, ["."]) { file.package = name.text }
                if token.isWord("import"), starts(k) || (k > 0 && tokens[k - 1].kind == .word), let name = path(next.isWord("static") ? k + 2 : k + 1, [".", "*"]) {
                    file.references.append(RawReference(range: name.range, text: name.text, form: ext == "swift" ? .external : .jvmImport))
                }
                let words: Set<String> = ext == "swift" ? ["class", "struct", "enum", "protocol", "actor", "typealias"] : ["class", "interface", "enum", "object", "record"]
                if depth == 0, token.kind == .word, words.contains(token.text), next.kind == .word, !["func", "var", "let", "class", "init", "subscript"].contains(next.text) {
                    file.declared.append(next.text)
                }
            case "go":
                if token.isWord("package"), starts(k) { file.package = next.text }
                guard token.isWord("import"), starts(k) else { continue }
                if next.isPunct("(") {
                    var j = k + 2
                    while j < tokens.count, !tokens[j].isPunct(")") { if tokens[j].kind == .string { add(tokens[j], .goImport) }; j += 1 }
                } else if next.kind == .string { add(next, .goImport) } else if k + 2 < tokens.count, tokens[k + 2].kind == .string { add(tokens[k + 2], .goImport) }
            case "rs":
                if token.isWord("mod"), next.kind == .word, k + 2 < tokens.count, tokens[k + 2].isPunct(";") { add(next, .rustMod) }
                if token.isWord("use"), k == 0 || !tokens[k - 1].isPunct("."), let name = path(k + 1, [":"]) {
                    file.references.append(RawReference(range: name.range, text: name.text, form: .rustUse))
                }
            case "php":
                guard ["require", "require_once", "include", "include_once"].contains(token.text), token.kind == .word else { continue }
                var j = k + 1, based = false
                while j < tokens.count, tokens[j].isPunct("(") { j += 1 }
                if j + 1 < tokens.count, tokens[j].isWord("__DIR__"), tokens[j + 1].isPunct(".") { based = true; j += 2 }
                guard j < tokens.count else { continue }
                var target = tokens[j]
                if target.kind != .string || (j + 1 < tokens.count && !tokens[j + 1].isPunct(";") && !tokens[j + 1].isPunct(")")) { target.clean = false }
                if based, target.text.hasPrefix("/") { target.text = "." + target.text }
                add(target, .phpInclude)
            case "lua":
                guard token.isWord("require") else { continue }
                if next.kind == .string { add(next, .luaRequire) } else if next.isPunct("("), k + 2 < tokens.count, tokens[k + 2].kind == .string { add(tokens[k + 2], .luaRequire) }
            default:
                guard (token.isWord("source") && next.kind != .newline && !["=", "(", ")"].contains(next.text)) || (token.isPunct(".") && next.range.location > NSMaxRange(token.range)), starts(k) else { continue }
                if next.kind == .string { add(next, .shellSource); continue }
                var end = next.range.location
                while end < units.count, !Unit.isSpace(units[end]), units[end] != 59 { end += 1 }
                let text = lexer.text(next.range.location, end)
                file.references.append(RawReference(range: NSRange(location: next.range.location, length: end - next.range.location), text: text, form: .shellSource,
                                                    problem: text.contains("$") ? "参照先が実行時に決まります" : nil))
            }
        }
        for token in tokens where token.kind == .string && token.clean && !taken.contains(token.range.location) { Mentions.add(token.text, token.range, to: &file) }
        return file
    }
}

enum DependencyParser {
    static let scripts: Set<String> = ["js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx"]
    static let styles: Set<String> = ["css", "scss", "sass", "less"]
    static let native: Set<String> = ["c", "h", "cc", "cpp", "cxx", "hpp", "hh", "hxx", "m", "mm"]
    static let display: Set<String> = ["swift", "go", "rs", "java", "kt", "kts", "php", "lua", "sh", "bash", "zsh"]

    static func isConfig(_ name: String) -> Bool { name == "package.json" || ConfigParser.isScriptConfig(name) }

    static func supports(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return scripts.contains(ext) || styles.contains(ext) || native.contains(ext) || display.contains(ext) || isConfig(name)
            || ["vue", "svelte", "py", "pyi", "html", "htm", "xhtml", "md", "markdown", "rb"].contains(ext)
    }

    static func parse(_ text: String, name: String) -> ParsedFile {
        let units = Array(text.utf16)
        let ext = (name as NSString).pathExtension.lowercased()
        if isConfig(name) { return ConfigParser.parse(units, name: name) }
        if scripts.contains(ext) { return ScriptParser.parse(units, ext: ext) }
        if styles.contains(ext) { return StyleParser.parse(units, ext: ext) }
        if native.contains(ext) { return NativeParser.parse(units) }
        if display.contains(ext) { return DisplayParser.parse(units, ext: ext) }
        switch ext {
        case "vue": return MarkupParser.parse(units, component: true)
        case "svelte": return MarkupParser.parse(units, component: true, svelte: true)
        case "py", "pyi": return PythonParser.parse(units)
        case "html", "htm", "xhtml": return MarkupParser.parse(units)
        case "md", "markdown": return MarkdownParser.parse(units)
        case "rb": return RubyParser.parse(units)
        default: return ParsedFile()
        }
    }
}
