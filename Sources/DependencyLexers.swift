import Foundation

enum DependencyKind: String, CaseIterable, Codable {
    case module, resource, style, link, symbol
}

struct RawReference: Equatable {
    enum Form: Equatable {
        case script
        case url
        case sass
        case include
        case require
        case config
        case pyImport(alias: String?, alone: Bool, top: Bool, statement: NSRange)
        case pyFrom(names: Int, statement: NSRange)
        case pyName(module: String, moduleRange: NSRange, alias: String?, alone: Bool, top: Bool)
        case goImport
        case rustMod
        case rustUse
        case jvmImport
        case phpInclude
        case luaRequire
        case shellSource
        case external
    }

    var range: NSRange
    var text: String
    var form: Form
    var kind: DependencyKind = .module
    var conditional = false
    var problem: String?
}

struct LexToken {
    enum Kind { case word, punct, string, template, number, literal, newline }
    var kind: Kind
    var range: NSRange
    var text: String
    var clean = true
    var conditional = false
    var depth = 0

    func isPunct(_ value: String) -> Bool { kind == .punct && text == value }
    func isWord(_ value: String) -> Bool { kind == .word && text == value }
}

struct ParsedFile {
    var references: [RawReference] = []
    var mentions: [RawReference] = []
    var declared: [String] = []
    var used: Set<String> = []
    var bound: Set<String> = []
    var package = ""
    var failure: String?
}

enum Unit {
    static let newline: UInt16 = 10, carriage: UInt16 = 13, space: UInt16 = 32, tab: UInt16 = 9
    static let quote: UInt16 = 34, apostrophe: UInt16 = 39, backtick: UInt16 = 96, backslash: UInt16 = 92
    static let slash: UInt16 = 47, star: UInt16 = 42, hash: UInt16 = 35, dollar: UInt16 = 36
    static let open: UInt16 = 40, close: UInt16 = 41, braceOpen: UInt16 = 123, braceClose: UInt16 = 125
    static let squareOpen: UInt16 = 91, squareClose: UInt16 = 93, less: UInt16 = 60, greater: UInt16 = 62
    static let dash: UInt16 = 45, bang: UInt16 = 33, equal: UInt16 = 61, underscore: UInt16 = 95, dot: UInt16 = 46

    static func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    static func isLetter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
    static func isWord(_ c: UInt16) -> Bool { isLetter(c) || isDigit(c) || c == underscore || c == dollar || c >= 128 }
    static func isSpace(_ c: UInt16) -> Bool { c == space || (c >= 9 && c <= 13) || c == 0xA0 || c == 0xFEFF }
}

class LexerBase {
    let units: [UInt16]
    let limit: Int
    var i: Int
    var tokens: [LexToken] = []
    var failure: String?

    init(_ units: [UInt16], from: Int = 0, to: Int? = nil) {
        self.units = units
        i = from
        limit = to ?? units.count
    }

    func at(_ index: Int) -> UInt16 { index >= 0 && index < limit ? units[index] : 0 }
    func text(_ from: Int, _ to: Int) -> String { from < to ? String(decoding: units[from..<to], as: UTF16.self) : "" }

    func matches(_ word: String, at index: Int) -> Bool {
        var k = index
        for unit in word.utf16 {
            guard at(k) == unit else { return false }
            k += 1
        }
        return true
    }

    func find(_ word: String, from index: Int) -> Int? {
        guard let first = word.utf16.first else { return nil }
        var k = index
        while k < limit {
            if units[k] == first, matches(word, at: k) { return k }
            k += 1
        }
        return nil
    }

    func fail(_ reason: String) {
        if failure == nil { failure = reason }
        i = limit
    }

    func add(_ kind: LexToken.Kind, _ from: Int, _ to: Int, clean: Bool = true) {
        tokens.append(LexToken(kind: kind, range: NSRange(location: from, length: to - from), text: text(from, to), clean: clean))
    }

    func skipLine() { while i < limit, units[i] != Unit.newline { i += 1 } }

    func skipWord() { while i < limit, Unit.isWord(units[i]) { i += 1 } }
}

