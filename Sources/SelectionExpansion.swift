import AppKit
import ObjectiveC

enum SelectionExpansion {
    private static let pairs: [(open: unichar, close: unichar)] = [(40, 41), (91, 93), (123, 125)]
    private static let quotes: Set<unichar> = [34, 39, 96]
    private static let limit = 200_000

    static func expand(_ text: NSString, from selection: NSRange) -> NSRange? {
        candidates(text, selection).filter { contains($0, selection) && $0.length > selection.length }
            .min { ($0.length, $0.location) < ($1.length, $1.location) }
    }

    static func candidates(_ text: NSString, _ selection: NSRange) -> [NSRange] {
        guard selection.location + selection.length <= text.length else { return [] }
        var found: [NSRange] = []
        if let word = word(text, selection) { found.append(word) }
        found += brackets(text, selection)
        found += quotePairs(text, selection)
        found += lines(text, selection)
        found += indentBlock(text, selection)
        found.append(NSRange(location: 0, length: text.length))
        return found
    }

    private static func contains(_ outer: NSRange, _ inner: NSRange) -> Bool {
        outer.location <= inner.location && NSMaxRange(outer) >= NSMaxRange(inner)
    }

    private static func isWord(_ unit: unichar) -> Bool {
        unit == 95 || (unit < 128 ? (unit >= 48 && unit <= 57) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122)
                       : CharacterSet.alphanumerics.contains(UnicodeScalar(unit) ?? " "))
    }

    private static func word(_ text: NSString, _ selection: NSRange) -> NSRange? {
        guard selection.length == 0 || !text.substring(with: selection).contains(where: { $0.isNewline }) else { return nil }
        var start = selection.location
        var end = NSMaxRange(selection)
        while start > 0, isWord(text.character(at: start - 1)) { start -= 1 }
        while end < text.length, isWord(text.character(at: end)) { end += 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    private static func brackets(_ text: NSString, _ selection: NSRange) -> [NSRange] {
        var result: [NSRange] = []
        var depth = [Int](repeating: 0, count: pairs.count)
        var index = selection.location - 1
        let floor = max(0, selection.location - limit)
        while index >= floor {
            let unit = text.character(at: index)
            if let kind = pairs.firstIndex(where: { $0.close == unit }) {
                depth[kind] += 1
            } else if let kind = pairs.firstIndex(where: { $0.open == unit }) {
                if depth[kind] > 0 {
                    depth[kind] -= 1
                } else if let close = matching(text, open: index, kind: kind, after: NSMaxRange(selection)) {
                    result.append(NSRange(location: index + 1, length: close - index - 1))
                    result.append(NSRange(location: index, length: close - index + 1))
                }
            }
            index -= 1
        }
        return result
    }

    private static func matching(_ text: NSString, open: Int, kind: Int, after: Int) -> Int? {
        var index = after
        var level = 0
        let ceiling = min(text.length, after + limit)
        while index < ceiling {
            let unit = text.character(at: index)
            if unit == pairs[kind].open {
                level += 1
            } else if unit == pairs[kind].close {
                if level == 0 { return index }
                level -= 1
            }
            index += 1
        }
        return nil
    }

    private static func quotePairs(_ text: NSString, _ selection: NSRange) -> [NSRange] {
        let line = text.lineRange(for: selection)
        guard NSMaxRange(selection) <= NSMaxRange(line) else { return [] }
        var open: [unichar: Int] = [:]
        var result: [NSRange] = []
        var index = line.location
        while index < NSMaxRange(line) {
            let unit = text.character(at: index)
            if unit == 92 {
                index += 2
                continue
            }
            if quotes.contains(unit) {
                if let start = open.removeValue(forKey: unit) {
                    result.append(NSRange(location: start + 1, length: index - start - 1))
                    result.append(NSRange(location: start, length: index - start + 1))
                } else if open.isEmpty {
                    open[unit] = index
                }
            }
            index += 1
        }
        return result
    }

    private static func lines(_ text: NSString, _ selection: NSRange) -> [NSRange] {
        let full = text.lineRange(for: selection)
        var content = full
        while content.length > 0, text.character(at: NSMaxRange(content) - 1) == 10 || text.character(at: NSMaxRange(content) - 1) == 13 {
            content.length -= 1
        }
        while content.length > 0, [32, 9].contains(text.character(at: content.location)) {
            content.location += 1
            content.length -= 1
        }
        return [content, full]
    }

    private static func indent(_ text: NSString, _ line: NSRange) -> Int? {
        var count = 0
        var index = line.location
        while index < NSMaxRange(line) {
            let unit = text.character(at: index)
            if unit == 32 || unit == 9 {
                count += 1
            } else if unit == 10 || unit == 13 {
                return nil
            } else {
                return count
            }
            index += 1
        }
        return nil
    }

    private static func indentBlock(_ text: NSString, _ selection: NSRange) -> [NSRange] {
        let first = text.lineRange(for: NSRange(location: selection.location, length: 0))
        guard let base = indent(text, first), base > 0 else { return [] }
        var start = first.location
        var end = NSMaxRange(first)
        var probe = start
        while probe > 0 {
            let line = text.lineRange(for: NSRange(location: probe - 1, length: 0))
            if let level = indent(text, line), level < base { break }
            if indent(text, line) != nil { start = line.location }
            probe = line.location
        }
        probe = end
        while probe < text.length {
            let line = text.lineRange(for: NSRange(location: probe, length: 0))
            if let level = indent(text, line), level < base { break }
            if indent(text, line) != nil { end = NSMaxRange(line) }
            probe = NSMaxRange(line)
        }
        return [NSRange(location: start, length: end - start)]
    }
}

private var expansionKey: UInt8 = 0

private final class ExpansionState {
    var stack: [NSRange] = []
    var last = NSRange(location: NSNotFound, length: 0)
}

extension NSTextView {
    private var expansion: ExpansionState {
        if let state = objc_getAssociatedObject(self, &expansionKey) as? ExpansionState { return state }
        let state = ExpansionState()
        objc_setAssociatedObject(self, &expansionKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }

    func expandSelection() {
        let state = expansion
        let current = selectedRange()
        if current != state.last { state.stack = [] }
        guard let next = SelectionExpansion.expand(string as NSString, from: current) else { return }
        state.stack.append(current)
        state.last = next
        setSelectedRange(next)
        scrollRangeToVisible(next)
    }

    func shrinkSelection() {
        let state = expansion
        guard selectedRange() == state.last, let previous = state.stack.popLast() else { return }
        state.last = previous
        setSelectedRange(previous)
        scrollRangeToVisible(previous)
    }
}
