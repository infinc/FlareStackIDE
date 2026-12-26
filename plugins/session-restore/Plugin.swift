import AppKit
@testable import FlareStackIDE

final class SessionRestorePlugin: NativePlugin {
    let id = "session-restore"
    func windowAddon(for editor: EditorWindowController) -> WindowAddon? {
        editor.projectDirectory == nil ? nil : SessionRestoreAddon(editor: editor)
    }
}

final class SessionRestoreAddon: NSObject, WindowAddon {
    private weak var editor: EditorWindowController?
    private let key: String
    private var restored = false
    private var work: DispatchWorkItem?

    init(editor: EditorWindowController) {
        self.editor = editor
        key = "Plugin.session-restore.\(editor.baseDirectory.standardizedFileURL.path)"
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(selectionChanged(_:)), name: NSTextView.didChangeSelectionNotification, object: nil)
        center.addObserver(self, selector: #selector(scheduleSave), name: NSView.boundsDidChangeNotification, object: editor.scrollView.contentView)
        center.addObserver(self, selector: #selector(scheduleSave), name: .editorLayoutChanged, object: editor)
        center.addObserver(self, selector: #selector(save), name: NSApplication.willTerminateNotification, object: nil)
        editor.scrollView.contentView.postsBoundsChangedNotifications = true
        DispatchQueue.main.async { [weak self] in self?.restore() }
    }

    private func restore() {
        defer { restored = true }
        guard let editor, editor.openURLs.isEmpty, SessionCoordinator.claim(editor, as: .plugin) else { return }
        SessionCoordinator.restore(editor, from: UserDefaults.standard.data(forKey: key))
    }

    @objc private func save() {
        work?.cancel()
        work = nil
        guard restored, let editor, let data = try? JSONEncoder().encode(editor.captureSession(outside: false)) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    @objc private func scheduleSave() {
        guard restored else { return }
        work?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.save() }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    @objc private func selectionChanged(_ note: Notification) {
        guard let window = (note.object as? NSTextView)?.window, window === editor?.window else { return }
        scheduleSave()
    }

    func fileOpened() { scheduleSave() }

    func textChanged() { scheduleSave() }

    func bufferClosed(_ url: URL) { scheduleSave() }

    func detach() {
        save()
        NotificationCenter.default.removeObserver(self)
    }
}

@_cdecl("flarestack_plugin_load")
public func flarestackPluginLoad() { NativePlugins.register(SessionRestorePlugin()) }
