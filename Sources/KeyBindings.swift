import AppKit

struct KeyBinding: Codable, Equatable {
    var id = UUID().uuidString
    var keyCode: UInt16?
    var modifiers: UInt = 0
    var key = ""
    var action = KeyBindingAction.run.rawValue

    var label: String {
        guard keyCode != nil else { return "未設定" }
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        let parts: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return parts.filter { flags.contains($0.0) }.map(\.1).joined() + key
    }

    var keyEquivalent: String? { keyCode == nil ? nil : KeyRecorder.keyEquivalent(key) }

    func matches(_ event: NSEvent) -> Bool {
        event.keyCode == keyCode && event.modifierFlags.intersection(KeyRecorder.mask).rawValue == modifiers
    }
}

enum KeyBindingAction: String, CaseIterable {
    case run, theme, close, palette, zoomIn, zoomOut, zoomReset, comment, expandSelection, shrinkSelection

    var title: String {
        switch self {
        case .palette: return "コマンドパレットを開く"
        case .run: return "実行（Runner が必要）"
        case .theme: return "テーマ切り替え"
        case .close: return "プロジェクトを保存して終了"
        case .zoomIn: return "拡大"
        case .zoomOut: return "縮小"
        case .zoomReset: return "実際のサイズ"
        case .comment: return "コメントの切り替え（Comment Toggle が必要）"
        case .expandSelection: return "選択範囲を広げる"
        case .shrinkSelection: return "選択範囲を狭める"
        }
    }

    var zoom: Zoom.Action? {
        switch self {
        case .zoomIn: return .zoomIn
        case .zoomOut: return .zoomOut
        case .zoomReset: return .reset
        default: return nil
        }
    }
}

enum KeyBindings {
    static let owner = "core.shortcut"
    static let retiredPlugin = "shortcut"
    private static let storeKey = "Plugin.shortcut.Items"
    private static let paletteSeededKey = "Plugin.shortcut.PaletteSeeded"
    private static let commentSeededKey = "Plugin.shortcut.CommentSeeded"
    private static let selectionSeededKey = "Plugin.shortcut.SelectionSeeded"
    private static let toggleComment = Notification.Name("FlareStackIDE.toggleComment")
    private static let commentKey = Notification.Name("FlareStackIDE.commentKey")
    private static let commentKeyRequest = Notification.Name("FlareStackIDE.commentKeyRequest")
    private static var monitor: Any?

