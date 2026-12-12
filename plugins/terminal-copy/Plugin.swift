import AppKit

@_cdecl("flarestack_plugin_load_c")
public func flarestackPluginLoadC(_ hostVersion: Int32) -> Int32 {
    guard hostVersion >= 3 else { return 1 }
    let ok = Host.onEvent("terminal_selection") { _, json in
        guard let json, let text = WorkerJSON.decode(json)["text"] as? String, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    return ok ? 0 : 1
}
