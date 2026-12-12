import AppKit

private let pluginID = "zen-mode"
private var monitor: Any?

private func toggle() {
    let width = Host.setting(pluginID, "width").flatMap(Double.init).map { Int($0) } ?? 0
    let state = Host.focus(mode: 2, columns: width, fullScreen: Host.setting(pluginID, "fullScreen") == "true")
    if state >= 0 { Host.setButtonActive("toggle", state == 1) }
}

@_cdecl("flarestack_plugin_load_c")
public func flarestackPluginLoadC(_ hostVersion: Int32) -> Int32 {
    guard hostVersion >= 3 else { return 1 }
    Host.registerButton("toggle", symbol: "rectangle.center.inset.filled", tip: "集中モード（⌥⌘Z）", top: true) { _ in toggle() }
    Host.registerCommand("toggle", "集中モードの切り替え（⌥⌘Z）") { _ in toggle() }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard event.window?.tabbingIdentifier == "FlareStackIDE.Editor",
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .option],
              event.charactersIgnoringModifiers?.lowercased() == "z" || event.keyCode == 6 else { return event }
        toggle()
        return nil
    }
    return 0
}
