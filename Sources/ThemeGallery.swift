import AppKit

final class ThemePreview: NSObject, NSMenuDelegate {
    static let shared = ThemePreview()
    private var snapshot: Settings.ThemeSnapshot?

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        guard let item, let preview = item.representedObject as? ThemePreviewable else { return }
        if snapshot == nil { snapshot = Settings.themeSnapshot() }
        preview.previewTheme()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard let snapshot else { return }
        self.snapshot = nil
        Settings.restoreTheme(snapshot)
    }
}

protocol ThemePreviewable {
    func previewTheme()
}

struct BuiltinThemeChoice: ThemePreviewable {
    let index: Int
    func previewTheme() { Settings.applyTheme(index) }
}

struct UserThemeChoice: ThemePreviewable {
    let index: Int
    func previewTheme() { Settings.applyUserTheme(index) }
}

struct GalleryThemeChoice: ThemePreviewable {
    let theme: UserTheme
    func previewTheme() { Settings.previewTheme(theme) }
}

enum ThemeGallery {
    private(set) static var themes: [UserTheme] = []
    private(set) static var loaded = false
    private static var loading = false

    static var url: URL { PluginStore.source.appendingPathComponent("themes.json") }

    static func load(_ done: @escaping () -> Void = {}) {
        guard !loading else { return }
        loading = true
        URLSession.shared.dataTask(with: URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 15)) { data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let parsed = ok ? data.flatMap(parse) : nil
            DispatchQueue.main.async {
                loading = false
                if let parsed {
                    themes = parsed
                    loaded = true
                }
                done()
            }
        }.resume()
    }

    static func parse(_ data: Data) -> [UserTheme]? {
        guard let list = try? JSONDecoder().decode([UserTheme].self, from: data) else { return nil }
        let hex = try! NSRegularExpression(pattern: "^(#[0-9A-Fa-f]{6})?$")
        func valid(_ text: String) -> Bool { hex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        return list.filter { theme in
            !theme.name.isEmpty && theme.name.count <= 60 && theme.colors.count == Surface.allCases.count
                && (theme.colors + [theme.foreground] + theme.palette).allSatisfy(valid)
        }
    }
}
