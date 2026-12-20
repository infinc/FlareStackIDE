import AppKit

final class Diagnostics: NSObject {
    static let shared = Diagnostics()

    static func report() -> String {
        var lines: [String] = []
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        lines.append("\(appName) v\(AppUpdate.shared.currentVersion.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))) (\(currentArch))")
        lines.append("macOS \(os)")
        lines.append("API: Swift \(NativePlugins.apiVersion) / C \(HostAPI.version)")
        if PluginGuard.safeMode { lines.append("Safe mode: yes") }
        let pending = Recovery.pending().count
        if pending > 0 { lines.append("Recovery stashes: \(pending)") }
        lines.append("")
        lines.append("Plugins:")
        for id in PluginStore.installedIDs {
            guard let info = PluginStore.installed(id) else { continue }
            let kind = info.isNative ? (PluginStore.rawManifest(id)?["abi"] as? String == "c" ? "C" : "Swift") : "JS"
            var note: [String] = []
            if PluginGuard.disabled.contains(id) { note.append("stopped") }
            if PluginGuard.crashCount(id) > 0 { note.append("crashes: \(PluginGuard.crashCount(id))") }
            if let reason = PluginStore.compatibility(info) { note.append("incompatible: \(reason)") }
            lines.append("- \(id) v\(info.version) [\(kind)]" + (note.isEmpty ? "" : " " + note.joined(separator: " / ")))
        }
        let log = (try? String(contentsOf: PluginStore.directory.appendingPathComponent("crash.log"), encoding: .utf8)) ?? ""
        let tail = log.split(separator: "\n").suffix(20)
        if !tail.isEmpty {
            lines.append("")
            lines.append("crash.log (plugins found after the last abnormal exit):")
            lines.append(contentsOf: tail.map { "- \($0)" })
        }
        return CrashReport.redact(lines.joined(separator: "\n"))
    }

    @objc func copyReport(_ sender: Any?) {
        let text = Diagnostics.report()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Toasts.post("診断情報をコピーしました", message: "版・OS・プラグインの版と状態を、個人のパスや鍵を伏せてコピーしました。Issue に貼れます")
    }
}