    static var items: [KeyBinding] {
        get {
            guard let data = UserDefaults.standard.data(forKey: storeKey) else { return [] }
            return (try? JSONDecoder().decode([KeyBinding].self, from: data)) ?? []
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: storeKey)
            applyKeys()
        }
    }

    static func binding(for action: KeyBindingAction) -> KeyBinding? {
        items.first { $0.action == action.rawValue && $0.keyCode != nil }
    }

    static func install() {
        guard monitor == nil else { return }
        seedPalette()
        seedComment()
        seedSelection()
        applyKeys()
        let center = NotificationCenter.default
        center.addObserver(forName: commentKeyRequest, object: nil, queue: .main) { _ in
            seedComment()
            postCommentKey()
        }
        center.addObserver(forName: .pluginsChanged, object: nil, queue: .main) { _ in seedComment() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let editor = event.window?.windowController as? EditorWindowController,
                  let binding = items.first(where: { $0.matches(event) }),
                  let action = KeyBindingAction(rawValue: binding.action) else { return event }
            DispatchQueue.main.async { [weak editor] in
                if let editor { perform(action, in: editor) }
            }
            return nil
        }
    }

    static func assign(_ action: KeyBindingAction, keyCode: UInt16?, modifiers: UInt, key: String) {
        var current = items.filter { $0.action != action.rawValue }
        if let keyCode {
            current.removeAll { $0.keyCode == keyCode && $0.modifiers == modifiers }
            current.append(KeyBinding(keyCode: keyCode, modifiers: modifiers, key: key, action: action.rawValue))
        }
        items = current
    }

    static func conflict(keyCode: UInt16, modifiers: UInt, except action: KeyBindingAction) -> KeyBindingAction? {
        items.first { $0.action != action.rawValue && $0.keyCode == keyCode && $0.modifiers == modifiers }
            .flatMap { KeyBindingAction(rawValue: $0.action) }
    }

    static func perform(_ action: KeyBindingAction, in editor: EditorWindowController) {
        switch action {
        case .run:
            if NativePlugins.plugin("runner") == nil || !editor.pressStripButton("run") {
                Toasts.post("Runner プラグインが必要です", message: "プラグインの一覧から Runner をインストールしてください", in: editor.window)
            }
        case .theme:
            Settings.applyTheme(((Settings.themeIndex ?? -1) + 1) % Settings.themes.count)
        case .close:
            editor.goBack()
        case .palette:
            editor.showCommandPalette(nil)
        case .zoomIn, .zoomOut, .zoomReset:
            if let zoom = action.zoom { Zoom.perform(zoom) }
        case .comment:
            if NativePlugins.plugin("comment-toggle") == nil {
                Toasts.post("Comment Toggle プラグインが必要です", message: "プラグインの一覧から Comment Toggle をインストールしてください", in: editor.window)
            } else {
                NotificationCenter.default.post(name: toggleComment, object: editor.window)
            }
        case .expandSelection:
            (editor.window?.firstResponder as? NSTextView)?.expandSelection()
        case .shrinkSelection:
            (editor.window?.firstResponder as? NSTextView)?.shrinkSelection()
        }
    }

    static func applyKeys() {
        postCommentKey()
        let palette = binding(for: .palette)
        CommandPalette.overrideKey(palette?.keyEquivalent ?? "", modifiers: NSEvent.ModifierFlags(rawValue: palette?.modifiers ?? 0))
        for action in KeyBindingAction.allCases {
            guard let zoom = action.zoom else { continue }
            let assigned = binding(for: action)
            Zoom.overrideKey(zoom, assigned.map { $0.keyEquivalent ?? "" }, modifiers: NSEvent.ModifierFlags(rawValue: assigned?.modifiers ?? 0))
        }
    }

    private static func postCommentKey() {
        NotificationCenter.default.post(name: commentKey, object: nil, userInfo: ["managed": true])
    }

    private static func seedPalette() {
        guard !UserDefaults.standard.bool(forKey: paletteSeededKey) else { return }
        UserDefaults.standard.set(true, forKey: paletteSeededKey)
        guard !items.contains(where: { $0.action == KeyBindingAction.palette.rawValue }) else { return }
        items.append(KeyBinding(keyCode: 35, modifiers: CommandPalette.defaultModifiers.rawValue, key: "P", action: KeyBindingAction.palette.rawValue))
    }

    private static func seedComment() {
        guard !UserDefaults.standard.bool(forKey: commentSeededKey), PluginStore.isInstalled("comment-toggle") else { return }
        UserDefaults.standard.set(true, forKey: commentSeededKey)
        let current = items
        let command = NSEvent.ModifierFlags.command.rawValue
        guard !current.contains(where: { $0.action == KeyBindingAction.comment.rawValue }),
              !current.contains(where: { $0.keyCode == 44 && $0.modifiers == command }) else { return }
        items.append(KeyBinding(keyCode: 44, modifiers: command, key: "/", action: KeyBindingAction.comment.rawValue))
    }

    private static func seedSelection() {
        guard !UserDefaults.standard.bool(forKey: selectionSeededKey) else { return }
        UserDefaults.standard.set(true, forKey: selectionSeededKey)
        let modifiers = NSEvent.ModifierFlags([.control, .shift]).rawValue
        var current = items
        for (action, keyCode, key) in [(KeyBindingAction.expandSelection, UInt16(124), "→"), (.shrinkSelection, 123, "←")]
        where !current.contains(where: { $0.action == action.rawValue || ($0.keyCode == keyCode && $0.modifiers == modifiers) }) {
            current.append(KeyBinding(keyCode: keyCode, modifiers: modifiers, key: key, action: action.rawValue))
        }
        items = current
    }
}
