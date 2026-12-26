import AppKit
import Darwin

enum PluginGuard {
    private static let capacity = 128
    private static let markers = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: capacity)
    private static let lines = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: capacity)
    private static let frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 256)
    private static var count = 0
    private static var fd: Int32 = -1
    private static let disabledKey = "Plugins.Disabled"
    private static let threshold = 2
    private static var notified: Set<String> = []
    private(set) static var crashedLastTime: [String] = []
    private(set) static var safeMode = false
    private static let pendingKey = "Launch.Pending"
    private static let failuresKey = "Launch.Failures"
    private static let safeModeFailures = 2
    private static let stableAfter: TimeInterval = 20

    private static var logURL: URL { PluginStore.directory.appendingPathComponent("crash.log") }

    private static func countKey(_ id: String) -> String { "Plugins.Crashes.\(id)" }

    static var disabled: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: disabledKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: disabledKey) }
    }

    static func isDisabled(_ id: String) -> Bool { safeMode || disabled.contains(id) }

    private static func beginLaunch() {
        let defaults = UserDefaults.standard
        let failures = defaults.integer(forKey: failuresKey) + (defaults.bool(forKey: pendingKey) ? 1 : 0)
        defaults.set(failures, forKey: failuresKey)
        defaults.set(true, forKey: pendingKey)
        safeMode = failures >= safeModeFailures
        DispatchQueue.main.asyncAfter(deadline: .now() + stableAfter) { markStable() }
    }

    private static func markStable() {
        Updater.markHealthy()
        UserDefaults.standard.removeObject(forKey: pendingKey)
        UserDefaults.standard.removeObject(forKey: failuresKey)
    }

    private static func notifySafeMode() {
        guard !notified.contains("safe-mode") else { return }
        notified.insert("safe-mode")
        Toasts.post("セーフモードで起動しています", message: "\(appName) が続けて終了したため、プラグインを読み込んでいません。「通常モードで再起動」で戻せます",
                    actions: [("通常モードで再起動", { markStable(); Updater.relaunch() })])
    }

    static func enable(_ id: String) {
        disabled.remove(id)
        UserDefaults.standard.removeObject(forKey: countKey(id))
        notified.remove(id)
        NativePlugins.invalidate()
        NotificationCenter.default.post(name: .pluginsChanged, object: nil)
    }

    static func clear(_ id: String) {
        disabled.remove(id)
        UserDefaults.standard.removeObject(forKey: countKey(id))
        notified.remove(id)
    }

    static func install() {
        beginLaunch()
        let previous = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        let ids = Array(Set(previous.split(separator: "\n").map(String.init))).sorted()
        crashedLastTime = ids
        for id in ids where !safeMode {
            let crashes = UserDefaults.standard.integer(forKey: countKey(id)) + 1
            UserDefaults.standard.set(crashes, forKey: countKey(id))
            guard crashes >= threshold else { continue }
            if let previous = PluginStore.previousVersion(id), let current = PluginStore.installed(id),
               (try? PluginStore.rollback(id)) != nil {
                UserDefaults.standard.removeObject(forKey: countKey(id))
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    Toasts.post("\(current.name) を v\(previous.version) に戻しました",
                                message: "v\(current.version) で \(appName) が続けて終了したため、前の版に戻しました")
                }
            } else {
                disabled.insert(id)
            }
        }
        _ = (markers, lines, frames, count)
        try? FileManager.default.createDirectory(at: PluginStore.directory, withIntermediateDirectories: true)
        fd = open(logURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0o644)
        for signal in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
            Darwin.signal(signal) { number in
                PluginGuard.record()
                Darwin.signal(number, SIG_DFL)
                raise(number)
            }
        }
        NSSetUncaughtExceptionHandler { exception in
            PluginGuard.record(exception.callStackReturnAddresses.map { UnsafeMutableRawPointer(bitPattern: $0.uintValue) })
        }
        if safeMode { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { notifySafeMode() } }
        guard !ids.isEmpty else { return }
        CrashReport.collect(ids)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { reportPrevious(ids) }
    }

    static func crashCount(_ id: String) -> Int { UserDefaults.standard.integer(forKey: countKey(id)) }

    private static func reportPrevious(_ ids: [String]) {
        for id in ids where !isDisabled(id) {
            let name = PluginStore.info(id)?.name ?? id
            Toasts.post("前回 \(name) が原因で \(appName) が終了しました", message: "もう一度終了すると、このプラグインを自動で止めます",
                        actions: CrashReport.actions(for: id))
        }
    }

    static func loaded(_ id: String) {
        let marker = "/Plugins/\(id)/\(NativePlugins.binary)"
        let known = UnsafeBufferPointer(start: markers, count: count).contains { $0.map { String(cString: $0) } == marker }
        guard count < capacity, !known else { return }
        markers[count] = strdup(marker)
        lines[count] = strdup(id + "\n")
        count += 1
    }

    static func cleanExit() {
        markStable()
        for i in 0..<count {
            guard let line = lines[i] else { continue }
            UserDefaults.standard.removeObject(forKey: countKey(String(cString: line).trimmingCharacters(in: .newlines)))
        }
        if fd >= 0 { ftruncate(fd, 0) }
    }

    static func workerCrashed(_ info: PluginInfo) {
        let crashes = UserDefaults.standard.integer(forKey: countKey(info.id)) + 1
        UserDefaults.standard.set(crashes, forKey: countKey(info.id))
        guard crashes >= threshold else {
            Toasts.post("\(info.name) の処理が異常終了しました", message: "\(appName) 本体は動き続けています。もう一度起きると、このプラグインを止めます")
            return
        }
        disabled.insert(info.id)
        NativePlugins.invalidate()
        NotificationCenter.default.post(name: .pluginsChanged, object: nil)
        notifyDisabled(info)
    }

    static func noteHang(_ id: String) {
        guard fd >= 0, let data = (id + "\n").data(using: .utf8) else { return }
        data.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
    }

    static func stopSlow(_ id: String) {
        guard !disabled.contains(id) else { return }
        disabled.insert(id)
        NativePlugins.invalidate()
        NotificationCenter.default.post(name: .pluginsChanged, object: nil)
        let name = PluginStore.info(id)?.name ?? id
        Toasts.post("\(name) を止めました", message: "反応が遅い処理が続いたため、このプラグインを止めています。\(appName) 本体は動き続けています",
                    actions: [("有効にする", { enable(id) })])
    }

    static func notifyDisabled(_ info: PluginInfo) {
        if safeMode { return notifySafeMode() }
        guard !notified.contains(info.id) else { return }
        notified.insert(info.id)
        Toasts.post("\(info.name) を止めています", message: "このプラグインが原因で \(appName) が続けて終了したため、読み込んでいません",
                    actions: [("有効にする", { enable(info.id) })] + CrashReport.actions(for: info.id))
    }

    private static func match(_ frame: UnsafeMutableRawPointer?) -> Bool {
        var info = Dl_info()
        guard let frame, dladdr(frame, &info) != 0, let name = info.dli_fname else { return false }
        for i in 0..<count {
            guard let marker = markers[i], strstr(name, marker) != nil, let line = lines[i] else { continue }
            _ = write(fd, line, strlen(line))
            return true
        }
        return false
    }

    fileprivate static func record() {
        guard fd >= 0, count > 0 else { return }
        let depth = backtrace(frames, 256)
        for i in 0..<Int(depth) where match(frames[i]) { return }
    }

    fileprivate static func record(_ addresses: [UnsafeMutableRawPointer?]) {
        guard fd >= 0, count > 0 else { return }
        for address in addresses where match(address) { return }
    }
}
