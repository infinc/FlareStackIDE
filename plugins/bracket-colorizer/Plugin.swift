import AppKit
@testable import FlareStackIDE

final class BracketColorizerPlugin: NativePlugin {
    let id = BracketColorizerAddon.pluginID
    func textAddon(for code: CodeEditing) -> TextAddon? { BracketColorizerAddon(code: code) }
}

struct BracketScan {
    struct Bracket {
        let location: Int
        let depth: Int
        var pair: Int?
    }

    private(set) var brackets: [Bracket] = []

    private static let closes: [unichar: unichar] = [41: 40, 93: 91, 125: 123]

    private static func comments(for ext: String) -> (line: [String], block: Bool) {
        switch ext {
        case "py", "pyw", "pyi", "sh", "bash", "zsh", "rb", "yaml", "yml", "toml", "r", "pl", "makefile", "mk", "dockerfile", "conf", "ini", "cfg", "env":
            return (["#"], false)
        case "sql", "lua", "hs":
            return (["--"], ext != "hs")
        case "md", "markdown", "mdown", "mkd", "txt", "csv", "tsv", "":
            return ([], false)
        case "html", "htm", "xml", "svg", "vue", "svelte":
            return ([], true)
        default:
            return (["//"], true)
        }
    }

    init(_ text: NSString, ext: String) {
        let style = Self.comments(for: ext)
        let prose = ["md", "markdown", "mdown", "mkd", "txt", "csv", "tsv", ""].contains(ext)
        let length = text.length
        var chars = [unichar](repeating: 0, count: length)
        chars.withUnsafeMutableBufferPointer { text.getCharacters($0.baseAddress!, range: NSRange(location: 0, length: length)) }
        let lineTokens = style.line.map { Array($0.utf16) }
        let blockOpen = Array("/*".utf16), blockClose = Array("*/".utf16)
        var stack: [(position: Int, char: unichar, slot: Int)] = []
        var i = 0
        func starts(_ units: [unichar], at position: Int) -> Bool {
            guard position + units.count <= length else { return false }
            for k in 0..<units.count where chars[position + k] != units[k] { return false }
            return true
        }
        func lineEnd(from position: Int) -> Int {
            var j = position
            while j < length, chars[j] != 10 { j += 1 }
            return j
        }
        while i < length {
            let c = chars[i]
            if !prose {
                if !lineTokens.isEmpty, lineTokens.contains(where: { $0.first == c && starts($0, at: i) }) {
                    i = lineEnd(from: i)
                    continue
                }
                if style.block, c == 47, starts(blockOpen, at: i) {
                    var j = i + 2
                    while j < length, !starts(blockClose, at: j) { j += 1 }
                    i = j < length ? j + 2 : length
                    continue
                }
                if c == 34 || c == 39 || c == 96 {
                    var j = i + 1
                    var closed = false
                    while j < length {
                        let d = chars[j]
                        if d == 92 { j += 2; continue }
                        if d == c { closed = true; break }
                        if d == 10 && c != 96 { break }
                        j += 1
                    }
                    if closed, ext != "rs" || c != 39 || j - i <= 2 || chars[i + 1] == 92 {
                        i = j + 1
                        continue
                    }
                }
            }
            if c == 40 || c == 91 || c == 123 {
                stack.append((i, c, brackets.count))
                brackets.append(Bracket(location: i, depth: stack.count - 1, pair: nil))
            } else if let open = Self.closes[c] {
                if let top = stack.last, top.char == open {
                    stack.removeLast()
                    brackets.append(Bracket(location: i, depth: stack.count, pair: top.position))
                    brackets[top.slot].pair = i
                } else {
                    brackets.append(Bracket(location: i, depth: stack.count, pair: nil))
                }
            }
            i += 1
        }
    }

    func bracket(at location: Int) -> Bracket? {
        var low = 0, high = brackets.count
        while low < high {
            let mid = (low + high) / 2
            if brackets[mid].location < location { low = mid + 1 } else { high = mid }
        }
        return low < brackets.count && brackets[low].location == location ? brackets[low] : nil
    }
}

final class BracketColorizerAddon: TextAddon, TextDecorating {
    static let pluginID = "bracket-colorizer"
    private weak var code: CodeEditing?
    private var scan: BracketScan?
    private var work: DispatchWorkItem?

    init(code: CodeEditing) {
        self.code = code
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .settingsChanged, object: nil)
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    private var palette: [NSColor] {
        [("color1", NSColor.systemYellow), ("color2", NSColor.systemPurple), ("color3", NSColor.systemBlue)]
            .map { PluginStore.color(Self.pluginID, $0.0) ?? $0.1 }
    }

    @objc private func settingsChanged() { refresh() }

    private func refresh() {
        guard let layout = code?.textView.layoutManager else { return }
        decorate(layout)
    }

    func decorate(_ layout: NSLayoutManager) {
        guard let textView = code?.textView, textView.layoutManager === layout else { return }
        let text = textView.codeText
        guard text.length <= Highlighter.limit, code?.fileURL != nil else {
            scan = nil
            CodeView.setBackgrounds([], owner: Self.pluginID, in: textView)
            return
        }
        let ext = code?.fileURL.map { $0.pathExtension.isEmpty ? $0.lastPathComponent.lowercased() : $0.pathExtension.lowercased() } ?? ""
        let result = BracketScan(text, ext: ext)
        scan = result
        let colors = palette
        let red = PluginStore.setting(Self.pluginID, "unmatched") != "false"
        for bracket in result.brackets {
            let color: NSColor
            if bracket.pair == nil {
                guard red else { continue }
                color = .systemRed
            } else {
                color = colors[bracket.depth % colors.count]
            }
            layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: NSRange(location: bracket.location, length: 1))
        }
        highlightMatch()
    }

    private func highlightMatch() {
        guard let textView = code?.textView else { return }
        let selection = textView.selectedRange()
        var marks: [(range: NSRange, color: NSColor)] = []
        if selection.length == 0, let scan {
            let found = scan.bracket(at: selection.location).flatMap { b in b.pair.map { (b.location, $0) } }
                ?? (selection.location > 0 ? scan.bracket(at: selection.location - 1).flatMap { b in b.pair.map { (b.location, $0) } } : nil)
            if let (a, b) = found {
                let color = (PluginStore.color(Self.pluginID, "matchColor") ?? .systemGray).withAlphaComponent(0.35)
                marks = [(NSRange(location: a, length: 1), color), (NSRange(location: b, length: 1), color)]
            }
        }
        CodeView.setBackgrounds(marks, owner: Self.pluginID, in: textView)
    }

    func selectionChanged() { highlightMatch() }

    func fileOpened() {
        scan = nil
        refresh()
    }

    func textChanged() {
        scan = nil
        work?.cancel()
        let item = DispatchWorkItem { [weak self] in if self?.scan == nil { self?.refresh() } }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: item)
    }

    func detach() {
        work?.cancel()
        NotificationCenter.default.removeObserver(self)
        guard let textView = code?.textView else { return }
        CodeView.setBackgrounds([], owner: Self.pluginID, in: textView)
        if let layout = textView.layoutManager, let scan {
            for bracket in scan.brackets where bracket.location < textView.codeLength {
                layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: bracket.location, length: 1))
            }
        }
        (textView.window?.windowController as? EditorWindowController)?.recolor()
    }
}

@_cdecl("flarestack_plugin_load")
public func flarestackPluginLoad() { NativePlugins.register(BracketColorizerPlugin()) }
