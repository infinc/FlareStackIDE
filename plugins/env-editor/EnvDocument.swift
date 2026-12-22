import Foundation

struct EnvEntry: Equatable {
    var key: String
    var value: String
    var comment: String
    var exported = false
    var quote: Character?
    var isComment = false
    var source: String?
    var raw: String?

    var isVariable: Bool { !isComment }

    static func comment(_ line: String) -> EnvEntry { EnvEntry(key: "", value: "", comment: "", isComment: true, source: line) }
}

struct EnvDocument {
    var entries: [EnvEntry]
    var trailingNewline: Bool

    init(text: String) {
        trailingNewline = text.hasSuffix("\n") || text.isEmpty
        var lines = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") { lines.removeLast() }
        if text.isEmpty { lines = [] }
        entries = lines.map { line in
            var entry = Self.parse(line)
            entry.source = line
            return entry
        }
    }

    private static let keyPattern = try! NSRegularExpression(pattern: #"^[ \t]*(export[ \t]+)?([A-Za-z_][A-Za-z0-9_.\-]*)[ \t]*=[ \t]*(.*)$"#)

    static func parse(_ line: String) -> EnvEntry {
        let ns = line as NSString
        guard let match = keyPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return .comment(line) }
        let key = ns.substring(with: match.range(at: 2))
        let exported = match.range(at: 1).location != NSNotFound
        let rest = ns.substring(with: match.range(at: 3))
        if let first = rest.first, first == "\"" || first == "'" || first == "`" {
            var value = ""
            var raw = ""
            var escaped = false
            var index = rest.index(after: rest.startIndex)
            while index < rest.endIndex {
                let c = rest[index]
                if escaped {
                    value += decoded(c)
                    escaped = false
                } else if c == "\\" && first == "\"" {
                    escaped = true
                } else if c == first {
                    let after = rest[rest.index(after: index)...].trimmingCharacters(in: .whitespaces)
                    let comment = after.hasPrefix("#") ? String(after.dropFirst()).trimmingCharacters(in: .whitespaces) : ""
                    guard after.isEmpty || after.hasPrefix("#") else { return .comment(line) }
                    return EnvEntry(key: key, value: value, comment: comment, exported: exported, quote: first, raw: raw)
                } else {
                    value.append(c)
                }
                raw.append(c)
                index = rest.index(after: index)
            }
            return .comment(line)
        }
        var value = rest
        var comment = ""
        if let hash = rest.range(of: " #") ?? rest.range(of: "\t#") {
            value = String(rest[..<hash.lowerBound])
            comment = String(rest[hash.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else if rest.hasPrefix("#") {
            value = ""
            comment = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return EnvEntry(key: key, value: value.trimmingCharacters(in: .whitespaces), comment: comment, exported: exported)
    }

    private static func decoded(_ escaped: Character) -> String {
        switch escaped {
        case "n": return "\n"
        case "\"", "\\": return String(escaped)
        default: return "\\" + String(escaped)
        }
    }

    private static func escape(_ value: String, original: String) -> String {
        var pieces: [(raw: String, value: String)] = []
        var escaped = false
        for c in original {
            if escaped {
                pieces.append(("\\" + String(c), decoded(c)))
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else {
                pieces.append((String(c), String(c)))
            }
        }
        var rest = Substring(value), head = "", tail = ""
        var kept = pieces[...]
        while let piece = kept.first, rest.hasPrefix(piece.value) {
            head += piece.raw
            rest = rest.dropFirst(piece.value.count)
            kept.removeFirst()
        }
        while let piece = kept.last, rest.hasSuffix(piece.value) {
            tail = piece.raw + tail
            rest = rest.dropLast(piece.value.count)
            kept.removeLast()
        }
        let middle = rest.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return head + middle + tail
    }

    static func line(_ entry: EnvEntry) -> String {
        if let source = entry.source { return source }
        var value = entry.value
        var quote = entry.quote
        if quote == nil, value.contains(where: { " #\"'\n\t".contains($0) }) || value != value.trimmingCharacters(in: .whitespaces) {
            quote = "\""
        }
        if quote == "\"" {
            value = escape(value, original: entry.quote == "\"" ? entry.raw ?? "" : "")
        } else if let quote, value.contains(quote) {
            var requoted = entry
            requoted.quote = "\""
            requoted.raw = nil
            return line(requoted)
        }
        let body = quote.map { "\($0)\(value)\($0)" } ?? value
        let comment = entry.comment.isEmpty ? "" : " # " + entry.comment
        return (entry.exported ? "export " : "") + entry.key + "=" + body + comment
    }

    var text: String {
        let lines = entries.map(Self.line)
        guard !lines.isEmpty else { return "" }
        return lines.joined(separator: "\n") + (trailingNewline ? "\n" : "")
    }

    var duplicateKeys: Set<String> {
        var seen = Set<String>(), duplicates = Set<String>()
        for entry in entries where entry.isVariable && !seen.insert(entry.key).inserted { duplicates.insert(entry.key) }
        return duplicates
    }
}
