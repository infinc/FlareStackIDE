import AppKit

final class Zoom: NSObject {
    enum Action: String, CaseIterable {
        case zoomIn, zoomOut, reset

        var title: String {
            switch self {
            case .zoomIn: return "拡大"
            case .zoomOut: return "縮小"
            case .reset: return "実際のサイズ"
            }
        }

        var defaultKey: String {
            switch self {
            case .zoomIn: return "+"
            case .zoomOut: return "-"
            case .reset: return "0"
            }
        }
    }

    static let shared = Zoom()
    static let defaultSize: CGFloat = 13
    private static var items: [Action: NSMenuItem] = [:]
    private static var alternate: NSMenuItem?

    static func perform(_ action: Action) {
        switch action {
        case .zoomIn: Settings.fontSize += 1
        case .zoomOut: Settings.fontSize -= 1
        case .reset: Settings.fontSize = defaultSize
        }
    }

    static func addItems(to menu: NSMenu) {
        for action in Action.allCases {
            let item = menu.addItem(withTitle: action.title, action: #selector(menuClicked(_:)), keyEquivalent: action.defaultKey)
            item.target = shared
            item.representedObject = action.rawValue
            items[action] = item
        }
        let equals = menu.addItem(withTitle: Action.zoomIn.title, action: #selector(menuClicked(_:)), keyEquivalent: "=")
        equals.target = shared
        equals.representedObject = Action.zoomIn.rawValue
        equals.isHidden = true
        equals.allowsKeyEquivalentWhenHidden = true
        alternate = equals
    }

    static func overrideKey(_ action: Action, _ equivalent: String?, modifiers: NSEvent.ModifierFlags = []) {
        guard let item = items[action] else { return }
        item.keyEquivalent = equivalent ?? action.defaultKey
        item.keyEquivalentModifierMask = equivalent == nil ? [.command] : modifiers
        if action == .zoomIn { alternate?.keyEquivalent = equivalent == nil ? "=" : "" }
    }

    @objc private func menuClicked(_ sender: NSMenuItem) {
        guard let action = (sender.representedObject as? String).flatMap(Action.init) else { return }
        Self.perform(action)
    }
}

extension NSColor {
    convenience init?(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var hexString: String {
        var rgb = self
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance { rgb = self.usingColorSpace(.sRGB) ?? self }
        let c = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c[0], c[1], c[2])
    }

    var saturationComponentSafe: CGFloat { usingColorSpace(.sRGB)?.saturationComponent ?? 0 }

    var isDark: Bool {
        guard let rgb = usingColorSpace(.sRGB) else { return false }
        return 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent < 0.5
    }

    static func swatch(_ hexes: [String]) -> NSImage {
        NSImage(size: NSSize(width: 14 * CGFloat(max(hexes.count, 1)) - CGFloat(max(hexes.count - 1, 0)) * 4, height: 14), flipped: false) { rect in
            for (i, hex) in hexes.enumerated() {
                let path = NSBezierPath(roundedRect: NSRect(x: CGFloat(i) * 10 + 1, y: 1, width: 12, height: 12), xRadius: 3, yRadius: 3)
                (NSColor(hex: hex) ?? .textBackgroundColor).setFill()
                path.fill()
                NSColor.separatorColor.setStroke()
                path.stroke()
            }
            return true
        }
    }
}

final class HairlineView: NSView {
    private let vertical: Bool

    init(vertical: Bool = false) {
        self.vertical = vertical
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: vertical ? .horizontal : .vertical)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .settingsChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        vertical ? NSSize(width: 1, height: NSView.noIntrinsicMetric) : NSSize(width: NSView.noIntrinsicMetric, height: 1)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    @objc private func refresh() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        Settings.borderColor.setFill()
        bounds.fill(using: .copy)
    }
}

class BorderSplitView: NSSplitView {
    override var dividerColor: NSColor { Settings.borderColor }

