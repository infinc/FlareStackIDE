@testable import FlareStackIDE

@_cdecl("flarestack_plugin_load")
public func flarestackPluginLoad() { NativePlugins.register(NotebookPlugin()) }
