import AppKit

enum RelaunchSession {
    struct Window: Codable, Equatable {
        var project: Project
        var files: [String]
        var current: String?
        var cursor: Int
        var session: EditorSession?
    }

    private static let key = "Relaunch.Session"

    static func capture(_ editors: [EditorWindowController]) -> [Window] {
        editors.map { editor in
            Window(project: editor.project, files: editor.openURLs.map(\.path), current: editor.fileURL?.path,
                   cursor: editor.fileURL == nil ? 0 : editor.textView.selectedRange().location,
                   session: editor.captureSession(outside: true))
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
        for window in windows where FileManager.default.fileExists(atPath: window.project.path) {
            let editor = open(window.project)
            guard SessionCoordinator.claim(editor, as: .relaunch) else { continue }
            let session = window.session ?? EditorSession(legacy: LegacySession(left: window.files, leftSelected: window.current,
                                                                                cursors: window.current.map { [$0: [window.cursor, 0]] } ?? [:]))
            SessionCoordinator.restore(editor, from: try? JSONEncoder().encode(session))
        }
    }
}
