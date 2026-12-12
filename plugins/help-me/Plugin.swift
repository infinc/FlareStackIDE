import Foundation

@_cdecl("flarestack_plugin_load_c")
public func flarestackPluginLoadC(_ hostVersion: Int32) -> Int32 {
    guard hostVersion >= 2 else { return 1 }
    Host.registerButton("undo", symbol: "arrow.uturn.backward", tip: "巻き戻す", top: true) { _ in
        if Host.perform("undo") == 1 { Host.toast("これ以上戻せません") }
    }
    Host.registerButton("redo", symbol: "arrow.uturn.forward", tip: "やり直す", top: true) { _ in
        if Host.perform("redo") == 1 { Host.toast("これ以上進めません") }
    }
    return 0
}
