import AppKit

protocol CodeEditing: AnyObject {
    var textView: NSTextView { get }
    var scrollView: NSScrollView { get }
    var fileURL: URL? { get }
    var tabStrip: TabStrip? { get }
    var projectDirectory: URL? { get }
    var openTexts: [(url: URL, text: String)] { get }
    func closeAllTabs()
}

protocol TabClosing: AnyObject {
    func closeTabs(keeping: Set<URL>)
}

protocol OverlayHosting: AnyObject {
    func addOverlay(_ view: NSView)
    func removeOverlay(_ view: NSView)
    func setOverlayInset(_ inset: CGFloat)
}

protocol TextDecorating: AnyObject {
    func decorate(_ layout: NSLayoutManager)
}

protocol TextAddon: AnyObject {
    var priority: Int { get }
    func shouldChange(_ range: NSRange, text: String) -> Bool
    func doCommand(_ selector: Selector) -> Bool
    func selectionChanged()
    func textChanged()
    func fileOpened()
    func storageChanged()
    func treeChanged()
    func dismiss()
    func detach()
}

extension TextAddon {
    var priority: Int { 0 }
    func shouldChange(_ range: NSRange, text: String) -> Bool { true }
    func doCommand(_ selector: Selector) -> Bool { false }
    func selectionChanged() {}
    func textChanged() {}
    func fileOpened() {}
    func storageChanged() {}
    func treeChanged() {}
    func dismiss() {}
    func detach() {}
}

protocol WindowAddon: AnyObject {
    func fileOpened()
    func storageChanged()
    func textChanged()
    func bufferClosed(_ url: URL)
    func decorate(_ layout: NSLayoutManager)
    func detach()
}

extension WindowAddon {
    func fileOpened() {}
    func storageChanged() {}
    func textChanged() {}
    func bufferClosed(_ url: URL) {}
    func decorate(_ layout: NSLayoutManager) {}
    func detach() {}
}

protocol FileWindow: NSWindowController {
    var documentURL: URL { get }
    var onClose: (() -> Void)? { get set }
    func save()
}

protocol NativePlugin: AnyObject {
    var id: String { get }
    var opensFiles: Bool { get }
    func textAddon(for code: CodeEditing) -> TextAddon?
    func windowAddon(for editor: EditorWindowController) -> WindowAddon?
    func fileWindow(for url: URL) -> FileWindow?
}

protocol PluginSettingsProviding: AnyObject {
    func settingsView() -> NSView?
}

protocol FileViewing: AnyObject {
    func viewer(for url: URL) -> EditorExtension?
}

protocol CodePreviewing: AnyObject {
    func preview(for url: URL, code: NSView) -> EditorExtension?
}

extension NativePlugin {
    var opensFiles: Bool { false }
    func textAddon(for code: CodeEditing) -> TextAddon? { nil }
    func windowAddon(for editor: EditorWindowController) -> WindowAddon? { nil }
    func fileWindow(for url: URL) -> FileWindow? { nil }
}

enum NativePlugins {
    static let binary = "plugin.dylib"
    static let apiVersion = 12
    private typealias Entry = @convention(c) () -> Void
    private static var loaded: [String: (plugin: NativePlugin?, version: String)] = [:]
    private static var blocked: Set<String> = []
    static var suspended: Set<String> = []
    private static var registering: NativePlugin?
    private static var restartNoted: Set<String> = []
    private static var requested: Set<String> = []
    private static var verified: [String: (version: String, reason: String?)] = [:]

    static func isLoaded(_ id: String) -> Bool { loaded[id]?.plugin != nil }

    static func failedToLoad(_ id: String) -> Bool { loaded[id].map { $0.plugin == nil } ?? false }

    static func block(_ id: String) { blocked.insert(id) }

    static func forget(_ id: String) {
        loaded[id] = nil
        verified[id] = nil
        restartNoted.remove(id)
        invalidate()
    }

    static func register(_ plugin: NativePlugin) { registering = plugin }

    static var loadOrder: [String] {
        let ids = PluginStore.installedIDs
        let present = Set(ids)
        var order: [String] = []
        var done: Set<String> = []
        func visit(_ id: String, _ path: Set<String>) {
            guard !done.contains(id), !path.contains(id), let info = PluginStore.installed(id) else { return }
            let requires = info.requires ?? []
            guard requires.allSatisfy(present.contains) else { return }
            requires.forEach { visit($0, path.union([id])) }
            guard requires.allSatisfy(done.contains) else { return }
            done.insert(id)
            order.append(id)
        }
        ids.forEach { visit($0, []) }
        return order
    }