final class ScriptLexer: LexerBase {
    private struct Bracket { var char: UInt16; var keyword: String; var conditional: Bool }
    private static let operators: Set<String> = ["return", "typeof", "case", "in", "of", "delete", "void", "throw", "new", "else", "do",
                                                 "instanceof", "yield", "await", "default", "extends"]
    private static let control: Set<String> = ["if", "while", "for", "with", "switch", "catch"]
    private static let branching: Set<String> = ["if", "while", "for", "switch", "catch"]
    private let markup: Bool
    private let typed: Bool
    private var stack: [Bracket] = []
    private var closedKeyword = ""
    private(set) var attributes: [NSRange] = []

    init(_ units: [UInt16], from: Int = 0, to: Int? = nil, markup: Bool, typed: Bool) {
        self.markup = markup
        self.typed = typed
        super.init(units, from: from, to: to)
    }

    func run() {
        if i == 0, at(0) == Unit.hash, at(1) == Unit.bang { skipLine() }
        code(until: nil)
        if failure == nil, !stack.isEmpty { fail("カッコの対応が取れません") }
    }

    private var operandBefore: Bool {
        guard let last = tokens.last else { return false }
        switch last.kind {
        case .word: return !Self.operators.contains(last.text) || (tokens.count > 1 && tokens[tokens.count - 2].isPunct("."))
        case .number, .string, .template, .literal: return true
        case .punct:
            if last.text == ")" { return !Self.control.contains(closedKeyword) || closedKeyword == "catch" }
            if last.text == "+" || last.text == "-", tokens.count > 2 {
                let twin = tokens[tokens.count - 2], before = tokens[tokens.count - 3]
                if twin.isPunct(last.text), twin.range.location + 1 == last.range.location {
                    return (before.kind == .word && !Self.operators.contains(before.text)) || before.isPunct(")") || before.isPunct("]")
                }
            }
            return last.text == "]" || last.text == "}"
        case .newline: return false
        }
    }

    private func push(_ kind: LexToken.Kind, _ from: Int, _ to: Int, clean: Bool = true) {
        let last = tokens.last
        var conditional = stack.last?.conditional ?? false
        if let last {
            if last.isPunct(")"), Self.branching.contains(closedKeyword) { conditional = true }
            if last.isWord("else") || last.isPunct("&&") || last.isPunct("||") || last.isPunct("?") { conditional = true }
        }
        tokens.append(LexToken(kind: kind, range: NSRange(location: from, length: to - from), text: text(from, to),
                               clean: clean, conditional: conditional, depth: stack.count))
    }

    private func code(until end: UInt16?) {
        let base = stack.count
        while i < limit {
            let c = units[i]
            if Unit.isSpace(c) { i += 1; continue }
            if c == Unit.slash, at(i + 1) == Unit.slash { skipLine(); continue }
            if c == Unit.slash, at(i + 1) == Unit.star {
                guard let close = find("*/", from: i + 2) else { return fail("コメントが閉じていません") }
                i = close + 2
                continue
            }
            if Unit.isWord(c), !Unit.isDigit(c) {
                let start = i
                skipWord()
                push(.word, start, i)
                continue
            }
            if Unit.isDigit(c) || (c == Unit.dot && Unit.isDigit(at(i + 1))) {
                let start = i
                while i < limit, Unit.isWord(units[i]) || units[i] == Unit.dot { i += 1 }
                push(.number, start, i)
                continue
            }
            if c == Unit.quote || c == Unit.apostrophe {
                guard string(c) else { return fail("文字列が閉じていません") }
                continue
            }
            if c == Unit.backtick { template(); continue }
            if c == Unit.backslash { return fail("読み取れない文字があります") }
            if c == Unit.slash, !operandBefore, tokens.last?.isPunct("<") != true, regex() { continue }
            if c == Unit.less, markup, !operandBefore, startsElement {
                let start = i
                element()
                if failure == nil { push(.literal, start, start) }
                continue
            }
            if c == Unit.open || c == Unit.braceOpen || c == Unit.squareOpen {
                let last = tokens.last
                var keyword = ""
                var conditional = stack.last?.conditional ?? false
                if c == Unit.open, let last, last.kind == .word { keyword = last.text }
                if c == Unit.open, last?.isWord("await") == true, tokens.count > 1, tokens[tokens.count - 2].isWord("for") { keyword = "for" }
                if let last {
                    if last.isPunct(")"), Self.branching.contains(closedKeyword) { conditional = true }
                    if last.isWord("else") || last.isPunct("&&") || last.isPunct("||") || last.isPunct("?") { conditional = true }
                }
                push(.punct, i, i + 1)
                stack.append(Bracket(char: c, keyword: keyword, conditional: conditional))
                i += 1
                continue
            }
            if c == Unit.close || c == Unit.braceClose || c == Unit.squareClose {
                if c == end, stack.count == base { return }
                let partner = c == Unit.close ? Unit.open : c == Unit.braceClose ? Unit.braceOpen : Unit.squareOpen
                guard stack.count > base, let last = stack.popLast(), last.char == partner else { return fail("カッコの対応が取れません") }
                closedKeyword = c == Unit.close ? last.keyword : ""
                push(.punct, i, i + 1)
                i += 1
                continue
            }
            let length = (c == 38 && at(i + 1) == 38) || (c == 124 && at(i + 1) == 124) || (c == 63 && at(i + 1) == 63) || (c == Unit.equal && at(i + 1) == Unit.greater) || (c == Unit.less && at(i + 1) == Unit.less) ? 2 : 1
            push(.punct, i, i + length)
            i += length
        }
        if end != nil, failure == nil { fail("カッコの対応が取れません") }
    }

