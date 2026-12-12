import AppKit

func keyBindingsTests() {
    suite("キーの割り当て（本体の Shortcut）") {
        let defaults = UserDefaults.standard
        let saved = defaults.data(forKey: "Plugin.shortcut.Items")
        defer { defaults.set(saved, forKey: "Plugin.shortcut.Items") }
        defaults.removeObject(forKey: "Plugin.shortcut.Items")
        let command = NSEvent.ModifierFlags.command.rawValue
        let shiftCommand = NSEvent.ModifierFlags([.command, .shift]).rawValue

        check(KeyBindings.items.isEmpty, "最初は空")
        KeyBindings.assign(.theme, keyCode: 17, modifiers: shiftCommand, key: "T")
        check(KeyBindings.binding(for: .theme)?.label, "⇧⌘T", "表示は ⌃⌥⇧⌘ の順")
        check(KeyBindings.binding(for: .theme)?.keyEquivalent, "t", "メニュー用のキーは小文字")
        check(KeyBindings.conflict(keyCode: 17, modifiers: shiftCommand, except: .run), .theme, "同じキーは重なりとして返す")
        check(KeyBindings.conflict(keyCode: 17, modifiers: shiftCommand, except: .theme), nil, "自分自身は重ならない")
        KeyBindings.assign(.run, keyCode: 17, modifiers: shiftCommand, key: "T")
        check(KeyBindings.binding(for: .theme) == nil, "同じキーを別の操作に割り当てると前の割り当ては外れる")
        KeyBindings.assign(.run, keyCode: 15, modifiers: command, key: "R")
        check(KeyBindings.items.filter { $0.action == "run" }.count, 1, "1つの操作に1つのキー")
        KeyBindings.assign(.run, keyCode: nil, modifiers: 0, key: "")
        check(KeyBindings.binding(for: .run) == nil, "既定に戻すと外れる")

        let old = #"[{"id":"x","keyCode":44,"modifiers":\#(command),"key":"/","action":"comment"}]"#
        defaults.set(Data(old.utf8), forKey: "Plugin.shortcut.Items")
        check(KeyBindings.binding(for: .comment)?.label, "⌘/", "Shortcut プラグインの設定をそのまま読む")
        check(PluginStore.builtIn.contains("shortcut"), "shortcut プラグインは本体に入った扱い")
    }
}