    override func drawDivider(in rect: NSRect) {
        Settings.borderColor.setFill()
        rect.fill(using: .copy)
    }
}

extension NSView {
    func paintAppearance(_ surface: Surface) {
        appearance = Settings.surfaceColor(surface).map { NSAppearance(named: $0.isDark ? .darkAqua : .aqua)! }
    }

    func paint(_ surface: Surface) {
        wantsLayer = true
        let color = Settings.surfaceColor(surface)
        layer?.backgroundColor = Settings.surfaceFill(surface)?.cgColor
        appearance = color.map { NSAppearance(named: $0.isDark ? .darkAqua : .aqua)! }
    }
}

extension NSWindow {
    func paintTranslucency() {
        let clear = Settings.anyTranslucent
        isOpaque = !clear
        backgroundColor = clear ? .clear : .windowBackgroundColor
        appearance = Settings.surfaceColor(.bigTab).map { NSAppearance(named: $0.isDark ? .darkAqua : .aqua)! }
        invalidateShadow()
        updateWallpaper()
    }

    func paint(_ surface: Surface) {
        let color = Settings.surfaceColor(surface)
        isOpaque = true
        backgroundColor = color ?? .windowBackgroundColor
        appearance = color.map { NSAppearance(named: $0.isDark ? .darkAqua : .aqua)! }
    }
}

enum Popups {
    private static var windows: [String: NSWindow] = [:]
    private static let observer = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { _ in
        windows.values.forEach { $0.paint(.feed) }
    }

    static func show(_ key: String, title: String, over parent: NSWindow?, make: () -> NSView) {
        let window = windows[key] ?? {
            let view = make()
            let panel = NSPanel(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            panel.title = title
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.contentView = view
            windows[key] = panel
            _ = observer
            return panel
        }()
        window.paint(.feed)
        if !window.isVisible, let parent {
            let frame = parent.frame
            window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
        }
        window.makeKeyAndOrderFront(nil)
    }
}

final class EditorSettingsMenu: NSObject {
    private let menu = NSMenu()
    private weak var window: NSWindow?

    func popUp(from button: NSButton) {
        window = button.window
        build()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    private func item(_ title: String, _ action: Selector, _ value: Any? = nil, checked: Bool = false, symbol: String? = nil, image: NSImage? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        item.state = checked ? .on : .off
        item.image = image ?? symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: title) }
        return item
    }