    private func string(_ quote: UInt16) -> Bool {
        let start = i + 1
        var k = start, clean = true
        while k < limit, units[k] != quote {
            if units[k] == Unit.newline { return false }
            if units[k] == Unit.backslash {
                clean = false
                k += 1
                if at(k) == Unit.carriage, at(k + 1) == Unit.newline { k += 1 }
            }
            k += 1
        }
        guard k < limit else { return false }
        push(.string, start, k, clean: clean)
        i = k + 1
        return true
    }

    private func template() {
        let start = i + 1
        var k = start
        let index = tokens.count
        push(.template, start, start)
        var clean = true
        while k < limit, units[k] != Unit.backtick {
            if units[k] == Unit.backslash { if clean { tokens[index].text = text(start, k) }; clean = false; k += 2; continue }
            if units[k] == Unit.dollar, at(k + 1) == Unit.braceOpen {
                if clean { tokens[index].text = text(start, k) }
                clean = false
                push(.punct, k, k + 2)
                i = k + 2
                code(until: Unit.braceClose)
                guard failure == nil else { return }
                push(.punct, i, i + 1)
                k = i + 1
                continue
            }
            k += 1
        }
        guard k < limit else { return fail("テンプレート文字列が閉じていません") }
        tokens[index].clean = clean
        tokens[index].range = NSRange(location: start, length: k - start)
        if clean { tokens[index].text = text(start, k) }
        i = k + 1
        if !clean { push(.literal, k, k) }
    }

    private func regex() -> Bool {
        var k = i + 1, inClass = false
        while k < limit, units[k] != Unit.newline {
            if units[k] == Unit.backslash { k += 2; continue }
            if units[k] == Unit.squareOpen { inClass = true } else if units[k] == Unit.squareClose { inClass = false }
            if units[k] == Unit.slash, !inClass {
                let start = i
                i = k + 1
                skipWord()
                push(.literal, start, start)
                return true
            }
            k += 1
        }
        return false
    }

    private var startsElement: Bool {
        let next = at(i + 1)
        if next == Unit.greater { return true }
        guard Unit.isLetter(next) || next == Unit.underscore || next == Unit.dollar else { return false }
        guard typed else { return true }
        var k = i + 1
        while Unit.isWord(at(k)) { k += 1 }
        let name = text(i + 1, k)
        while Unit.isSpace(at(k)) { k += 1 }
        if at(k) == 44 || at(k) == Unit.equal || matches("extends ", at: k) { return false }
        if at(k) == Unit.greater, at(k + 1) == Unit.open { return find("</" + name, from: k) != nil }
        return true
    }

