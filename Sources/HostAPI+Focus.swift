import AppKit

enum FocusLayout {
    static let defaultInset = NSSize(width: 6, height: 6)

    private final class State {
        var columns = 0
        var enteredFullScreen = false
        var observers: [NSObjectProtocol] = []
        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    private static let states = NSMapTable<EditorWindowController, State>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    private static func state(for editor: EditorWindowController) -> State {
        if let state = states.object(forKey: editor) { return state }
        let state = State()
        editor.scrollView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        state.observers = [
            center.addObserver(forName: NSView.frameDidChangeNotification, object: editor.scrollView, queue: .main) { [weak editor] _ in
                if let editor { layout(editor) }
            },
            center.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak editor] _ in
                if let editor { layout(editor) }
            },
        ]
        states.setObject(state, forKey: editor)
        return state
    }

    @discardableResult
    static func set(_ editor: EditorWindowController, on: Bool, columns: Int, fullScreen: Bool) -> Bool {
        guard let window = editor.window else { return editor.focusMode }
        let state = state(for: editor)
        state.columns = columns
        editor.setFocusMode(on)
        let isFull = window.styleMask.contains(.fullScreen)
        if on, fullScreen, !isFull {
            state.enteredFullScreen = true
            window.toggleFullScreen(nil)
        } else if !on, state.enteredFullScreen {
            state.enteredFullScreen = false
            if isFull { window.toggleFullScreen(nil) }
        }
        layout(editor)
        return editor.focusMode
    }

    static func layout(_ editor: EditorWindowController) {
        let textView = editor.textView
        let columns = states.object(forKey: editor)?.columns ?? 0
        guard editor.focusMode, columns > 0 else {
            if textView.textContainerInset != defaultInset { textView.textContainerInset = defaultInset }
            return
        }
        let charWidth = (" " as NSString).size(withAttributes: [.font: Settings.font]).width
        let visible = editor.scrollView.contentView.bounds.width
        let side = max(defaultInset.width, floor((visible - CGFloat(columns) * charWidth) / 2))
        let inset = NSSize(width: side, height: defaultInset.height)
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
    }
}

extension HostAPI {
    static func terminalSelected(_ text: String) {
        let json = (try? JSONSerialization.data(withJSONObject: ["text": text])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        for listener in listeners where listener.event == "terminal_selection" {
            CAPIWatchdog.run(listener.plugin) { json.withCString { listener.callback(listener.context, $0) } }
        }
    }
}

@_cdecl("flarestack_host_focus")
func flarestackHostFocus(_ mode: Int32, _ columns: Int32, _ fullScreen: Int32) -> Int32 {
    guard !HostAPI.callerRetired, let editor = HostAPI.editor else { return -1 }
    let on = mode == 2 ? !editor.focusMode : mode == 1
    return FocusLayout.set(editor, on: on, columns: Int(max(columns, 0)), fullScreen: fullScreen != 0) ? 1 : 0
}

@_cdecl("flarestack_host_set_button_active")
func flarestackHostSetButtonActive(_ id: UnsafePointer<CChar>?, _ active: Int32) -> Int32 {
    guard let id = HostAPI.text(id), let plugin = HostAPI.caller(), let editor = HostAPI.editor,
          let addon = CAPIWindowAddon.addon(for: editor, plugin: plugin) else { return -1 }
    return addon.setActive(id, active != 0) ? 0 : -1
}