    private func build() {
        menu.removeAllItems()
        let header = NSMenuItem(title: "エディタ設定", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if let release = AppUpdate.shared.latest {
            menu.addItem(item("アップデート \(release.tag_name)", #selector(updateClicked), symbol: "arrow.down.circle"))
            menu.addItem(.separator())
        }
        menu.addItem(item("プラグイン", #selector(pluginsClicked), symbol: "puzzlepiece.extension"))
        menu.addItem(item("通知履歴…", #selector(historyClicked), symbol: "bell"))
        let theme = NSMenuItem(title: "テーマ", action: nil, keyEquivalent: "")
        theme.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: "テーマ")
        let themes = NSMenu()
        themes.delegate = ThemePreview.shared
        for (i, entry) in Settings.themes.enumerated() {
            themes.addItem(item(entry.name, #selector(themeClicked(_:)), BuiltinThemeChoice(index: i), checked: Settings.themeIndex == i, image: NSColor.swatch(entry.colors)))
        }
        let users = Settings.userThemes
        if !users.isEmpty {
            themes.addItem(.separator())
            let current = Settings.userThemeIndex
            for (i, entry) in users.enumerated() {
                themes.addItem(item(entry.name, #selector(userThemeClicked(_:)), UserThemeChoice(index: i), checked: current == i, image: NSColor.swatch(entry.colors)))
            }
        }
        themes.addItem(.separator())
        let gallery = NSMenuItem(title: "ギャラリー", action: nil, keyEquivalent: "")
        gallery.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
        let galleryMenu = NSMenu()
        galleryMenu.delegate = ThemePreview.shared
        if ThemeGallery.themes.isEmpty {
            let none = NSMenuItem(title: ThemeGallery.loaded ? "テーマがありません" : "読み込み中…", action: nil, keyEquivalent: "")
            none.isEnabled = false
            galleryMenu.addItem(none)
        }
        for entry in ThemeGallery.themes {
            galleryMenu.addItem(item(entry.name, #selector(galleryThemeClicked(_:)), GalleryThemeChoice(theme: entry), checked: users.contains(entry), image: NSColor.swatch(entry.colors)))
        }
        gallery.submenu = galleryMenu
        themes.addItem(gallery)
        if !ThemeGallery.loaded { ThemeGallery.load { [weak self] in if ThemeGallery.loaded { self?.build() } } }
        themes.addItem(.separator())
        let load = NSMenuItem(title: "VS Code テーマを読み込む…", action: #selector(ThemeImport.importClicked(_:)), keyEquivalent: "")
        load.target = ThemeImport.shared
        themes.addItem(load)
        if !users.isEmpty {
            let remove = NSMenuItem(title: "読み込んだテーマを削除", action: nil, keyEquivalent: "")
            let list = NSMenu()
            for (i, entry) in users.enumerated() { list.addItem(item(entry.name, #selector(userThemeRemoved(_:)), i)) }
            remove.submenu = list
            themes.addItem(remove)
        }
        theme.submenu = themes
        menu.addItem(theme)
        let autosave = NSMenuItem(title: "自動保存: \(Settings.autosaveEnabled ? Settings.intervalTitle(Settings.autosaveInterval) : "オフ")",
                                  action: nil, keyEquivalent: "")
        autosave.image = NSImage(systemSymbolName: Settings.autosaveEnabled ? "checkmark.icloud" : "icloud.slash", accessibilityDescription: nil)
        let intervals = NSMenu()
        intervals.addItem(item("オフ", #selector(autosaveClicked(_:)), -1.0, checked: !Settings.autosaveEnabled))
        intervals.addItem(.separator())
        for value in Settings.autosaveIntervals {
            intervals.addItem(item(Settings.intervalTitle(value), #selector(autosaveClicked(_:)), value,
                                   checked: Settings.autosaveEnabled && Settings.autosaveInterval == value))
        }
        autosave.submenu = intervals
        menu.addItem(autosave)
        menu.addItem(.separator())
        menu.addItem(item("設定…", #selector(preferencesClicked), symbol: "gearshape"))
    }

    @objc private func updateClicked() {
        guard let window else { return }
        AppUpdate.shared.present(in: window)
    }

    @objc private func historyClicked() {
        Popups.show("toastHistory", title: "通知履歴", over: window) { ToastHistoryView() }
    }

    @objc private func pluginsClicked() {
        Popups.show("plugins", title: "プラグイン", over: window) { PluginManagerView() }
    }

    @objc private func themeClicked(_ sender: NSMenuItem) { Settings.applyTheme((sender.representedObject as? BuiltinThemeChoice)?.index ?? 0) }

    @objc private func galleryThemeClicked(_ sender: NSMenuItem) {
        guard let theme = (sender.representedObject as? GalleryThemeChoice)?.theme else { return }
        Settings.addUserTheme(theme)
    }

    @objc private func userThemeClicked(_ sender: NSMenuItem) { Settings.applyUserTheme((sender.representedObject as? UserThemeChoice)?.index ?? 0) }

    @objc private func userThemeRemoved(_ sender: NSMenuItem) { Settings.removeUserTheme(sender.representedObject as? Int ?? -1) }

    @objc private func autosaveClicked(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        if (value >= 0) != Settings.autosaveEnabled, !SettingImpact.autosave(value >= 0, scope: L("すべてのプロジェクト")) { return }
        if value < 0 {
            Settings.autosaveEnabled = false
        } else {
            Settings.autosaveInterval = value
            Settings.autosaveEnabled = true
        }
    }

    @objc private func preferencesClicked() {
        Popups.show("preferences", title: "設定", over: window) { PreferencesView() }
    }
}
