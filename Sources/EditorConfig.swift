import AppKit

struct EditorConfig: Equatable {
    var indentStyle: String?
    var indentSize: Int?
    var endOfLine: LineEnding?
    var charset: TextEncoding?
    var trimTrailingWhitespace: Bool?
    var insertFinalNewline: Bool?

    var indentUnit: String? {
        switch indentStyle {
        case "tab": return "\t"
        case "space": return String(repeating: " ", count: max(indentSize ?? 4, 1))
        default: return nil
        }
    }

    private static var cache: [String: (stamp: Date?, sections: [(glob: String, values: [String: String])], root: Bool)] = [:]

    static func of(_ file: URL) -> EditorConfig {
        var values: [String: String] = [:]
        var directory = file.deletingLastPathComponent().standardizedFileURL
        var chain: [(URL, [(glob: String, values: [String: String])])] = []
        while true {
            let config = directory.appendingPathComponent(".editorconfig")
            if let parsed = parse(config) {
                chain.append((directory, parsed.sections))
                if parsed.root { break }
            }
            let parent = directory.deletingLastPathComponent().standardizedFileURL
            if directory.path == "/" || parent.path == directory.path { break }
            directory = parent
        }
        for (base, sections) in chain.reversed() {
            let relative = String(file.standardizedFileURL.path.dropFirst(base.path.count + (base.path == "/" ? 0 : 1)))
            for section in sections where matches(section.glob, relative) {
                values.merge(section.values) { $1 }
            }
        }
        var config = EditorConfig()
        config.indentStyle = values["indent_style"]
        config.indentSize = values["indent_size"].flatMap(Int.init) ?? values["tab_width"].flatMap(Int.init)
        config.endOfLine = values["end_of_line"].flatMap { LineEnding(rawValue: $0.uppercased()) }
        config.charset = values["charset"].flatMap { name in
            ["utf-8": TextEncoding.utf8, "utf-8-bom": .utf8BOM, "utf-16le": .utf16LE, "utf-16be": .utf16BE, "latin1": .latin1][name]
        }
        config.trimTrailingWhitespace = values["trim_trailing_whitespace"].map { $0 == "true" }
        config.insertFinalNewline = values["insert_final_newline"].map { $0 == "true" }
        return config
    }

    private static func parse(_ url: URL) -> (sections: [(glob: String, values: [String: String])], root: Bool)? {
        let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard stamp != nil else {
            cache[url.path] = nil
            return nil
        }
        if let cached = cache[url.path], cached.stamp == stamp { return (cached.sections, cached.root) }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var sections: [(glob: String, values: [String: String])] = []
        var root = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                sections.append((String(line.dropFirst().dropLast()), [:]))
                continue
            }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard parts.count == 2 else { continue }
            if sections.isEmpty {
                if parts[0] == "root" { root = parts[1] == "true" }
            } else {
                sections[sections.count - 1].values[parts[0]] = parts[1]
            }
        }
        cache[url.path] = (stamp, sections, root)
        return (sections, root)
    }

    static func matches(_ glob: String, _ path: String) -> Bool {
        var pattern = glob
        if !pattern.contains("/") { pattern = "**/" + pattern } else if pattern.hasPrefix("/") { pattern.removeFirst() }
        guard let regex = try? NSRegularExpression(pattern: "^" + regexSource(pattern) + "$") else { return false }
        return regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }

    private static func regexSource(_ glob: String) -> String {
        var out = ""
        var chars = Array(glob)[...]
        var braces = 0
        while let c = chars.popFirst() {
            switch c {
            case "*":
                if chars.first == "*" {
                    chars.removeFirst()
                    if chars.first == "/" {
                        chars.removeFirst()
                        out += "(?:.*/)?"
                    } else {
                        out += ".*"
                    }
                } else {
                    out += "[^/]*"
                }
            case "?": out += "[^/]"
            case "{":
                braces += 1
                out += "(?:"
            case "}" where braces > 0:
                braces -= 1
                out += ")"
            case "," where braces > 0: out += "|"
            case "[":
                var set = "["
                while let next = chars.popFirst(), next != "]" { set.append(next == "!" && set == "[" ? "^" : next) }
                out += set + "]"
            default: out += NSRegularExpression.escapedPattern(for: String(c))
            }
        }
        return out
    }
}

private var indentUnits: [ObjectIdentifier: String] = [:]

extension NSTextView {
    func applyEditorConfig(for file: URL?, root: URL? = nil) {
        indentUnits[ObjectIdentifier(self)] = file.flatMap { ScopedSettings.indentUnit(file: $0, root: root) }
    }

