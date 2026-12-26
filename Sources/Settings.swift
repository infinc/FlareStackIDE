import AppKit

extension Notification.Name {
    static let settingsChanged = Notification.Name("FlareStackIDE.settingsChanged")
}

enum ProjectAddMode: String, CaseIterable {
    case ask, always, never

    var title: String {
        switch self {
        case .ask: return "毎回確認する"
        case .always: return "自動で追加する"
        case .never: return "追加しない"
        }
    }
}

enum Surface: String, CaseIterable {
    case editor, feed, midTab, bigTab, border

    static var allCases: [Surface] { [.editor, .feed, .midTab, .bigTab] }
    static var selectable: [Surface] { allCases + [.border] }

    var title: String {
        switch self {
        case .editor: return "コード編集画面"
        case .feed: return "フィード"
        case .midTab: return "中タブ"
        case .bigTab: return "大タブ"
        case .border: return "枠線"
        }
    }

    var detail: String {
        switch self {
        case .editor: return "コードを編集する領域の背景"
        case .feed: return "ディレクトリ・プラグイン・ターミナル・Git の中身"
        case .midTab: return "「ディレクトリ」「ターミナル」の見出しや、ファイルのタブ列"
        case .bigTab: return "一番上のバーと一番左のアイコン列"
        case .border: return "フィード・編集画面・タブなど、ウィンドウの境目の線"
        }
    }

    fileprivate var key: String { self == .editor ? "Editor.Background" : "Surface.\(rawValue)" }
    fileprivate var transparencyOnKey: String { key + ".TransparencyOn" }
    fileprivate var transparencyKey: String { key + ".Transparency" }

    var systemColor: NSColor {
        switch self {
        case .editor: return .textBackgroundColor
        case .feed: return .controlBackgroundColor
        case .midTab, .bigTab: return .windowBackgroundColor
        case .border: return .separatorColor
        }
    }
}

enum Settings {
    private static let defaults = UserDefaults.standard

    static let themes: [(name: String, colors: [String])] = [
        ("システム", ["", "", "", ""]),
        ("ホワイト", ["#FFFFFF", "#F6F6F7", "#EDEDEF", "#E4E4E7"]),
        ("ペーパー", ["#F7F3E8", "#F0EBDD", "#E8E1CF", "#DFD7C1"]),
        ("ソラ", ["#EEF4FB", "#E6EEF8", "#DCE6F3", "#D1DDEE"]),
        ("ダーク", ["#1E1F22", "#232428", "#2B2D31", "#313338"]),
        ("ミッドナイト", ["#14182B", "#181D33", "#1E243D", "#252C48"]),
        ("フォレスト", ["#18241E", "#1C2A23", "#22332A", "#2A3D33"]),
        ("ブラック", ["#000000", "#0A0A0A", "#141414", "#1C1C1C"]),
        ("ハイコントラスト（暗）", ["#000000", "#0D0D0D", "#1A1A1A", "#262626"]),
        ("ハイコントラスト（明）", ["#FFFFFF", "#FFFFFF", "#EBEBEB", "#D6D6D6"]),
    ]
    static let themeForegrounds: [Int: String] = [8: "#FFFFFF", 9: "#000000"]
    static let foregrounds: [(name: String, hex: String)] = [
        ("自動", ""), ("ブラック", "#1D1D1F"), ("グレー", "#6E6E73"), ("ホワイト", "#F2F2F2"),
        ("グリーン", "#7FD28A"), ("アンバー", "#F0B35A"), ("シアン", "#6CC8E0"),
    ]
    static let lineSpacingRange: ClosedRange<Double> = 0...20
    static let autosaveIntervals: [TimeInterval] = [0, 3, 10, 30, 60]

    static func intervalTitle(_ value: TimeInterval) -> String { value == 0 ? "即時" : "\(Int(value)) 秒ごと" }

    static var fontNames: [(name: String, postScript: String)] {
        let candidates = [("SF Mono", ""), ("Menlo", "Menlo-Regular"), ("Monaco", "Monaco"), ("Courier New", "CourierNewPSMT"),
                          ("Osaka 等幅", "Osaka-Mono"), ("ヒラギノ角ゴ", "HiraginoSans-W3"), ("Helvetica", "Helvetica")]
        return candidates.filter { $0.1.isEmpty || NSFont(name: $0.1, size: 12) != nil }
    }

