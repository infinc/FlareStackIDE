import AppKit
@testable import FlareStackIDE

final class ShortcutPlugin: NativePlugin, PluginSettingsProviding {
    let id = ShortcutStore.pluginID
    func windowAddon(for editor: EditorWindowController) -> WindowAddon? { ShortcutAddon(editor: editor) }
    func settingsView() -> NSView? { ShortcutSettingsView() }

    init() {
        let center = NotificationCenter.default
        center.addObserver(forName: Notification.Name("Shortcuts.collect"), object: nil, queue: nil) { note in
            guard let box = note.userInfo?["items"] as? NSMutableArray else { return }
            let items = ShortcutStore.items
            for action in ShortcutAction.allCases {
                let item = items.first { $0.action == action.rawValue && $0.keyCode != nil }
                box.add(["plugin": ShortcutStore.pluginID, "id": action.rawValue, "title": "Shortcut: " + action.title, "label": item?.label ?? "未設定"])
            }
        }
        center.addObserver(forName: Notification.Name("Shortcuts.assign"), object: nil, queue: nil) { note in
            guard let info = note.userInfo, info["plugin"] as? String == ShortcutStore.pluginID, let id = info["id"] as? String else { return }
            ShortcutPlugin.assign(id, keyCode: info["keyCode"] as? UInt16, modifiers: info["modifiers"] as? UInt ?? 0, key: info["key"] as? String ?? "")
        }
    }

    static func assign(_ id: String, keyCode: UInt16?, modifiers: UInt, key: String) {
        var items = ShortcutStore.items.filter { $0.action != id }
        if let keyCode {
            items.removeAll { $0.keyCode == keyCode && $0.modifiers == modifiers }
            items.append(Shortcut(keyCode: keyCode, modifiers: modifiers, key: key, action: id))
        }
        ShortcutStore.items = items
    }
}

final class ShortcutAddon: WindowAddon {
    private weak var editor: EditorWindowController?
    private var monitor: Any?
    private var observer: Any?

    init(editor: EditorWindowController) {
        self.editor = editor
        ShortcutStore.live += 1
        ShortcutStore.seedPalette()
        ShortcutStore.seedComment()
        ShortcutStore.applyPaletteKey()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let editor = self.editor, event.window === editor.window,
                  let shortcut = ShortcutStore.items.first(where: { $0.matches(event) }),
                  let action = ShortcutAction(rawValue: shortcut.action) else { return event }
            DispatchQueue.main.async { self.perform(action) }
            return nil
        }
        observer = NotificationCenter.default.addObserver(forName: PluginEvent.commentKeyRequest, object: nil, queue: .main) { _ in
            ShortcutStore.seedComment()
            ShortcutStore.postCommentKey()
        }
    }

    private func perform(_ action: ShortcutAction) {
        guard let editor else { return }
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
                NotificationCenter.default.post(name: PluginEvent.toggleComment, object: editor.window)
            }
        }
    }

    func detach() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        ShortcutStore.live -= 1
        ShortcutStore.applyPaletteKey()
    }
}

@_cdecl("flarestack_plugin_load")
public func flarestackPluginLoad() { NativePlugins.register(ShortcutPlugin()) }