    private func element() {
        i += 1
        while i < limit, Unit.isWord(units[i]) || units[i] == Unit.dot || units[i] == Unit.dash || units[i] == 58 { i += 1 }
        var open = true
        while open {
            guard i < limit else { return fail("タグが閉じていません") }
            let c = units[i]
            if c == Unit.greater { i += 1; open = false; continue }
            if c == Unit.slash, at(i + 1) == Unit.greater { i += 2; return }
            if c == Unit.slash, at(i + 1) == Unit.star {
                guard let close = find("*/", from: i + 2) else { return fail("コメントが閉じていません") }
                i = close + 2
                continue
            }
            if c == Unit.braceOpen { guard expression() else { return }; continue }
            if c == Unit.less {
                var depth = 0
                while i < limit {
                    if units[i] == Unit.less { depth += 1 } else if units[i] == Unit.greater { depth -= 1 }
                    i += 1
                    if depth == 0 { break }
                }
                continue
            }
            if c == Unit.quote || c == Unit.apostrophe {
                let start = i + 1
                var k = start
                while k < limit, units[k] != c { k += 1 }
                guard k < limit else { return fail("属性が閉じていません") }
                attributes.append(NSRange(location: start, length: k - start))
                i = k + 1
                continue
            }
            i += 1
        }
        while i < limit {
            let c = units[i]
            if c == Unit.braceOpen { guard expression() else { return }; continue }
            if c == Unit.less {
                if at(i + 1) == Unit.slash {
                    while i < limit, units[i] != Unit.greater { i += 1 }
                    i += 1
                    return
                }
                element()
                guard failure == nil else { return }
                continue
            }
            i += 1
        }
        fail("タグが閉じていません")
    }

    private func expression() -> Bool {
        push(.punct, i, i + 1)
        i += 1
        code(until: Unit.braceClose)
        guard failure == nil else { return false }
        push(.punct, i, i + 1)
        i += 1
        return true
    }
}

enum ScriptParser {
    static func parse(_ units: [UInt16], from: Int = 0, to: Int? = nil, ext: String) -> ParsedFile {
        let typed = ["ts", "tsx", "mts", "cts"].contains(ext)
        let lexer = ScriptLexer(units, from: from, to: to, markup: !["ts", "mts", "cts"].contains(ext), typed: typed)
        lexer.run()
        var file = ParsedFile()
        guard lexer.failure == nil else {
            file.failure = lexer.failure
            return file
        }
        let tokens = lexer.tokens
        var taken = Set<Int>()

        func literal(_ index: Int) -> Bool { tokens.indices.contains(index) && (tokens[index].kind == .string || tokens[index].kind == .template) }
        func add(_ index: Int, form: RawReference.Form = .script, kind: DependencyKind = .module, conditional: Bool = false) {
            let token = tokens[index]
            guard taken.insert(token.range.location).inserted else { return }
            file.references.append(RawReference(range: token.range, text: token.text, form: form, kind: kind, conditional: conditional,
                                                problem: token.clean ? nil : "参照先が実行時に決まります"))
        }
        func argument(_ open: Int, form: RawReference.Form = .script, kind: DependencyKind = .module) {
            let conditional = tokens[open].conditional || tokens[open - 1].conditional
            let next = open + 1
            guard tokens.indices.contains(next), !tokens[next].isPunct(")") else { return }
            let ends = tokens.indices.contains(next + 1) && (tokens[next + 1].isPunct(")") || tokens[next + 1].isPunct(","))
            if literal(next), ends { return add(next, form: form, kind: kind, conditional: conditional) }
            let hint = literal(next) ? tokens[next].text : ""
            if literal(next) { taken.insert(tokens[next].range.location) }
            file.references.append(RawReference(range: tokens[next].range, text: hint, form: form, kind: kind, conditional: conditional, problem: "参照先が実行時に決まります"))
        }

        let shadowed = tokens.indices.contains { k in
            tokens[k].isWord("require") && k > 0 && (tokens[k - 1].isWord("function") || tokens[k - 1].isWord("let") || tokens[k - 1].isWord("var"))
        }
        var k = 0
        while k < tokens.count {
            defer { k += 1 }
            let token = tokens[k]
            guard token.kind == .word else { continue }
            let member = k > 0 && tokens[k - 1].isPunct(".") && !(k > 1 && tokens[k - 2].isPunct("."))
            let next: LexToken? = k + 1 < tokens.count ? tokens[k + 1] : nil
            guard let next else { continue }
            switch token.text {
            case "import" where !member:
                if next.kind == .string { add(k + 1); continue }
                if next.isPunct("(") { argument(k + 1); continue }
                if next.isPunct(".") || next.isPunct(":") || next.isPunct("=") { continue }
                if let source = clause(tokens, from: k + 1) { add(source) }
            case "export" where !member:
                if let source = clause(tokens, from: k + 1) { add(source) }
            case "require" where !member && !shadowed:
                if next.isPunct("(") { argument(k + 1) }
                if next.isPunct("."), k + 3 < tokens.count, tokens[k + 2].isWord("resolve"), tokens[k + 3].isPunct("(") { argument(k + 3) }
            case "jest", "vi":
                guard !member, next.isPunct("."), k + 3 < tokens.count, tokens[k + 3].isPunct("("),
                      ["mock", "unmock", "doMock", "dontMock", "requireActual", "requireMock", "importActual", "importMock"].contains(tokens[k + 2].text) else { continue }
                argument(k + 3)
            case "Worker", "SharedWorker":
                guard k > 0, tokens[k - 1].isWord("new"), next.isPunct("("), literal(k + 2) else { continue }
                argument(k + 1, form: .url)
            case "importScripts" where !member && next.isPunct("("):
                var index = k + 2
                while literal(index) {
                    add(index, form: .url)
                    index += 2
                }
            case "URL":
                guard k > 0, tokens[k - 1].isWord("new"), next.isPunct("("), literal(k + 2), k + 8 < tokens.count, tokens[k + 3].isPunct(","),
                      tokens[k + 4].isWord("import"), tokens[k + 6].isWord("meta"), tokens[k + 8].isWord("url") else { continue }
                add(k + 2, form: .url, kind: .resource, conditional: next.conditional)
            default: continue
            }
        }
        for token in tokens where (token.kind == .string || token.kind == .template) && token.clean && !taken.contains(token.range.location) {
            Mentions.add(token.text, token.range, to: &file)
        }
        for range in lexer.attributes { Mentions.add(lexer.text(range.location, NSMaxRange(range)), range, to: &file) }
        return file
    }

