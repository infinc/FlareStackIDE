import AppKit

extension HostAPI {
    typealias EventCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void

    enum Placement { case strip, top }

    struct Button {
        let plugin: String
        let id: String
        let symbol: String
        let tip: String
        let placement: Placement
        let callback: Callback
        let context: UnsafeMutableRawPointer?
    }

    struct Listener {
        let plugin: String
        let event: String
        let callback: EventCallback
        let context: UnsafeMutableRawPointer?
    }

    static let events: Set<String> = ["file_opened", "text_changed", "selection_changed", "file_closed", "terminal_selection", "toggle_comment"]
    static let actions: [String: Selector] = [
        "undo": Selector(("undo:")), "redo": Selector(("redo:")), "save": #selector(EditorWindowController.saveDocument(_:)),
        "find": #selector(NSResponder.performTextFinderAction(_:)), "command_palette": #selector(EditorWindowController.showCommandPalette(_:)),
    ]

    static let wordMarks = Notification.Name("FlareStackIDE.wordMarks")
    static let wordMarksRequest = Notification.Name("FlareStackIDE.wordMarksRequest")
    static var markedLines: [String: Set<Int>] = [:]

    static func rangeMarks(_ json: String, in textView: NSTextView) -> [(range: NSRange, color: NSColor)]? {
        guard let list = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] else { return nil }
        let length = (textView.string as NSString).length
        return list.compactMap { item in
            guard let location = (item["location"] as? NSNumber)?.intValue, let size = (item["length"] as? NSNumber)?.intValue,
                  location >= 0, size > 0, location + size <= length else { return nil }
            let color = (item["color"] as? String).flatMap(NSColor.init(hex:)) ?? .systemYellow
            let alpha = (item["alpha"] as? NSNumber)?.doubleValue ?? 0.3
            return (NSRange(location: location, length: size), color.withAlphaComponent(min(max(alpha, 0.05), 1)))
        }
    }

    static func lines(of ranges: [NSRange], in textView: NSTextView) -> Set<Int> {
        let starts = LineIndex.starts(of: textView)
        return Set(ranges.map { LineIndex.line(of: $0.location, in: starts) + 1 })
    }

    static var buttons: [Button] = []
    static var listeners: [Listener] = []

    static func registerButton(_ id: String, _ symbol: String, _ tip: String, _ placement: Placement,
                               _ callback: Callback, _ context: UnsafeMutableRawPointer?) -> Int32 {
        guard let plugin = loading, !callerRetired, id.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
              NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil else { return -1 }
        buttons.removeAll { $0.plugin == plugin && $0.id == id }
        buttons.append(Button(plugin: plugin, id: id, symbol: symbol, tip: tip, placement: placement, callback: callback, context: context))
        return 0
    }

    static func listen(_ event: String, _ callback: EventCallback, _ context: UnsafeMutableRawPointer?) -> Int32 {
        guard let plugin = loading, !callerRetired, events.contains(event) else { return -1 }
        listeners.append(Listener(plugin: plugin, event: event, callback: callback, context: context))
        if event == "terminal_selection" { TerminalView.onSelect = { terminalSelected($0) } }
        return 0
    }

    static func emit(_ plugin: String, _ event: String, _ info: [String: Any]) {
        let json = (try? JSONSerialization.data(withJSONObject: info)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        for listener in listeners where listener.plugin == plugin && listener.event == event {
            CAPIWatchdog.run(plugin) { json.withCString { listener.callback(listener.context, $0) } }
        }
    }

    static func perform(_ action: String) -> Int32 {
        guard let selector = actions[action], let editor else { return -1 }
        if action == "undo" || action == "redo" {
            guard let manager = editor.window?.firstResponder.flatMap({ $0 as? NSTextView })?.undoManager ?? editor.textView.undoManager else { return -1 }
            guard action == "undo" ? manager.canUndo : manager.canRedo else { return 1 }
            action == "undo" ? manager.undo() : manager.redo()
            return 0
        }
        if action == "find" {
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            editor.textView.performTextFinderAction(item)
            return 0
        }
        return NSApp.sendAction(selector, to: editor, from: nil) ? 0 : -1
    }

    static func marks(_ json: String, in textView: NSTextView) -> [(range: NSRange, color: NSColor)]? {
        guard let list = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] else { return nil }
        let text = textView.string as NSString
        let starts = LineIndex.starts(text)
        return list.compactMap { item in
            guard let line = (item["line"] as? NSNumber)?.intValue, line >= 1, line <= starts.count else { return nil }
            let color = (item["color"] as? String).flatMap(NSColor.init(hex:)) ?? .systemYellow
            let alpha = (item["alpha"] as? NSNumber)?.doubleValue ?? 0.25
            return (text.lineRange(for: NSRange(location: starts[line - 1], length: 0)), color.withAlphaComponent(min(max(alpha, 0.05), 1)))
        }
    }
}

final class CAPIPlugin: NativePlugin {
    let id: String
    init(id: String) { self.id = id }

