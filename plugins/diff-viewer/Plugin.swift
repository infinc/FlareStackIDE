import AppKit
@testable import FlareStackIDE

final class DiffViewerPlugin: NativePlugin {
    let id = "diff-viewer"
    func windowAddon(for editor: EditorWindowController) -> WindowAddon? { DiffViewerAddon(editor: editor) }
}

enum DiffBase: Equatable {
    case head, index, commit(String)

    var title: String {
        switch self {
        case .head: return "HEAD"
        case .index: return L("ステージ")
        case .commit(let hash): return String(hash.prefix(8))
        }
    }

    func spec(_ path: String) -> String {
        switch self {
        case .head: return "HEAD:" + path
        case .index: return ":" + path
        case .commit(let hash): return hash + ":" + path
        }
    }
}

final class DiffViewerAddon: NSObject, WindowAddon, CommandProviding {
    private weak var editor: EditorWindowController?
    private var window: DiffWindow?
    private var work: DispatchWorkItem?

    init(editor: EditorWindowController) {
        self.editor = editor
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: PluginEvent.gitChanged, object: nil)
    }

    var commands: [PaletteCommand] {
        guard editor?.fileURL != nil else { return [] }
        return [
            PaletteCommand(id: "diff.head", title: "Diff: HEAD と比較") { [weak self] in self?.show(.head) },
            PaletteCommand(id: "diff.index", title: "Diff: ステージと比較") { [weak self] in self?.show(.index) },
            PaletteCommand(id: "diff.commit", title: "Diff: コミットを選んで比較…") { [weak self] in self?.chooseCommit() },
        ]
    }

    private func root(of url: URL) -> URL? {
        Git.run(["rev-parse", "--show-toplevel"], in: url.deletingLastPathComponent())
            .map { URL(fileURLWithPath: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func chooseCommit() {
        guard let editor, let url = editor.fileURL, let root = root(of: url) else { return }
        let log = Git.run(["log", "-n", "30", "--format=%H%x09%h %ad %s", "--date=short", "--", url.path], in: root) ?? ""
        let entries = log.split(separator: "\n").compactMap { line -> (String, String)? in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        guard !entries.isEmpty else { _ = Toasts.post("このファイルのコミットがありません", in: editor.window); return }
        let menu = NSMenu()
        for (hash, title) in entries {
            let item = ClosureMenuItem(title: title) { [weak self] in self?.show(.commit(hash)) }
            menu.addItem(item)
        }
        let view = editor.textView
        let caret = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
        let point = view.window?.convertPoint(fromScreen: NSPoint(x: caret.minX, y: caret.minY)) ?? .zero
        menu.popUp(positioning: nil, at: view.convert(point, from: nil), in: view)
    }

    private func show(_ base: DiffBase) {
        guard let editor, let url = editor.fileURL else { return }
        guard let root = root(of: url) else { _ = Toasts.post("Git の管理下にないファイルです", in: editor.window); return }
        let window = self.window ?? DiffWindow()
        self.window = window
        window.onClose = { [weak self] in self?.window = nil }
        window.configure(url: url, root: root, base: base)
        refresh()
        window.showWindow(nil)
    }

    @objc private func refresh() {
        guard let window, let editor else { return }
        let text = editor.fileURL == window.url ? editor.textView.string : nil
        window.reload(current: text)
    }

    func textChanged() {
        guard window != nil else { return }
        work?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.refresh() }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    func detach() {
        work?.cancel()
        NotificationCenter.default.removeObserver(self)
        window?.close()
        window = nil
    }
}

final class DiffWindow: NSWindowController, NSWindowDelegate {
    private(set) var url: URL?
    private var root: URL?
    private var base = DiffBase.head
    var onClose: (() -> Void)?
    private let left = DiffWindow.makeText()
    private let right = DiffWindow.makeText()
    private let split = NSSplitView()
    private let mode = NSSegmentedControl(labels: ["左右", "インライン"], trackingMode: .selectOne, target: nil, action: nil)
    private let summary = NSTextField(labelWithString: "")
    private var syncing = false

    private static func makeText() -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasHorizontalScroller = true
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isRichText = true
            text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.textContainer?.widthTracksTextView = false
            text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            text.isHorizontallyResizable = true
        }
        return scroll
    }

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.delegate = self
        window.center()
        mode.selectedSegment = UserDefaults.standard.integer(forKey: "Plugin.diff-viewer.Mode")
        mode.target = self
        mode.action = #selector(modeChanged)
        summary.textColor = .secondaryLabelColor
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        let bar = NSStackView(views: [mode, summary])
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let stack = NSStackView(views: [bar, split])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        split.translatesAutoresizingMaskIntoConstraints = false
        split.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        window.contentView = stack
        for scroll in [left, right] {
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        }
        applyMode()
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(url: URL, root: URL, base: DiffBase) {
        self.url = url
        self.root = root
        self.base = base
        window?.title = "\(url.lastPathComponent) — \(base.title) ↔ \(L("作業中"))"
    }

    func reload(current: String?) {
        guard let url, let root else { return }
        let path = String(url.standardizedFileURL.resolvingSymlinksInPath().path.dropFirst(root.resolvingSymlinksInPath().path.count + 1))
        let old = Git.run(["show", base.spec(path)], in: root) ?? ""
        let new = current ?? (TextFile.read(url)?.text ?? "")
        let rows = DiffModel.rows(old: old, new: new)
        let added = rows.filter { $0.new != nil && $0.kind != .same }.count
        let removed = rows.filter { $0.old != nil && $0.kind != .same }.count
        summary.stringValue = rows.allSatisfy { $0.kind == .same } ? L("差分はありません") : "+\(added)  −\(removed)"
        if mode.selectedSegment == 0 {
            set(left, rows.map { row in (row.old.map { String(format: "%5d  ", $0.number) + $0.text } ?? "", color(row.kind, side: .removed, present: row.old != nil)) })
            set(right, rows.map { row in (row.new.map { String(format: "%5d  ", $0.number) + $0.text } ?? "", color(row.kind, side: .added, present: row.new != nil)) })
        } else {
            set(left, DiffModel.unified(rows).map { line in ("\(line.prefix) \(line.text)", color(line.kind, side: line.kind, present: true)) })
        }
    }

    private func color(_ kind: DiffRow.Kind, side: DiffRow.Kind, present: Bool) -> NSColor? {
        guard kind != .same else { return nil }
        guard present else { return NSColor.quaternaryLabelColor.withAlphaComponent(0.08) }
        return side == .removed ? NSColor.systemRed.withAlphaComponent(0.16) : NSColor.systemGreen.withAlphaComponent(0.16)
    }

    private func set(_ scroll: NSScrollView, _ lines: [(String, NSColor?)]) {
        guard let text = scroll.documentView as? NSTextView else { return }
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let result = NSMutableAttributedString()
        for (line, background) in lines {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.textColor]
            if let background { attributes[.backgroundColor] = background }
            result.append(NSAttributedString(string: line + "\n", attributes: attributes))
        }
        let origin = scroll.contentView.bounds.origin
        text.textStorage?.setAttributedString(result)
        scroll.contentView.scroll(to: origin)
    }

    @objc private func modeChanged() {
        UserDefaults.standard.set(mode.selectedSegment, forKey: "Plugin.diff-viewer.Mode")
        applyMode()
        NotificationCenter.default.post(name: PluginEvent.gitChanged, object: nil)
    }

    private func applyMode() { right.isHidden = mode.selectedSegment != 0 }

    @objc private func scrolled(_ notification: Notification) {
        guard !syncing, let source = notification.object as? NSClipView, !right.isHidden else { return }
        syncing = true
        let other = source === left.contentView ? right : left
        other.contentView.scroll(to: NSPoint(x: other.contentView.bounds.minX, y: source.bounds.minY))
        other.reflectScrolledClipView(other.contentView)
        syncing = false
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        onClose?()
    }
}

@_cdecl("flarestack_plugin_load")
public func flarestackPluginLoad() { NativePlugins.register(DiffViewerPlugin()) }