    private static func clause(_ tokens: [LexToken], from start: Int) -> Int? {
        var k = start, braces = 0
        while k < tokens.count, k - start < 4000 {
            let token = tokens[k]
            if token.isPunct("{") { braces += 1 } else if token.isPunct("}") { braces -= 1 }
            guard braces >= 0 else { return nil }
            if braces == 0, token.isWord("from"), k > start, k + 1 < tokens.count, tokens[k + 1].kind == .string { return k + 1 }
            switch token.kind {
            case .word where braces == 0 && (token.text == "import" || token.text == "export"): return nil
            case .word: break
            case .string where braces > 0: break
            case .punct where ["{", "}", ",", "*"].contains(token.text): break
            default: return nil
            }
            if braces == 0, ["const", "let", "var", "function", "class", "default", "interface", "enum", "async", "namespace", "declare", "abstract"].contains(token.text),
               k + 1 < tokens.count, tokens[k + 1].kind == .word, tokens[k + 1].text != "from" { return nil }
            k += 1
        }
        return nil
    }
}

enum Mentions {
    static func looksLikePath(_ text: String) -> Bool {
        guard text.utf16.count < 300, text.utf16.count > 2, !text.contains("://"), !text.hasPrefix("#"), !text.contains(where: { $0.isWhitespace }) else { return false }
        return text.contains("/") || text.contains(".")
    }

    static func add(_ text: String, _ range: NSRange, to file: inout ParsedFile) {
        guard looksLikePath(text) else { return }
        file.mentions.append(RawReference(range: range, text: text, form: .url, problem: "普通の文字列の中にあります"))
    }

    static func scan(_ units: [UInt16]) -> [RawReference] {
        var file = ParsedFile()
        let stops: Set<UInt16> = [34, 39, 96, 40, 41, 60, 62, 91, 93, 123, 125, 44, 59, 61, 124]
        var start = 0
        for k in 0...units.count {
            guard k == units.count || Unit.isSpace(units[k]) || stops.contains(units[k]) else { continue }
            var end = k
            while end > start, [58, 46].contains(units[end - 1]) { end -= 1 }
            if end > start { add(String(decoding: units[start..<end], as: UTF16.self), NSRange(location: start, length: end - start), to: &file) }
            start = k + 1
        }
        return file.mentions
    }
}

final class PythonLexer: LexerBase {
    struct Statement { var tokens: Range<Int>; var indent: Int; var inline: Bool; var header: [String] }
    private(set) var statements: [Statement] = []
    private(set) var formatted: [String] = []