    func windowAddon(for editor: EditorWindowController) -> WindowAddon? { CAPIWindowAddon(editor: editor, plugin: id) }

    func textAddon(for code: CodeEditing) -> TextAddon? {
        HostAPI.listeners.contains { $0.plugin == id } ? CAPITextAddon(code: code, plugin: id) : nil
    }
}

final class CAPIWindowAddon: NSObject, WindowAddon {
    private static var all: [CAPIWindowAddon] = []
    private weak var editor: EditorWindowController?
    let plugin: String
    private var views: [(id: String, view: NSButton)] = []
    private var feeds: [String: (feed: FeedView, text: NSTextView)] = [:]
    private var lists: [String: (feed: FeedView, list: CAPIFeedList)] = [:]

    init(editor: EditorWindowController, plugin: String) {
        self.editor = editor
        self.plugin = plugin
        super.init()
        for button in HostAPI.buttons where button.plugin == plugin {
            switch button.placement {
            case .strip:
                let view = ToolStripButton(symbol: button.symbol, tip: button.tip, target: self, action: #selector(clicked(_:)))
                views.append((button.id, view))
                editor.addStripButton(view, id: "capi.\(plugin).\(button.id)")
            case .top:
                let view = NSButton()
                view.image = EditorWindowController.cloudImage(button.symbol)
                view.isBordered = false
                view.toolTip = button.tip
                view.target = self
                view.action = #selector(clicked(_:))
                views.append((button.id, view))
                editor.addTopButton(view)
            }
        }
        Self.all.append(self)
    }

    func setActive(_ id: String, _ active: Bool) -> Bool {
        guard let view = views.first(where: { $0.id == id })?.view else { return false }
        view.contentTintColor = active ? .controlAccentColor : nil
        return true
    }

    static func addon(for editor: EditorWindowController, plugin: String) -> CAPIWindowAddon? {
        all.first { $0.editor === editor && $0.plugin == plugin }
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let id = views.first(where: { $0.view === sender })?.id,
              let button = HostAPI.buttons.first(where: { $0.plugin == plugin && $0.id == id }) else { return }
        CAPIWatchdog.run(plugin) { button.callback(button.context) }
    }

    func show(feed id: String, title: String, text: String) {
        guard let editor else { return }
        let entry = feeds[id] ?? {
            let scroll = NSTextView.scrollableTextView()
            let textView = scroll.documentView as! NSTextView
            textView.isEditable = false
            textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            textView.textContainerInset = NSSize(width: 6, height: 6)
            let made = FeedView(title: title, content: scroll)
            made.onRemove = { [weak self, weak made] in if let made { self?.editor?.hideBottom(made) } }
            editor.addFeed(made, button: views.first { $0.view is ToolStripButton }?.view as? ToolStripButton)
            feeds[id] = (made, textView)
            return (made, textView)
        }()
        entry.feed.title = title
        entry.text.string = text
        if entry.feed.isHidden || entry.feed.superview == nil { editor.showBottom(entry.feed) }
    }

    func show(list id: String, title: String, items: [CAPIFeedList.Item], pick: @escaping (CAPIFeedList.Item) -> Void) {
        guard let editor else { return }
        let entry = lists[id] ?? {
            let list = CAPIFeedList()
            let made = FeedView(title: title, content: list.scroll)
            made.onRemove = { [weak self, weak made] in if let made { self?.editor?.hideBottom(made) } }
            editor.addFeed(made, button: views.first { $0.view is ToolStripButton }?.view as? ToolStripButton)
            lists[id] = (made, list)
            return (made, list)
        }()
        entry.feed.title = title
        entry.list.pick = pick
        entry.list.items = items
        if entry.feed.isHidden || entry.feed.superview == nil { editor.showBottom(entry.feed) }
    }

    func hide(feed id: String) {
        guard let feed = feeds[id]?.feed ?? lists[id]?.feed else { return }
        editor?.hideBottom(feed)
    }

    func bufferClosed(_ url: URL) { HostAPI.emit(plugin, "file_closed", ["path": url.path]) }

    func detach() {
        views.forEach { $0.view.removeFromSuperview() }
        feeds.values.forEach { editor?.removeFeed($0.feed) }
        lists.values.forEach { editor?.removeFeed($0.feed) }
        feeds = [:]
        lists = [:]
        Self.all.removeAll { $0 === self }
    }
}

final class CAPITextAddon: NSObject, TextAddon {
    private weak var code: CodeEditing?
    private let plugin: String
    private var pending: DispatchWorkItem?

    init(code: CodeEditing, plugin: String) {
        self.code = code
        self.plugin = plugin
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(republishMarks), name: HostAPI.wordMarksRequest, object: code.textView)
        NotificationCenter.default.addObserver(self, selector: #selector(commentToggled(_:)), name: HostAPI.toggleCommentEvent, object: nil)
    }

    @objc private func commentToggled(_ note: Notification) {
        guard let textView = code?.textView, let window = textView.window, window === (note.object as? NSWindow ?? NSApp.keyWindow),
              window.firstResponder === textView, textView.isEditable else { return }
        HostAPI.emit(plugin, "toggle_comment", info)
    }

