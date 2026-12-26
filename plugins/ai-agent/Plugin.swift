import AppKit
@testable import FlareStackIDE

final class AgentPlugin: NativePlugin, PluginSettingsProviding {
    let id = AgentAddon.pluginID
    func windowAddon(for editor: EditorWindowController) -> WindowAddon? { AgentAddon(editor: editor) }
    func settingsView() -> NSView? { AgentSettingsView() }
}

@_cdecl("flarestack_plugin_load")
public func flarestackPluginLoad() { NativePlugins.register(AgentPlugin()) }