    func run() {
        var depth: [UInt16] = []
        var lineStart = true, indent = 0
        var begin = 0, inline = false
        var blocks: [(indent: Int, keyword: String)] = []

        func close() {
            if begin < tokens.count {
                if !inline { while let last = blocks.last, last.indent >= indent { blocks.removeLast() } }
                let header = blocks.map(\.keyword)
                statements.append(Statement(tokens: begin..<tokens.count, indent: indent, inline: inline, header: header))
            }
            begin = tokens.count
        }
        while i < limit {
            if lineStart, depth.isEmpty {
                indent = 0
                while at(i) == Unit.space || at(i) == Unit.tab || at(i) == 12 || at(i) == 0xFEFF {
                    if at(i) == Unit.tab { indent = (indent / 8 + 1) * 8 } else if at(i) == Unit.space { indent += 1 }
                    i += 1
                }
                lineStart = false
                guard i < limit else { break }
            }
            let c = units[i]
            if c == Unit.newline {
                i += 1
                if depth.isEmpty { close(); inline = false; lineStart = true }
                continue
            }
            if Unit.isSpace(c) { i += 1; continue }
            if c == Unit.hash { skipLine(); continue }
            if c == Unit.backslash {
                i += 1
                if at(i) == Unit.carriage { i += 1 }
                guard at(i) == Unit.newline else { return fail("読み取れない文字があります") }
                i += 1
                continue
            }
            if c == Unit.quote || c == Unit.apostrophe { guard string(prefix: "") else { return fail("文字列が閉じていません") }; continue }
            if Unit.isWord(c), !Unit.isDigit(c) {
                let start = i
                skipWord()
                let word = text(start, i)
                if at(i) == Unit.quote || at(i) == Unit.apostrophe, word.count <= 2, word.lowercased().allSatisfy({ "rbuft".contains($0) }) {
                    guard string(prefix: word.lowercased()) else { return fail("文字列が閉じていません") }
                    continue
                }
                add(.word, start, i)
                continue
            }
            if Unit.isDigit(c) || (c == Unit.dot && Unit.isDigit(at(i + 1))) {
                let start = i
                while i < limit, Unit.isWord(units[i]) || units[i] == Unit.dot { i += 1 }
                add(.number, start, i)
                continue
            }
            if c == 59, depth.isEmpty { i += 1; close(); inline = true; continue }
            if c == Unit.open || c == Unit.braceOpen || c == Unit.squareOpen { depth.append(c) }
            if c == Unit.close || c == Unit.braceClose || c == Unit.squareClose {
                let partner = c == Unit.close ? Unit.open : c == Unit.braceClose ? Unit.braceOpen : Unit.squareOpen
                guard depth.popLast() == partner else { return fail("カッコの対応が取れません") }
            }
            add(.punct, i, i + 1)
            i += 1
            if c == 58, depth.isEmpty, at(i) != Unit.equal, begin < tokens.count, let first = tokens[begin..<tokens.count].first, first.kind == .word,
               ["if", "elif", "else", "try", "except", "finally", "for", "while", "with", "def", "class", "async", "match", "case"].contains(first.text),
               !openLambda(begin) {
                let keyword = first.text == "async" && begin + 1 < tokens.count ? tokens[begin + 1].text : first.text
                let level = indent
                close()
                blocks.append((level, keyword))
                inline = true
            }
        }
        guard failure == nil else { return }
        guard depth.isEmpty else { return fail("カッコの対応が取れません") }
        close()
    }

    private func openLambda(_ begin: Int) -> Bool {
        var open = 0
        for k in begin..<tokens.count {
            if tokens[k].isWord("lambda") { open += 1 } else if tokens[k].isPunct(":"), open > 0 {
                open -= 1
                if k == tokens.count - 1 { return true }
            }
        }
        return false
    }

    private func string(prefix: String) -> Bool {
        let quote = units[i]
        let triple = at(i + 1) == quote && at(i + 2) == quote
        let start = i + (triple ? 3 : 1)
        var k = start, clean = true
        while k < limit {
            if units[k] == Unit.backslash { clean = false; k += 2; continue }
            if !triple, units[k] == Unit.newline { return false }
            if units[k] == quote, !triple || (at(k + 1) == quote && at(k + 2) == quote) { break }
            k += 1
        }
        guard k < limit else { return false }
        if prefix.contains("f") || prefix.contains("t") {
            formatted.append(text(start, k))
            clean = false
        }
        add(.string, start, k, clean: clean)
        i = k + (triple ? 3 : 1)
        return true
    }
}

