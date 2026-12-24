import AppKit

enum PluginDevReload {
    static var drainLimit: TimeInterval = 5

    static func swap(_ id: String, to record: PluginDev.Record?, completion: @escaping (PluginDev.Outcome) -> Void) {
        let name = PluginStore.installed(id)?.name ?? id
        if NativePlugins.isLoaded(id), HostAPI.image(id) == nil {
            return finishLater(id, record, "\(name) は動いたまま入れ替えられない種類です。再起動すると切り替わります", completion)
        }
        guard let old = HostAPI.image(id) else { return switchOver(id, record, completion) }
        if let record, PluginStore.manifestObject(try? Data(contentsOf: PluginDev.folder(of: record).appendingPathComponent("plugin.json"))).map(HostAPI.isCABI) == true {
            let file = PluginDev.folder(of: record).appendingPathComponent(NativePlugins.binary)
            if let reason = HostAPI.inspect(file) { return completion(.failed(reason)) }
        }
        guard let unload = old.unload else {
            return finishLater(id, record, "\(name) に flarestack_plugin_unload_c がないため、動いたまま入れ替えられません。再起動すると切り替わります", completion)
        }
        HostAPI.setState(old, .draining)
        WorkerPipes.stopAll(for: old)
        drain(old, until: Date().addingTimeInterval(drainLimit)) { finished in
            guard finished else {
                HostAPI.setState(old, .active)
                return completion(.failed("\(name) の処理が \(Int(drainLimit)) 秒以内に終わらないため、入れ替えを中止しました。前の版を使い続けます"))
            }
            let status = unload()
            HostAPI.setState(old, .unloaded)
            detach(id)
            guard status == 0 else {
                NativePlugins.block(id)
                let message = "\(name) を安全に終了できませんでした（\(status)）。このプラグインを止めました。再起動すると使えます"
                return finishLater(id, record, message, completion)
            }
            switchOver(id, record, completion)
        }
    }

    private static func drain(_ image: HostAPI.Image, until limit: Date, _ done: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            if HostAPI.running(image) == 0 { return done(true) }
            guard Date() < limit else { return done(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { drain(image, until: limit, done) }
        }
    }

    private static func detach(_ id: String) {
        NativePlugins.forget(id)
        NativePlugins.suspended.insert(id)
        PluginStore.developmentChanged()
        HostAPI.unregister(id)
        NativePlugins.suspended.remove(id)
    }

    private static func finishLater(_ id: String, _ record: PluginDev.Record?, _ message: String, _ completion: (PluginDev.Outcome) -> Void) {
        do { try PluginDev.commit(id, record) } catch { return completion(.failed(error.localizedDescription)) }
        PluginStore.developmentChanged()
        completion(.restartNeeded(message))
    }

    private static func switchOver(_ id: String, _ record: PluginDev.Record?, _ completion: (PluginDev.Outcome) -> Void) {
        do { try PluginDev.commit(id, record) } catch {
            PluginStore.developmentChanged()
            return completion(.failed(error.localizedDescription))
        }
        NativePlugins.forget(id)
        PluginGuard.clear(id)
        CAPIWatchdog.reset(id)
        ScriptExtension.discardRenderers(id)
        if let name = PluginStore.installed(id)?.name { PluginFault.reset(name) }
        PluginStore.developmentChanged()
        _ = NativePlugins.active
        guard record != nil, NativePlugins.failedToLoad(id) else { return completion(.applied) }
        NativePlugins.block(id)
        completion(.restartNeeded("新しい版の初期化に失敗したため、止めました。直してから再起動してください"))
    }
}

extension HostAPI {
    enum ImageState { case active, draining, unloaded }

    final class Image {
        let id: String
        let path: String
        let unload: (() -> Int32)?
        fileprivate var state = ImageState.active
        fileprivate var running = 0

        init(id: String, path: String, unload: (() -> Int32)?) {
            self.id = id
            self.path = path
            self.unload = unload
        }
    }

    private typealias Unload = @convention(c) () -> Int32
    private static let imageLock = NSLock()
    private static var images: [String: Image] = [:]
    private static var imagesByPath: [String: Image] = [:]

    static func image(_ id: String) -> Image? {
        imageLock.lock(); defer { imageLock.unlock() }
        return images[id]
    }

    static func addImage(_ id: String, entry: UnsafeMutableRawPointer, handle: UnsafeMutableRawPointer) -> Image {
        var info = Dl_info()
        let path = dladdr(entry, &info) != 0 ? info.dli_fname.map { String(cString: $0) } ?? "" : ""
        let unload = dlsym(handle, "flarestack_plugin_unload_c").map { symbol in { unsafeBitCast(symbol, to: Unload.self)() } }
        let image = Image(id: id, path: path, unload: unload)
        imageLock.lock()
        images[id] = image
        imagesByPath[path] = image
        imageLock.unlock()
        return image
    }

    static func setState(_ image: Image, _ state: ImageState) {
        imageLock.lock(); defer { imageLock.unlock() }
        image.state = state
        if state == .unloaded, images[image.id] === image { images[image.id] = nil }
    }

    static func state(_ image: Image) -> ImageState {
        imageLock.lock(); defer { imageLock.unlock() }
        return image.state
    }

    static func running(_ image: Image) -> Int {
        imageLock.lock(); defer { imageLock.unlock() }
        return image.running
    }

    static func enter(_ image: Image) -> Bool {
        imageLock.lock(); defer { imageLock.unlock() }
        guard image.state == .active else { return false }
        image.running += 1
        return true
    }

    static func leave(_ image: Image) {
        imageLock.lock(); defer { imageLock.unlock() }
        image.running -= 1
    }

    static func callerImage() -> Image? {
        for address in Thread.callStackReturnAddresses.dropFirst() {
            var info = Dl_info()
            guard let pointer = UnsafeRawPointer(bitPattern: address.uintValue), dladdr(pointer, &info) != 0, let name = info.dli_fname,
                  strstr(name, "/" + NativePlugins.binary) != nil else { continue }
            let path = String(cString: name)
            imageLock.lock(); defer { imageLock.unlock() }
            return imagesByPath[path]
        }
        return nil
    }

    static var callerRetired: Bool { callerImage().map { state($0) == .unloaded } ?? false }

    static func inspect(_ file: URL) -> String? {
        guard let handle = dlopen(file.path, RTLD_NOW | RTLD_LOCAL) else { return dlerror().map { String(cString: $0) } ?? "読み込めません" }
        return dlsym(handle, "flarestack_plugin_load_c") == nil ? "flarestack_plugin_load_c がありません" : nil
    }

    static func unregister(_ id: String) {
        removeCommands(of: id)
        buttons.removeAll { $0.plugin == id }
        listeners.removeAll { $0.plugin == id }
        let marked = markedLines.removeValue(forKey: id) != nil
        for case let editor as EditorWindowController in (NSApp?.windows ?? []).compactMap(\.windowController) {
            for owner in ["capi.\(id)", "capi.range.\(id)"] { CodeView.setBackgrounds([], owner: owner, in: editor.textView) }
            if marked { NotificationCenter.default.post(name: wordMarks, object: editor.textView, userInfo: ["lines": Set<Int>()]) }
        }
    }
}