    static var installedFontNames: [(name: String, postScript: String)] {
        let listed = Set(fontNames.compactMap { NSFont(name: $0.postScript, size: 12)?.familyName } + ["SF Mono"])
        return NSFontManager.shared.availableFontFamilies.compactMap { family in
            guard !family.hasPrefix("."), !listed.contains(family),
                  let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: 12),
                  font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace) else { return nil }
            return (NSFontManager.shared.localizedName(forFamily: family, face: nil), font.fontName)
        }
    }

    private static func changed() {
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    private static func value<T>(_ key: String, _ fallback: T) -> T {
        defaults.object(forKey: key) as? T ?? fallback
    }

    private static func set(_ value: Any?, _ key: String) {
        defaults.set(value, forKey: key)
        changed()
    }

    static func reset(_ key: String) {
        defaults.removeObject(forKey: key)
        changed()
    }

    static func surfaceHex(_ surface: Surface) -> String { value(surface.key, "") }

    static func setSurfaceHex(_ hex: String, for surface: Surface) { set(hex, surface.key) }

    static func surfaceColor(_ surface: Surface) -> NSColor? { NSColor(hex: surfaceHex(surface)) }

    static func transparencyOn(_ surface: Surface) -> Bool { value(surface.transparencyOnKey, false) }

    static func setTransparencyOn(_ on: Bool, for surface: Surface) { set(on, surface.transparencyOnKey) }

    static func transparency(_ surface: Surface) -> Int { min(max(value(surface.transparencyKey, 50), 0), 100) }

    static func setTransparency(_ percent: Int, for surface: Surface) { set(min(max(percent, 0), 100), surface.transparencyKey) }

    static func surfaceAlpha(_ surface: Surface) -> CGFloat {
        transparencyOn(surface) ? 1 - CGFloat(transparency(surface)) / 100 : 1
    }

    static func isTranslucent(_ surface: Surface) -> Bool { surfaceAlpha(surface) < 1 }

    static var anyTranslucent: Bool { Surface.allCases.contains(where: isTranslucent) }

    static var fullScreenWallpaper: Bool {
        get { value(wallpaperKey, true) }
        set { set(newValue, wallpaperKey) }
    }

    static var wallpaperImage: String {
        get { value(wallpaperImageKey, "") }
        set { set(newValue, wallpaperImageKey) }
    }

    private static let wallpaperKey = "Surface.FullScreenWallpaper"
    private static let wallpaperImageKey = "Surface.WallpaperImage"

    static func surfaceFill(_ surface: Surface) -> NSColor? {
        let alpha = surfaceAlpha(surface)
        guard alpha < 1 else { return surfaceColor(surface) }
        return (surfaceColor(surface) ?? surface.systemColor).withAlphaComponent(alpha)
    }

    static var themeIndex: Int? {
        guard defaults.object(forKey: paletteKey) == nil else { return nil }
        let current = Surface.allCases.map(surfaceHex)
        return themes.firstIndex { $0.colors == current }
    }

    static func applyTheme(_ index: Int) {
        guard themes.indices.contains(index) else { return }
        for (surface, hex) in zip(Surface.allCases, themes[index].colors) { defaults.set(hex, forKey: surface.key) }
        defaults.set(themeForegrounds[index] ?? "", forKey: "Editor.Foreground")
        defaults.removeObject(forKey: paletteKey)
        defaults.set("", forKey: accentKey)
        changed()
    }

    private static let userThemesKey = "Themes.User"
    private static let paletteKey = "Theme.Palette"
    private static let accentKey = "Accent.Color"

    static var userThemes: [UserTheme] {
        get { defaults.data(forKey: userThemesKey).flatMap { try? JSONDecoder().decode([UserTheme].self, from: $0) } ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: userThemesKey) }
    }

    static var userThemeIndex: Int? {
        let current = Surface.allCases.map(surfaceHex)
        let palette = defaults.stringArray(forKey: paletteKey)
        return userThemes.firstIndex { $0.colors == current && $0.palette == palette && $0.foreground == foregroundHex }
    }

    static func addUserTheme(_ theme: UserTheme) {
        var list = userThemes
        list.removeAll { $0.name == theme.name }
        list.append(theme)
        userThemes = list
        applyUserTheme(list.count - 1)
    }

    static func removeUserTheme(_ index: Int) {
        var list = userThemes
        guard list.indices.contains(index) else { return }
        if userThemeIndex == index { applyTheme(0) }
        list.remove(at: index)
        userThemes = list
        changed()
    }

    static func applyUserTheme(_ index: Int) {
        let list = userThemes
        guard list.indices.contains(index) else { return }
        let theme = list[index]
        for (surface, hex) in zip(Surface.allCases, theme.colors) { defaults.set(hex, forKey: surface.key) }
        defaults.set(theme.foreground, forKey: "Editor.Foreground")
        defaults.set(theme.palette, forKey: paletteKey)
        defaults.set("", forKey: accentKey)
        changed()
    }

    struct ThemeSnapshot {
        let colors: [String]
        let foreground: Any?
        let palette: [String]?
        let accent: String
    }

    static func themeSnapshot() -> ThemeSnapshot {
        ThemeSnapshot(colors: Surface.allCases.map(surfaceHex), foreground: defaults.object(forKey: "Editor.Foreground"),
                      palette: defaults.stringArray(forKey: paletteKey), accent: accentHex)
    }

    static func restoreTheme(_ snapshot: ThemeSnapshot) {
        for (surface, hex) in zip(Surface.allCases, snapshot.colors) { defaults.set(hex, forKey: surface.key) }
        defaults.set(snapshot.foreground, forKey: "Editor.Foreground")
        defaults.set(snapshot.palette, forKey: paletteKey)
        defaults.set(snapshot.accent, forKey: accentKey)
        changed()
    }

    static func previewTheme(_ theme: UserTheme) {
        for (surface, hex) in zip(Surface.allCases, theme.colors) { defaults.set(hex, forKey: surface.key) }
        defaults.set(theme.foreground, forKey: "Editor.Foreground")
        defaults.set(theme.palette.isEmpty ? nil : theme.palette, forKey: paletteKey)
        defaults.set("", forKey: accentKey)
        changed()
    }

    static var tokenPalette: [NSColor?]? { defaults.stringArray(forKey: paletteKey)?.map { NSColor(hex: $0) } }

    static var backgroundHex: String {
        get { surfaceHex(.editor) }
        set { setSurfaceHex(newValue, for: .editor) }
    }

    static var foregroundHex: String {
        get { value("Editor.Foreground", "") }
        set { set(newValue, "Editor.Foreground") }
    }

    static let themeAccents = ["", "#0A7AFF", "#B0672A", "#2F7FD8", "#5B8DEF", "#8C9BFF", "#5FBF85", "#FF7A1A", "#FFD60A", "#0040DD"]

    static var accentEnabled: Bool {
        get { value("Accent.Enabled", false) }
        set { set(newValue, "Accent.Enabled") }
    }

    static var accentHex: String {
        get { value(accentKey, "") }
        set { set(newValue, accentKey) }
    }

    static var themeAccent: NSColor {
        if let index = themeIndex, let color = NSColor(hex: themeAccents[index]) { return color }
        if let color = tokenPalette?.compactMap({ $0 }).first(where: { $0.saturationComponentSafe > 0.25 }) { return color }
        return .controlAccentColor
    }

    static var accent: NSColor? { accentEnabled ? (NSColor(hex: accentHex) ?? themeAccent) : nil }

    static var fontName: String {
        get { value("Editor.Font", "") }
        set { set(newValue, "Editor.Font") }
    }

    static var fontSize: CGFloat {
        get { CGFloat(value("Editor.FontSize", 13.0)) }
        set { set(Double(min(max(newValue, 8), 40)), "Editor.FontSize") }
    }

    static var lineSpacingOverride: (() -> CGFloat?)? {
        didSet { changed() }
    }

    static var editorLineSpacing: CGFloat { CGFloat(value("Editor.LineSpacing", 0.0)) }

    static var lineSpacing: CGFloat {
        get { lineSpacingOverride?() ?? editorLineSpacing }
        set { set(min(max(Double(newValue), lineSpacingRange.lowerBound), lineSpacingRange.upperBound), "Editor.LineSpacing") }
    }

    static var wrapLines: Bool {
        get { value("Editor.Wrap", false) }
        set { set(newValue, "Editor.Wrap") }
    }

    static var toastDuration: TimeInterval {
        get { value("Toast.Duration", 5.0) }
        set { set(min(max(newValue, 2), 30), "Toast.Duration") }
    }

    static var toastSize: ToastSize {
        get { ToastSize(rawValue: value("Toast.Size", "medium")) ?? .medium }
        set { set(newValue.rawValue, "Toast.Size") }
    }

    static var pluginAutoUpdate: Bool {
        get { value("Plugins.AutoUpdate", false) }
        set { set(newValue, "Plugins.AutoUpdate") }
    }

    static var gitEnabled: Bool {
        get { value("Base.Git", true) }
        set { set(newValue, "Base.Git") }
    }

    static var projectAddMode: ProjectAddMode {
        get { ProjectAddMode(rawValue: value("Base.ProjectAdd", "ask")) ?? .ask }
        set { set(newValue.rawValue, "Base.ProjectAdd") }
    }

    static var autosaveEnabled: Bool {
        get { value("Base.Autosave", true) }
        set { set(newValue, "Base.Autosave") }
    }

    static var autosaveInterval: TimeInterval {
        get { value("Base.AutosaveInterval", 10.0) }
        set { set(newValue, "Base.AutosaveInterval") }
    }

    static var autosaveImmediate: Bool { autosaveEnabled && autosaveInterval == 0 }

    static var trimTrailingWhitespace: Bool {
        get { value("Base.TrimTrailingWhitespace", false) }
        set { set(newValue, "Base.TrimTrailingWhitespace") }
    }

    static var insertFinalNewline: Bool {
        get { value("Base.InsertFinalNewline", false) }
        set { set(newValue, "Base.InsertFinalNewline") }
    }

    static var largeFileLimit: Int {
        get { value("Editor.LargeFileLimit", 1_000_000) }
        set { set(newValue, "Editor.LargeFileLimit") }
    }

    static var terminalCursorBlink: Bool {
        get { value("Terminal.CursorBlink", true) }
        set { set(newValue, "Terminal.CursorBlink") }
    }

    static var terminalCursorBar: Bool {
        get { value("Terminal.CursorBar", false) }
        set { set(newValue, "Terminal.CursorBar") }
    }

    static let bigTabHeightRange: ClosedRange<Double> = 24...56
    static let bigTabWidthRange: ClosedRange<Double> = 32...64

    static var bigTabHeight: CGFloat {
        get { CGFloat(value("BigTab.Height", 32.0)) }
        set { set(min(max(Double(newValue), bigTabHeightRange.lowerBound), bigTabHeightRange.upperBound), "BigTab.Height") }
    }

    static var bigTabWidth: CGFloat {
        get { CGFloat(value("BigTab.Width", 40.0)) }
        set { set(min(max(Double(newValue), bigTabWidthRange.lowerBound), bigTabWidthRange.upperBound), "BigTab.Width") }
    }

    static var bigTabIconSize: CGFloat { max(11, min(bigTabWidth * 0.38, 22)) }

    static func pluginValue(_ id: String, _ key: String) -> String? { defaults.string(forKey: "Plugin.\(id).\(key)") }

    static func setPluginValue(_ id: String, _ key: String, _ value: String?) { set(value, "Plugin.\(id).\(key)") }

    private static let editorKeys: [String] = ["Editor.Foreground", "Editor.Font", "Editor.FontSize", "Editor.LineSpacing", "Editor.Wrap",
                                               "Toast.Duration", "Toast.Size", "Terminal.CursorBlink", "Terminal.CursorBar", "BigTab.Height",
                                               "BigTab.Width", "Accent.Enabled", "Accent.Color", wallpaperKey, wallpaperImageKey] + Surface.selectable.map(\.key)
        + Surface.selectable.flatMap { [$0.transparencyOnKey, $0.transparencyKey] }

    static func resetEditor() {
        editorKeys.forEach { defaults.removeObject(forKey: $0) }
        changed()
    }

    static func editorSnapshot() -> [String: Any] {
        var snapshot: [String: Any] = [:]
        for key in editorKeys { if let value = defaults.object(forKey: key) { snapshot[key] = value } }
        return snapshot
    }

    static func restoreEditor(_ snapshot: [String: Any]) {
        for key in editorKeys {
            if let value = snapshot[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        changed()
    }

    static var font: NSFont {
        NSFont(name: fontName, size: fontSize) ?? .monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    static var background: NSColor { editorFill }

    static var borderColor: NSColor { surfaceFill(.border) ?? .separatorColor }

    static var editorFill: NSColor { surfaceFill(.editor) ?? .textBackgroundColor }

    static var editorIsDark: Bool {
        if let color = surfaceColor(.editor) { return color.isDark }
        return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    static var foreground: NSColor {
        if let color = NSColor(hex: foregroundHex) { return color }
        guard let bg = surfaceColor(.editor) else { return .textColor }
        return bg.isDark ? NSColor(white: 0.92, alpha: 1) : NSColor(white: 0.1, alpha: 1)
    }

    private static var lineHeightCache: (font: NSFont, height: CGFloat)?

    static var lineHeight: CGFloat {
        let font = font
        if let cache = lineHeightCache, cache.font == font { return cache.height }
        let layout = NSLayoutManager()
        let japanese = NSFont(name: "HiraginoSans-W3", size: font.pointSize).map(layout.defaultLineHeight) ?? 0
        let height = ceil(max(layout.defaultLineHeight(for: font), japanese))
        lineHeightCache = (font, height)
        return height
    }

    static var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let height = lineHeight
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.lineSpacing = lineSpacing
        return style
    }
}
