import AppKit
@testable import FlareStackIDE

final class GitBlamePlugin: NativePlugin {
    let id = GitBlameAddon.pluginID
    func textAddon(for code: CodeEditing) -> TextAddon? { GitBlameAddon(code: code) }
}

struct BlameLine {
    let hash: String
    let author: String
    let time: Date
    let summary: String

    var uncommitted: Bool { hash.allSatisfy { $0 == "0" } }
}

enum GitBlame {
    private static var workerUnavailable = false

    static func lines(_ raw: [Int: [String: Any]]) -> [Int: BlameLine] {
        raw.compactMapValues { item in
            guard let hash = item["hash"] as? String else { return nil }
            return BlameLine(hash: hash, author: item["author"] as? String ?? "", time: Date(timeIntervalSince1970: (item["time"] as? NSNumber)?.doubleValue ?? 0),
                             summary: item["summary"] as? String ?? "")
        }
    }

    static func run(text: String, url: URL, completion: @escaping ([Int: BlameLine]) -> Void) {
        let local = {
            DispatchQueue.global(qos: .utility).async {
                let found = BlameCore.run(text: text, path: url.path).map(lines) ?? [:]
                DispatchQueue.main.async { completion(found) }
            }
        }
        guard !workerUnavailable else { return local() }
        PluginWorker.call(GitBlameAddon.pluginID, ["text": text, "path": url.path]) { result in
            switch result {
            case .success(let value): completion(lines(BlameCore.decode(value)))
            case .failure:
                if PluginGuard.isDisabled(GitBlameAddon.pluginID) { return completion([:]) }
                workerUnavailable = true
                local()
            }
        }
    }
}

private final class BlameLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class GitBlameAddon: NSObject, TextAddon {
    static let pluginID = "git-blame"
    private static let repositoryChanged = PluginEvent.gitChanged
    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        return formatter
    }()

    private weak var code: CodeEditing?
    private let label = BlameLabel(labelWithString: "")
    private var lines: [Int: BlameLine] = [:]
    private var work: DispatchWorkItem?
    private var generation = 0

    init(code: CodeEditing) {
        self.code = code
        super.init()
        label.isHidden = true
        label.lineBreakMode = .byTruncatingTail
        code.textView.addSubview(label)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .settingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(gitChanged), name: Self.repositoryChanged, object: nil)
        schedule(delay: 0)
    }

    @objc private func settingsChanged() {
        if Settings.gitEnabled, lines.isEmpty { schedule(delay: 0) }
        if !Settings.gitEnabled { lines = [:] }
        update()
    }

    @objc private func gitChanged() { schedule(delay: 0) }

    private func schedule(delay: TimeInterval) {
        work?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.load() }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func load() {
        generation += 1
        let token = generation
        guard Settings.gitEnabled, let code, let url = code.fileURL else { return }
        let text = code.textView.string
        guard (text as NSString).length <= Highlighter.limit else { return }
        GitBlame.run(text: text, url: url) { [weak self] found in
            guard let self, token == self.generation else { return }
            self.lines = found
            self.update()
        }
    }

    private func message(_ line: BlameLine) -> String {
        if line.uncommitted { return "未コミット" }
        return "\(line.author), \(Self.relative.localizedString(for: line.time, relativeTo: Date())) • \(line.summary)"
    }

    private func update() {
        guard let textView = code?.textView, let layout = textView.layoutManager else { return }
        label.isHidden = true
        guard !lines.isEmpty else { return }
        let selection = textView.selectedRange()
        let text = textView.codeText
        guard selection.length == 0, selection.location <= text.length else { return }
        let lineRange = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let number = LineIndex.line(of: lineRange.location, in: LineIndex.starts(of: textView)) + 1
        guard let line = lines[number], lineRange.location < text.length else { return }
        var content = lineRange
        while content.length > 0, "\r\n".contains(text.substring(with: NSRange(location: NSMaxRange(content) - 1, length: 1))) { content.length -= 1 }
        let last = max(NSMaxRange(content) - 1, content.location)
        let glyph = layout.glyphIndexForCharacter(at: last)
        guard layout.propertyForGlyph(at: glyph) != .null else { return }
        let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        label.stringValue = message(line)
        label.font = .systemFont(ofSize: max(Settings.fontSize - 1, 9))
        label.textColor = PluginStore.color(Self.pluginID, "textColor") ?? .tertiaryLabelColor
        label.sizeToFit()
        let origin = textView.textContainerOrigin
        let x = origin.x + used.maxX + 24
        if textView.textContainer?.widthTracksTextView == true, x + label.frame.width > textView.bounds.width { return }
        label.frame.origin = NSPoint(x: x, y: origin.y + used.minY + (Settings.lineHeight - label.frame.height) / 2)
        label.isHidden = false
    }

    func selectionChanged() { update() }

    func textChanged() {
        lines = [:]
        label.isHidden = true
        schedule(delay: 1)
    }

    func fileOpened() {
        lines = [:]
        label.isHidden = true
        schedule(delay: 0)
    }

    func detach() {
        work?.cancel()
        generation += 1
        NotificationCenter.default.removeObserver(self)
        label.removeFromSuperview()
    }
}

@_cdecl("flarestack_plugin_load")
public func flarestackPluginLoad() { NativePlugins.register(GitBlamePlugin()) }