enum PythonParser {
    static func parse(_ units: [UInt16]) -> ParsedFile {
        let lexer = PythonLexer(units)
        lexer.run()
        var file = ParsedFile()
        guard lexer.failure == nil else {
            file.failure = lexer.failure
            return file
        }
        let tokens = lexer.tokens
        for statement in lexer.statements {
            let list = Array(tokens[statement.tokens])
            guard let first = list.first, let last = list.last else { continue }
            let whole = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
            let top = statement.indent == 0 && statement.header.isEmpty && !statement.inline
            let conditional = statement.header.contains { ["if", "elif", "else", "try", "except", "finally", "for", "while", "match", "case"].contains($0) }

            func dotted(_ start: Int) -> (text: String, range: NSRange, next: Int)? {
                var k = start, text = ""
                while k < list.count, list[k].isPunct(".") { text += "."; k += 1 }
                var word = true
                while k < list.count {
                    if word, list[k].kind == .word, list[k].text != "import" { text += list[k].text; word = false; k += 1 }
                    else if !word, list[k].isPunct(".") { text += "."; word = true; k += 1 }
                    else { break }
                }
                guard k > start else { return nil }
                let from = list[start].range.location
                return (text, NSRange(location: from, length: NSMaxRange(list[k - 1].range) - from), k)
            }

            if first.isWord("import") {
                var k = 1
                var items: [(text: String, range: NSRange, alias: String?)] = []
                while let name = dotted(k) {
                    k = name.next
                    var alias: String?
                    if k + 1 < list.count, list[k].isWord("as") { alias = list[k + 1].text; k += 2 }
                    items.append((name.text, name.range, alias))
                    guard k < list.count, list[k].isPunct(",") else { break }
                    k += 1
                }
                for item in items {
                    file.bound.insert(item.alias ?? item.text.components(separatedBy: ".")[0])
                    file.references.append(RawReference(range: item.range, text: item.text,
                                                        form: .pyImport(alias: item.alias, alone: items.count == 1, top: top, statement: whole), conditional: conditional))
                }
            } else if first.isWord("from"), let module = dotted(1), module.next < list.count, list[module.next].isWord("import") {
                var k = module.next + 1
                var items: [(text: String, range: NSRange, alias: String?)] = []
                while k < list.count {
                    if list[k].isPunct("(") || list[k].isPunct(")") || list[k].isPunct(",") { k += 1; continue }
                    let name = list[k]
                    var alias: String?
                    k += 1
                    if k + 1 < list.count, list[k].isWord("as") { alias = list[k + 1].text; k += 2 }
                    items.append((name.text, name.range, alias))
                }
                file.references.append(RawReference(range: module.range, text: module.text, form: .pyFrom(names: items.count, statement: whole), conditional: conditional))
                for item in items where item.text != "*" {
                    if item.alias != nil || module.text != "." { file.bound.insert(item.alias ?? item.text) }
                    file.references.append(RawReference(range: item.range, text: item.text,
                                                        form: .pyName(module: module.text, moduleRange: module.range, alias: item.alias, alone: items.count == 1, top: top),
                                                        conditional: conditional))
                }
            } else {
                if (first.isWord("def") || first.isWord("class")), list.count > 1, statement.indent == 0 { file.bound.insert(list[1].text) }
                if first.isWord("async"), list.count > 2, statement.indent == 0 { file.bound.insert(list[2].text) }
                if statement.indent == 0, first.kind == .word, list.count > 1, list[1].isPunct("=") || list[1].isPunct(":") || list[1].isPunct(",") { file.bound.insert(first.text) }
                for k in list.indices where list[k].kind == .word && ["import_module", "__import__"].contains(list[k].text) && k + 2 < list.count && list[k + 1].isPunct("(") {
                    let argument = list[k + 2]
                    file.references.append(RawReference(range: argument.range, text: argument.kind == .string ? argument.text : "",
                                                        form: .pyFrom(names: 0, statement: whole), conditional: conditional, problem: "参照先が実行時に決まります"))
                }
            }
        }
        for token in tokens where token.kind == .string && token.clean { Mentions.add(token.text, token.range, to: &file) }
        return file
    }
}
