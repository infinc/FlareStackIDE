import AppKit

func listUITests() {
    suite("UI: ショートカット一覧") {
        let defaults = UserDefaults.standard
        let saved = defaults.data(forKey: "Plugin.shortcut.Items")
        defer { defaults.set(saved, forKey: "Plugin.shortcut.Items") }
        defaults.removeObject(forKey: "Plugin.shortcut.Items")

        let hidden = ShortcutsWindow.rows(from: [])
        check(!hidden.contains { $0.assignable?.plugin == KeyBindings.owner }, "未設定の本体キーは通常は出さない")
        let all = ShortcutsWindow.rows(from: [], unbound: true)
        for action in KeyBindingAction.allCases {
            let row = all.first { $0.assignable?.plugin == KeyBindings.owner && $0.assignable?.id == action.rawValue }
            check(row?.title, action.title, "\(action.rawValue) の行がある")
            check(row?.keys, "未設定", "\(action.rawValue) は未設定と表示")
        }
        check(!all.contains { $0.assignable?.plugin == KeyBindings.retiredPlugin }, "旧 shortcut プラグインの行は出さない")

        let shiftCommand = NSEvent.ModifierFlags([.command, .shift]).rawValue
        KeyBindings.assign(.theme, keyCode: 17, modifiers: shiftCommand, key: "T")
        let theme = ShortcutsWindow.rows(from: []).first { $0.assignable?.id == KeyBindingAction.theme.rawValue }
        check(theme?.keys, "⇧⌘T", "割り当てたキーが一覧に出る")
        check(theme?.source, appName, "場所は本体")
        let command = PaletteCommand(id: "menu.テスト", title: "テストの操作", detail: "⌘9") {}
        check(ShortcutsWindow.rows(from: [command, command]).filter { $0.title == "テストの操作" }.count, 1, "同じコマンドは1行")
    }
    suite("UI: プラグイン一覧") {
        let category = UserDefaults.standard.object(forKey: "Plugins.Category")
        defer { UserDefaults.standard.set(category, forKey: "Plugins.Category") }
        UserDefaults.standard.removeObject(forKey: "Plugins.Category")
        let list = PluginList()
        list.frame = NSRect(x: 0, y: 0, width: 320, height: 600)
        guard let search = firstSubview(of: NSSearchField.self, in: list) else { return check(false, "検索欄がない") }
        search.stringValue = "zzz-存在しないプラグイン-zzz"
        list.reload()
        check(labels(in: list).contains("一致するプラグインはありません"), "一致しないときの表示")
        search.stringValue = ""
        list.reload()
        let rows = subviews(of: PluginRow.self, in: list)
        check(rows.count, PluginStore.search("").count, "検索なしでは全件の行がある")
        check(!PluginStore.search("").contains { PluginStore.builtIn.contains($0.id) }, "本体に入ったプラグインは一覧に出さない")

        let page = PluginPage()
        page.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        if let info = PluginStore.catalog.first {
            page.show(info.id)
            check(page.pluginID, info.id, "説明ページが開く")
            let texts = labels(in: page)
            check(texts.contains(info.name), "名前を表示")
            check(texts.contains { $0.hasPrefix("v\(info.version)") }, "版を表示")
            check(texts.contains { $0.hasPrefix("権限: ") }, "権限を表示")
        }
    }
}

func subviews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
    root.subviews.flatMap { view -> [T] in
        let inner = subviews(of: type, in: view)
        return (view as? T).map { [$0] + inner } ?? inner
    }
}

func labels(in root: NSView) -> [String] {
    subviews(of: NSTextField.self, in: root).map(\.stringValue)
}
