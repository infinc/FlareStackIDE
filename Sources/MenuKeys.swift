import AppKit

struct AssignableShortcut {
    let id: String
    let title: String
    let label: String
}

enum PluginShortcuts {
    static let collect = Notification.Name("Shortcuts.collect")
    static let assign = Notification.Name("Shortcuts.assign")

    static func all() -> [(plugin: String, item: AssignableShortcut)] {
        let box = NSMutableArray()
        NotificationCenter.default.post(name: collect, object: nil, userInfo: ["items": box])
        return box.compactMap { value in
            guard let raw = value as? [String: String], let plugin = raw["plugin"], let id = raw["id"], let title = raw["title"] else { return nil }
            return (plugin, AssignableShortcut(id: id, title: title, label: raw["label"] ?? "未設定"))
        }
    }

    static func set(plugin: String, id: String, keyCode: UInt16?, modifiers: UInt, key: String) {
        var info: [String: Any] = ["plugin": plugin, "id": id, "modifiers": modifiers, "key": key]
        if let keyCode { info["keyCode"] = keyCode }
        NotificationCenter.default.post(name: assign, object: nil, userInfo: info)
    }
}

enum KeyRecorder {
    static let mask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    private static let names: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦", 53: "esc", 123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "Home", 119: "End", 116: "PageUp", 121: "PageDown",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
    ]

    static func isFunctionKey(_ code: UInt16) -> Bool { names[code]?.hasPrefix("F") == true }

    static func keyName(_ event: NSEvent) -> String {
        names[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "").uppercased()
    }

    static func accepts(_ event: NSEvent) -> Bool {
        !event.modifierFlags.intersection([.command, .option, .control]).isEmpty || isFunctionKey(event.keyCode)
    }

    static func keyEquivalent(_ key: String) -> String? {
        let special: [String: Int] = ["↩": 0x0D, "⇥": 0x09, "Space": 0x20, "⌫": 0x08, "⌦": NSDeleteFunctionKey, "esc": 0x1B,
                                      "←": NSLeftArrowFunctionKey, "→": NSRightArrowFunctionKey, "↓": NSDownArrowFunctionKey,
                                      "↑": NSUpArrowFunctionKey, "Home": NSHomeFunctionKey, "End": NSEndFunctionKey,
                                      "PageUp": NSPageUpFunctionKey, "PageDown": NSPageDownFunctionKey]
        if let code = special[key] { return UnicodeScalar(code).map { String(Character($0)) } }
        if key.hasPrefix("F"), let n = Int(key.dropFirst()) { return UnicodeScalar(NSF1FunctionKey + n - 1).map { String(Character($0)) } }
        return key.count == 1 ? key.lowercased() : nil
    }
}

enum MenuKeys {
    private static let storeKey = "Shortcuts.MenuOverrides"
    private static var originals: [String: (key: String, modifiers: UInt)] = [:]
    private static var applied: Set<String> = []

    static var overrides: [String: [String: Any]] {
        get { UserDefaults.standard.dictionary(forKey: storeKey) as? [String: [String: Any]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: storeKey) }
    }

    static func items(_ menu: NSMenu? = NSApp.mainMenu, path: [String] = []) -> [(title: String, item: NSMenuItem)] {
        guard let menu else { return [] }
        return menu.items.flatMap { item -> [(title: String, item: NSMenuItem)] in
            if item.isSeparatorItem { return [] }
            if let submenu = item.submenu { return items(submenu, path: path + [item.title]) }
            guard item.action != nil else { return [] }
            return [((path.dropFirst() + [item.title]).joined(separator: " › "), item)]
        }
    }

    static func apply() {
        let stored = overrides
        for (title, item) in items() {
            if let value = stored[title] {
                if !applied.contains(title) { originals[title] = (item.keyEquivalent, item.keyEquivalentModifierMask.rawValue) }
                applied.insert(title)
                item.keyEquivalent = value["key"] as? String ?? ""
                item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: (value["modifiers"] as? NSNumber)?.uintValue ?? 0)
            } else if applied.remove(title) != nil, let original = originals[title] {
                item.keyEquivalent = original.key
                item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: original.modifiers)
            }
        }
    }

    static func isOverridden(_ title: String) -> Bool { overrides[title] != nil }

    static func conflict(key: String, modifiers: UInt, except title: String) -> String? {
        items().first { $0.title != title && $0.item.keyEquivalent.lowercased() == key && $0.item.keyEquivalentModifierMask.intersection(KeyRecorder.mask).rawValue == modifiers }?.title
    }

    static func set(_ title: String, key: String, modifiers: UInt) {
        overrides[title] = ["key": key, "modifiers": modifiers]
        apply()
    }

    static func reset(_ title: String) {
        overrides[title] = nil
        apply()
    }
}