    var editorConfigIndent: String? { indentUnits[ObjectIdentifier(self)] }

    private func edit(_ range: NSRange, _ replacement: String, select: NSRange) {
        guard shouldChangeText(in: range, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        setSelectedRange(select)
        scrollRangeToVisible(select)
    }

    @objc func duplicateLines(_ sender: Any?) {
        let text = string as NSString
        let selected = selectedRange()
        let lines = text.lineRange(for: selected)
        var block = text.substring(with: lines)
        if !block.hasSuffix("\n") { block = "\n" + block }
        edit(NSRange(location: NSMaxRange(lines), length: 0), block,
             select: NSRange(location: selected.location + (block as NSString).length, length: selected.length))
    }

    @objc func moveLinesUp(_ sender: Any?) { moveLines(up: true) }

    @objc func moveLinesDown(_ sender: Any?) { moveLines(up: false) }

    private func moveLines(up: Bool) {
        let text = string as NSString
        let selected = selectedRange()
        let lines = text.lineRange(for: selected)
        if up {
            guard lines.location > 0 else { return }
            let previous = text.lineRange(for: NSRange(location: lines.location - 1, length: 0))
            var moving = text.substring(with: lines), other = text.substring(with: previous)
            if !moving.hasSuffix("\n") {
                moving += "\n"
                other.removeLast()
            }
            edit(NSUnionRange(previous, lines), moving + other,
                 select: NSRange(location: selected.location - previous.length, length: selected.length))
        } else {
            guard NSMaxRange(lines) < text.length else { return }
            let next = text.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0))
            var moving = text.substring(with: lines), other = text.substring(with: next)
            if !other.hasSuffix("\n") {
                other += "\n"
                moving.removeLast()
            }
            edit(NSUnionRange(lines, next), other + moving,
                 select: NSRange(location: selected.location + (other as NSString).length, length: selected.length))
        }
    }

    @objc func joinLines(_ sender: Any?) {
        let text = string as NSString
        let selected = selectedRange()
        var lines = text.lineRange(for: selected)
        if text.substring(with: lines).filter({ $0 == "\n" }).count <= 1 {
            guard NSMaxRange(lines) < text.length else { return }
            lines = NSUnionRange(lines, text.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0)))
        }
        let block = text.substring(with: lines)
        let trailing = block.hasSuffix("\n") ? "\n" : ""
        let body = trailing.isEmpty ? block : String(block.dropLast())
        guard let regex = try? NSRegularExpression(pattern: "[ \\t]*\\n[ \\t]*") else { return }
        let joined = regex.stringByReplacingMatches(in: body, range: NSRange(location: 0, length: (body as NSString).length), withTemplate: " ")
        edit(lines, joined + trailing, select: NSRange(location: lines.location + (joined as NSString).length, length: 0))
    }

    func cleanUpForSave(trim: Bool, finalNewline: Bool) {
        let text = string as NSString
        var ranges: [NSValue] = []
        var replacements: [String] = []
        if trim, let regex = try? NSRegularExpression(pattern: "[ \\t]+$", options: .anchorsMatchLines) {
            for match in regex.matches(in: string, range: NSRange(location: 0, length: text.length)) {
                ranges.append(NSValue(range: match.range))
                replacements.append("")
            }
        }
        if finalNewline, text.length > 0, !string.hasSuffix("\n") {
            ranges.append(NSValue(range: NSRange(location: text.length, length: 0)))
            replacements.append("\n")
        }
        guard !ranges.isEmpty, shouldChangeText(inRanges: ranges, replacementStrings: replacements), let storage = textStorage else { return }
        let selected = selectedRange()
        var removedBefore = 0
        storage.beginEditing()
        for (value, replacement) in zip(ranges, replacements).reversed() {
            storage.replaceCharacters(in: value.rangeValue, with: replacement)
        }
        storage.endEditing()
        for (value, replacement) in zip(ranges, replacements) where value.rangeValue.location < selected.location {
            removedBefore += min(value.rangeValue.length, selected.location - value.rangeValue.location) - (replacement as NSString).length
        }
        didChangeText()
        setSelectedRange(NSRange(location: min(max(selected.location - removedBefore, 0), storage.length), length: 0))
    }

    func cleanUpForSave(file: URL?, root: URL? = nil) {
        cleanUpForSave(trim: ScopedSettings.value(ScopedSettings.trim, file: file, root: root),
                       finalNewline: ScopedSettings.value(ScopedSettings.finalNewline, file: file, root: root))
    }
}
