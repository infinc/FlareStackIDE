import Foundation

enum WordFinder {
    private static let word = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_$"))

    private static func isWord(_ unit: unichar) -> Bool { UnicodeScalar(unit).map(word.contains) ?? false }

    static func word(in text: NSString, at index: Int) -> String? {
        var start = min(index, text.length), end = start
        while start > 0, isWord(text.character(at: start - 1)) { start -= 1 }
        while end < text.length, isWord(text.character(at: end)) { end += 1 }
        return end > start ? text.substring(with: NSRange(location: start, length: end - start)) : nil
    }

    static func ranges(of target: String, in text: NSString) -> [NSRange] {
        var result: [NSRange] = []
        var position = 0
        while position < text.length {
            let found = text.range(of: target, options: .literal, range: NSRange(location: position, length: text.length - position))
            guard found.location != NSNotFound else { break }
            let before = found.location == 0 || !isWord(text.character(at: found.location - 1))
            let after = NSMaxRange(found) == text.length || !isWord(text.character(at: NSMaxRange(found)))
            if before && after { result.append(found) }
            position = NSMaxRange(found)
        }
        return result
    }
}

private let pluginID = "word-highlight"
private let textLimit = 400_000
private var active = false

private func clear() {
    guard active else { return }
    active = false
    Host.setRangeMarks([], color: "#6E9EFF", publishLines: true)
}

private func selectionChanged(_ info: [String: Any]) {
    guard info["mouse"] as? Bool == true, (info["length"] as? NSNumber)?.intValue == 0,
          let location = (info["location"] as? NSNumber)?.intValue, let string = Host.currentText else { return clear() }
    let text = string as NSString
    guard text.length <= textLimit, let target = WordFinder.word(in: text, at: location) else { return clear() }
    let ranges = WordFinder.ranges(of: target, in: text)
    let color = Host.setting(pluginID, "highlightColor").flatMap { $0.isEmpty ? nil : $0 } ?? "#6E9EFF"
    active = true
    Host.setRangeMarks(ranges.map { ($0.location, $0.length) }, color: color, alpha: 0.3, publishLines: true)
}

@_cdecl("flarestack_plugin_load_c")
public func flarestackPluginLoadC(_ hostVersion: Int32) -> Int32 {
    guard hostVersion >= 4 else { return 1 }
    Host.onEvent("selection_changed") { _, json in
        guard let json else { return }
        selectionChanged(WorkerJSON.decode(json))
    }
    Host.onEvent("text_changed") { _, _ in clear() }
    Host.onEvent("file_opened") { _, _ in clear() }
    return 0
}
