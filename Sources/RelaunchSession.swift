import AppKit

enum RelaunchSession {
    struct Window: Codable, Equatable {
        var project: Project
        var files: [String]
        var current: String?
        var cursor: Int
    }

    private static let key = "Relaunch.Session"

    static func capture(_ editors: [EditorWindowController]) -> [Window] {
        editors.map { editor in
            Window(project: editor.project, files: editor.openURLs.map(\.path), current: editor.fileURL?.path,
                   cursor: editor.fileURL == nil ? 0 : editor.textView.selectedRange().location)
        }
    }

    static func save() {
        let editors = NSApp.orderedWindows.compactMap { $0.windowController as? EditorWindowController }.reversed()
        editors.forEach { _ = $0.saveAll() }
        UserDefaults.standard.set(try? JSONEncoder().encode(capture(Array(editors))), forKey: key)
    }

    static func take() -> [Window] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        UserDefaults.standard.removeObject(forKey: key)
        return (try? JSONDecoder().decode([Window].self, from: data)) ?? []
    }

    static func restore(_ windows: [Window], open: (Project) -> EditorWindowController) {
        let tabs = !PluginStore.isInstalled("session-restore")
        let fm = FileManager.default
        for window in windows where fm.fileExists(atPath: window.project.path) {
            let editor = open(window.project)
            guard tabs else { continue }
            window.files.filter { fm.fileExists(atPath: $0) }.forEach { editor.open(URL(fileURLWithPath: $0)) }
            guard let current = window.current, fm.fileExists(atPath: current) else { continue }
            editor.open(URL(fileURLWithPath: current))
            let length = (editor.textView.string as NSString).length
            editor.textView.setSelectedRange(NSRange(location: min(window.cursor, length), length: 0))
            editor.textView.scrollRangeToVisible(editor.textView.selectedRange())
        }
    }
}
