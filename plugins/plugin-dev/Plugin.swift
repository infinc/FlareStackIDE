import AppKit
@testable import FlareStackIDE

final class PluginDevPlugin: NativePlugin {
    let id = "plugin-dev"
    func windowAddon(for editor: EditorWindowController) -> WindowAddon? { DevPanel(editor: editor) }
}

@_cdecl("flarestack_plugin_load")
public func flarestackPluginLoad() { NativePlugins.register(PluginDevPlugin()) }