    private static var activeCache: [NativePlugin]?
    static var enabled = true
    static let projectDisabledKey = "Plugins.ProjectDisabled"

    static func disabled(in project: URL?) -> Set<String> {
        guard let project else { return [] }
        let all = UserDefaults.standard.dictionary(forKey: projectDisabledKey) as? [String: [String]] ?? [:]
        return Set(all[project.standardizedFileURL.path] ?? [])
    }

    static func setEnabled(_ id: String, _ on: Bool, in project: URL) {
        let path = project.standardizedFileURL.path
        var all = UserDefaults.standard.dictionary(forKey: projectDisabledKey) as? [String: [String]] ?? [:]
        var ids = Set(all[path] ?? [])
        if on { ids.remove(id) } else { ids.insert(id) }
        all[path] = ids.isEmpty ? nil : ids.sorted()
        UserDefaults.standard.set(all, forKey: projectDisabledKey)
        NotificationCenter.default.post(name: .pluginsChanged, object: nil)
    }

    static func invalidate() { activeCache = nil }

    static var active: [NativePlugin] {
        if let activeCache { return activeCache }
        let plugins = resolveActive()
        activeCache = plugins
        return plugins
    }

    static func prewarm(then done: @escaping () -> Void) {
        let targets = loadOrder.compactMap { id -> (id: String, info: PluginInfo, folder: URL)? in
            guard loaded[id] == nil, let info = PluginStore.installed(id), info.loadOnOpen != true, !PluginGuard.isDisabled(id) else { return nil }
            let folder = PluginStore.folder(id)
            guard !blocked.contains(id), FileManager.default.fileExists(atPath: folder.appendingPathComponent(binary).path) else { return nil }
            return (id, info, folder)
        }
        guard !targets.isEmpty else { return done() }
        let revisions = targets.map { PluginStore.revision($0.id) }
        DispatchQueue.global(qos: .userInitiated).async {
            var reasons = [String?](repeating: nil, count: targets.count)
            reasons.withUnsafeMutableBufferPointer { buffer in
                DispatchQueue.concurrentPerform(iterations: targets.count) { i in
                    buffer[i] = PluginDev.trustIssue(targets[i].id, info: targets[i].info, files: [binary])
                }
            }
            DispatchQueue.main.async {
                for (i, target) in targets.enumerated() { verified[target.id] = (revisions[i], reasons[i]) }
                _ = active
                done()
            }
        }
    }

    private static func resolveActive() -> [NativePlugin] {
        guard enabled else { return [] }
        return loadOrder.compactMap { id -> NativePlugin? in
            guard !blocked.contains(id), !suspended.contains(id), let info = PluginStore.installed(id) else { return nil }
            let revision = PluginStore.revision(id)
            if info.loadOnOpen == true, loaded[id] == nil, !requested.contains(id) { return nil }
            if let entry = loaded[id] {
                if entry.version != revision, entry.plugin != nil, !restartNoted.contains(id) {
                    restartNoted.insert(id)
                    Toasts.post("\(info.name) v\(info.version) は再起動後に反映されます", message: "開いているファイルは保存してから再起動します",
                                actions: [("今すぐ再起動", { Updater.relaunch() })])
                }
                return entry.plugin
            }
            if PluginGuard.isDisabled(id) {
                PluginGuard.notifyDisabled(info)
                return nil
            }
            let file = PluginStore.folder(id).appendingPathComponent(binary)
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            let prior = verified.removeValue(forKey: id).flatMap { $0.version == revision ? $0 : nil }
            if let reason = PluginStore.compatibility(info) ?? (prior.map { $0.reason } ?? PluginDev.trustIssue(id, info: info, files: [binary])) {
                loaded[id] = (nil, revision)
                Toasts.post("\(info.name) を読み込みませんでした", message: reason)
                return nil
            }
            PluginGuard.loaded(id)
            if HostAPI.isCABI(PluginStore.rawManifest(id)) {
                let bridge = HostAPI.load(file, id: id, name: info.name) ? CAPIPlugin(id: id) : nil
                loaded[id] = (bridge, revision)
                return bridge
            }
            let plugin = load(file, name: info.name)
            loaded[id] = (plugin, revision)
            return plugin
        }
    }

    static func plugin(_ id: String) -> NativePlugin? { active.first { $0.id == id } }

    static func needsRestart(_ id: String) -> Bool {
        guard let entry = loaded[id], entry.plugin != nil else { return false }
        return PluginStore.installed(id) != nil && PluginStore.revision(id) != entry.version
    }