    @objc private func republishMarks() {
        guard let lines = HostAPI.markedLines[plugin] else { return }
        NotificationCenter.default.post(name: HostAPI.wordMarks, object: code?.textView, userInfo: ["lines": lines])
    }

    private var info: [String: Any] { ["path": code?.fileURL?.path ?? ""] }

    func fileOpened() { HostAPI.emit(plugin, "file_opened", info) }

    func textChanged() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            HostAPI.emit(self.plugin, "text_changed", self.info)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func selectionChanged() {
        guard let textView = code?.textView else { return }
        let range = textView.selectedRange()
        var info = self.info
        info["location"] = range.location
        info["length"] = range.length
        let event = NSApp.currentEvent
        info["mouse"] = (event?.type == .leftMouseDown || event?.type == .leftMouseUp) && event?.window === textView.window
        HostAPI.emit(plugin, "selection_changed", info)
    }

    func detach() {
        pending?.cancel()
        NotificationCenter.default.removeObserver(self)
    }
}

@_cdecl("flarestack_host_register_button")
func flarestackHostRegisterButton(_ id: UnsafePointer<CChar>?, _ symbol: UnsafePointer<CChar>?, _ tip: UnsafePointer<CChar>?,
                                  _ callback: HostAPI.Callback?, _ context: UnsafeMutableRawPointer?) -> Int32 {
    guard let id = HostAPI.text(id), let symbol = HostAPI.text(symbol), let callback else { return -1 }
    return HostAPI.registerButton(id, symbol, HostAPI.text(tip) ?? "", .strip, callback, context)
}

@_cdecl("flarestack_host_register_top_button")
func flarestackHostRegisterTopButton(_ id: UnsafePointer<CChar>?, _ symbol: UnsafePointer<CChar>?, _ tip: UnsafePointer<CChar>?,
                                     _ callback: HostAPI.Callback?, _ context: UnsafeMutableRawPointer?) -> Int32 {
    guard let id = HostAPI.text(id), let symbol = HostAPI.text(symbol), let callback else { return -1 }
    return HostAPI.registerButton(id, symbol, HostAPI.text(tip) ?? "", .top, callback, context)
}

@_cdecl("flarestack_host_on_event")
func flarestackHostOnEvent(_ name: UnsafePointer<CChar>?, _ callback: HostAPI.EventCallback?, _ context: UnsafeMutableRawPointer?) -> Int32 {
    guard let name = HostAPI.text(name), let callback else { return -1 }
    return HostAPI.listen(name, callback, context)
}

@_cdecl("flarestack_host_feed_show")
func flarestackHostFeedShow(_ id: UnsafePointer<CChar>?, _ title: UnsafePointer<CChar>?, _ text: UnsafePointer<CChar>?) -> Int32 {
    guard let id = HostAPI.text(id), let plugin = HostAPI.caller(), let editor = HostAPI.editor,
          let addon = CAPIWindowAddon.addon(for: editor, plugin: plugin) else { return -1 }
    addon.show(feed: id, title: HostAPI.text(title) ?? plugin, text: HostAPI.text(text) ?? "")
    return 0
}

@_cdecl("flarestack_host_feed_hide")
func flarestackHostFeedHide(_ id: UnsafePointer<CChar>?) {
    guard let id = HostAPI.text(id), let plugin = HostAPI.caller(), let editor = HostAPI.editor else { return }
    CAPIWindowAddon.addon(for: editor, plugin: plugin)?.hide(feed: id)
}

@_cdecl("flarestack_host_set_line_marks")
func flarestackHostSetLineMarks(_ json: UnsafePointer<CChar>?) -> Int32 {
    guard let plugin = HostAPI.caller(), let textView = HostAPI.editor?.textView,
          let marks = HostAPI.marks(HostAPI.text(json) ?? "[]", in: textView) else { return -1 }
    CodeView.setBackgrounds(marks, owner: "capi.\(plugin)", in: textView)
    return 0
}

@_cdecl("flarestack_host_set_range_marks")
func flarestackHostSetRangeMarks(_ json: UnsafePointer<CChar>?, _ publishLines: Int32) -> Int32 {
    guard let plugin = HostAPI.caller(), let textView = HostAPI.editor?.textView,
          let marks = HostAPI.rangeMarks(HostAPI.text(json) ?? "[]", in: textView) else { return -1 }
    CodeView.setBackgrounds(marks, owner: "capi.range.\(plugin)", in: textView)
    if publishLines != 0 {
        let lines = HostAPI.lines(of: marks.map(\.range), in: textView)
        HostAPI.markedLines[plugin] = lines
        NotificationCenter.default.post(name: HostAPI.wordMarks, object: textView, userInfo: ["lines": lines])
    }
    return 0
}

@_cdecl("flarestack_host_perform")
func flarestackHostPerform(_ action: UnsafePointer<CChar>?) -> Int32 {
    guard let action = HostAPI.text(action), !HostAPI.callerRetired else { return -1 }
    return HostAPI.perform(action)
}