    private static func load(_ file: URL, name: String) -> NativePlugin? {
        guard let handle = dlopen(file.path, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? ""
            Toasts.post("\(name) を読み込めませんでした", message: "\(appName) を最新版にアップデートしてください。\n\(reason)")
            return nil
        }
        guard let symbol = dlsym(handle, "flarestack_plugin_load") else { return nil }
        registering = nil
        unsafeBitCast(symbol, to: Entry.self)()
        defer { registering = nil }
        return registering
    }

    static func selfTestLoad(_ symbol: UnsafeMutableRawPointer) -> NativePlugin? {
        registering = nil
        unsafeBitCast(symbol, to: Entry.self)()
        defer { registering = nil }
        return registering
    }

    static func fileWindow(for url: URL) -> FileWindow? { active.lazy.compactMap { $0.fileWindow(for: url) }.first }

    static func request(for url: URL) {
        let ext = url.pathExtension.lowercased()
        let wanted = Set(PluginStore.installedIDs.filter {
            guard let info = PluginStore.installed($0) else { return false }
            return info.loadOnOpen == true && info.fileExtensions.contains(ext)
        })
        guard !wanted.isSubset(of: requested) else { return }
        requested.formUnion(wanted)
        invalidate()
    }

    static func viewer(for url: URL) -> EditorExtension? {
        let ext = url.pathExtension.lowercased()
        let listed = Set(PluginStore.installedIDs.filter { PluginStore.installed($0)?.fileExtensions.contains(ext) == true })
        request(for: url)
        let viewers = active.compactMap { $0 as? FileViewing & NativePlugin }
        let ordered = viewers.filter { listed.contains($0.id) } + viewers.filter { !listed.contains($0.id) }
        return ordered.lazy.compactMap { $0.viewer(for: url) }.first
    }

    static func codePreview(for url: URL, code: NSView) -> EditorExtension? {
        active.lazy.compactMap { ($0 as? CodePreviewing)?.preview(for: url, code: code) }.first
    }

    static var opensFiles: Bool { active.contains { $0.opensFiles } }
}

final class TextAddons {
    private weak var code: CodeEditing?
    private let only: Set<String>?
    private var items: [(id: String, addon: TextAddon)] = []

    init(code: CodeEditing, only: Set<String>? = nil) {
        self.code = code
        self.only = only
    }

    func sync() {
        guard let code else { return }
        let off = NativePlugins.disabled(in: code.projectDirectory)
        let plugins = NativePlugins.active.filter { (only?.contains($0.id) ?? true) && !off.contains($0.id) }
        let ids = Set(plugins.map(\.id))
        items.filter { !ids.contains($0.id) }.forEach { $0.addon.detach() }
        items.removeAll { !ids.contains($0.id) }
        for plugin in plugins where !items.contains(where: { $0.id == plugin.id }) {
            if let addon = plugin.textAddon(for: code) { items.append((plugin.id, addon)) }
        }
        items.sort { $0.addon.priority > $1.addon.priority }
    }

    func shouldChange(_ range: NSRange, text: String) -> Bool {
        items.reduce(true) { $1.addon.shouldChange(range, text: text) && $0 }
    }

    func doCommand(_ selector: Selector) -> Bool { items.contains { $0.addon.doCommand(selector) } }

    func each(_ body: (TextAddon) -> Void) { items.forEach { body($0.addon) } }

    func decorate(_ layout: NSLayoutManager) { items.forEach { ($0.addon as? TextDecorating)?.decorate(layout) } }

    func detachAll() {
        items.forEach { $0.addon.detach() }
        items = []
    }
}

final class WindowAddons {
    private weak var editor: EditorWindowController?
    private var items: [(id: String, addon: WindowAddon)] = []

    init(editor: EditorWindowController) { self.editor = editor }

    func sync() {
        guard let editor else { return }
        let off = NativePlugins.disabled(in: editor.projectDirectory)
        let plugins = NativePlugins.active.filter { !off.contains($0.id) }
        let ids = Set(plugins.map(\.id))
        items.filter { !ids.contains($0.id) }.forEach { $0.addon.detach() }
        items.removeAll { !ids.contains($0.id) }
        for plugin in plugins where !items.contains(where: { $0.id == plugin.id }) {
            if let addon = plugin.windowAddon(for: editor) { items.append((plugin.id, addon)) }
        }
    }

    func each(_ body: (WindowAddon) -> Void) { items.forEach { body($0.addon) } }

    func detachAll() {
        items.forEach { $0.addon.detach() }
        items = []
    }
}
