import AppKit
import JavaScriptCore
import UniformTypeIdentifiers
import WebKit

extension Notification.Name {
    static let pluginsChanged = Notification.Name("FlareStackIDE.pluginsChanged")
}

struct PluginInfo: Codable {
    let id: String
    let name: String
    let version: String
    let author: String
    let symbol: String
    let summary: String
    let fileExtensions: [String]
    var files: [String]?
    var settings: [PluginSetting]?
    var hashes: [String: String]?
    var apiVersion: Int?
    var requires: [String]?
    var permissions: [String]?
    var category: String?
    var loadOnOpen: Bool?

    var isNative: Bool { files?.contains(NativePlugins.binary) ?? (apiVersion != nil) }
}

enum PluginPermission {
    static let titles: [String: String] = [
        "network": "インターネットへの接続",
        "files": "ファイルの読み書き",
        "process": "外部コマンドの実行",
        "clipboard": "クリップボードの読み取り",
    ]

    static let symbols: [String: String] = [
        "network": "network",
        "files": "doc",
        "process": "terminal",
        "clipboard": "doc.on.clipboard",
    ]

    static func title(_ key: String) -> String { titles[key] ?? key }

    static func icons(_ info: PluginInfo) -> NSView? {
        let keys = (info.permissions ?? []).filter { symbols[$0] != nil }
        guard !keys.isEmpty else { return nil }
        let views: [NSView] = keys.map { key in
            let image = NSImage(systemSymbolName: symbols[key]!, accessibilityDescription: title(key))!
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .regular))!
            let view = NSImageView(image: image)
            view.contentTintColor = .tertiaryLabelColor
            view.toolTip = title(key)
            view.setAccessibilityLabel(title(key))
            return view
        }
        let stack = NSStackView(views: views)
        stack.spacing = 3
        stack.setContentHuggingPriority(.required, for: .horizontal)
        stack.setContentCompressionResistancePriority(.required, for: .horizontal)
        return stack
    }

    static func list(_ info: PluginInfo) -> [String] { (info.permissions ?? []).map(title) }

    static func summary(_ info: PluginInfo) -> String {
        var parts = list(info)
        if info.isNative { parts.insert("Swift のコード（Mac 上で本体と同じ操作ができます）", at: 0) }
        return parts.isEmpty ? "特別な権限は使いません" : parts.joined(separator: "、")
    }

    private static func key(_ id: String) -> String { "Plugins.Granted.\(id)" }

    static func granted(_ id: String) -> Set<String> {
        if let saved = UserDefaults.standard.stringArray(forKey: key(id)) { return Set(saved) }
        return Set(PluginStore.installed(id)?.permissions ?? [])
    }

    static func grant(_ info: PluginInfo) { UserDefaults.standard.set(info.permissions ?? [], forKey: key(info.id)) }

    static func revoke(_ id: String) { UserDefaults.standard.removeObject(forKey: key(id)) }

    static func added(_ info: PluginInfo) -> [String] {
        let have = PluginStore.isInstalled(info.id) ? granted(info.id) : []
        return (info.permissions ?? []).filter { !have.contains($0) }
    }

    static func confirm(_ info: PluginInfo, _ keys: [String]) -> Bool {
        let alert = NSAlert()
        let updating = PluginStore.isInstalled(info.id)
        alert.messageText = updating ? "\(info.name) が新しい権限を求めています" : "\(info.name) に次の権限を許可しますか？"
        alert.informativeText = keys.map { "・" + title($0) }.joined(separator: "\n")
            + (info.isNative ? "\n\nSwift で動くプラグインのため、Mac 上で本体と同じ操作ができます。" : "")
        alert.addButton(withTitle: updating ? "許可して更新" : "許可してインストール")
        alert.addButton(withTitle: "キャンセル")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

struct PluginSetting: Codable {
    let key: String
    let title: String
    let type: String
    let defaultValue: String?
    var options: [String]?
    var min: Double?
    var max: Double?

    enum CodingKeys: String, CodingKey { case key, title, type, options, min, max, defaultValue = "default" }
}

enum FloatCorner: String {
    case topRight = "右上", bottomRight = "右下", topLeft = "左上", bottomLeft = "左下"

    var top: Bool { self == .topRight || self == .topLeft }
    var right: Bool { self == .topRight || self == .bottomRight }
}

protocol EditorExtension: AnyObject {
    var bar: NSView { get }
    var body: NSView { get }
    var floating: Bool { get }
    var corner: FloatCorner { get }
    func update(text: String)
    func applySettings()
}

enum PluginStore {
    private static let scheme = "flarestack-plugin"
    private static let defaultSource = "https://flarestackide.infinc.workers.dev/plugins/"
    private(set) static var remote: [PluginInfo] = loadCache()
    private(set) static var loading = false
    private(set) static var catalogError: Error?
    private static var busy: Set<String> = []
    private static var detailsCache: [String: String] = [:]
    private static var highlighters: [String: Highlighter] = [:]
    private static var notified: [String: String] = [:]
    private static var preapproved: Set<String> = []
    private static var installWaiters: [String: [(Error?) -> Void]] = [:]
    private static var installedCache: [String: PluginInfo?] = [:]
    private static var installedIDsCache: [String]?
    private static var changePending = false
    private static let fileQueue = DispatchQueue(label: "\(appName).plugins.files", qos: .userInitiated, attributes: .concurrent)
    static let otherCategory = "その他"
    static let builtIn: Set<String> = [KeyBindings.retiredPlugin]

    static var source: URL {
        var text = UserDefaults.standard.string(forKey: "Plugins.Source") ?? defaultSource
        if !text.hasSuffix("/") { text += "/" }
        return URL(string: text)!
    }

    static var directoryOverride: URL? { didSet { PluginDev.reset(); invalidate() } }

    static var directory: URL {
        directoryOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName).appendingPathComponent("Plugins")
    }

    private static var cacheURL: URL { directory.appendingPathComponent("index.json") }

    static func publishedFolder(_ id: String) -> URL { directory.appendingPathComponent(id) }

    static func folder(_ id: String) -> URL { PluginDev.folder(id) ?? publishedFolder(id) }

    static func revision(_ id: String) -> String { PluginDev.record(id)?.revision ?? installed(id)?.version ?? "" }

    static func developmentChanged() {
        invalidate()
        highlighters = [:]
        detailsCache = [:]
        NotificationCenter.default.post(name: .pluginsChanged, object: nil)
        NotificationCenter.default.post(name: .pluginDevChanged, object: nil)
    }

    private static func manifest(_ id: String) -> URL { folder(id).appendingPathComponent("plugin.json") }

    static func isSafe(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
            && path.range(of: #"^[A-Za-z0-9._/-]+$"#, options: .regularExpression) != nil
    }

    static func isValidID(_ id: String) -> Bool { id.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil }

    private static var remoteRaw: [String: [String: Any]] = rawCatalog((try? Data(contentsOf: cacheURL)) ?? Data())

    private static func rawCatalog(_ data: Data) -> [String: [String: Any]] {
        let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        return Dictionary(list.compactMap { item in (item["id"] as? String).map { ($0, item) } }, uniquingKeysWith: { a, _ in a })
    }

    private static var rawCache: [String: [String: Any]?] = [:]

    static func manifestObject(_ data: Data?) -> [String: Any]? {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    static func rawManifest(_ id: String) -> [String: Any]? {
        let main = Thread.isMainThread
        if main, let cached = rawCache[id] { return cached ?? remoteRaw[id] }
        var local: [String: Any]?
        if isValidID(id), let data = try? Data(contentsOf: manifest(id)) {
            local = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        if main { rawCache[id] = .some(local) }
        return local ?? remoteRaw[id]
    }

    private static func loadCache() -> [PluginInfo] {
        guard let data = try? Data(contentsOf: cacheURL) else { return [] }
        return ((try? JSONDecoder().decode([PluginInfo].self, from: data)) ?? []).filter { !builtIn.contains($0.id) }
    }

    static func retireBuiltIn() {
        let found = builtIn.filter { FileManager.default.fileExists(atPath: publishedFolder($0).path) }
        guard !found.isEmpty else { return }
        for id in found { try? uninstall(id) }
        invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            Toasts.post("Shortcut は本体に入りました", message: "プラグインを削除しました。割り当てたキーはそのまま使えます（ヘルプ > キーボードショートカット）")
        }
    }

    private static func invalidate() {
        installedCache = [:]
        rawCache = [:]
        installedIDsCache = nil
        NativePlugins.invalidate()
    }

    static let catalogOnlyKey = "catalogOnly"
    private static var installedChanged = false

    private static func changed(catalogOnly: Bool = false) {
        if !catalogOnly {
            invalidate()
            highlighters = [:]
            installedChanged = true
        }
        guard !changePending else { return }
        changePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            changePending = false
            let info: [String: Any]? = installedChanged ? nil : [catalogOnlyKey: true]
            installedChanged = false
            NotificationCenter.default.post(name: .pluginsChanged, object: nil, userInfo: info)
        }
    }

    private static func failure(_ message: String, code: Int = 1) -> Error {
        NSError(domain: appName, code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static var failureReasons: [String: String] = [:]

    static func lastFailure(_ id: String) -> String? { failureReasons[id] }

    static func failureKind(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return "通信" }
        if ns.domain == appName {
            switch ns.code {
            case 2: return "署名・ハッシュ"
            case 3: return "互換性"
            default: break
            }
        }
        return "取得"
    }

    private static func fetch(_ path: String, _ completion: @escaping (Result<Data, Error>) -> Void) {
        fetch(url: source.appendingPathComponent(path), completion)
    }

    private static let etagKey = "Plugins.CatalogETag"

    private static func fetchCatalog(_ completion: @escaping (Result<Data?, Error>, String?) -> Void) {
        var request = URLRequest(url: source.appendingPathComponent("index.json"), cachePolicy: .reloadIgnoringLocalCacheData)
        let saved = (UserDefaults.standard.dictionary(forKey: etagKey) as? [String: String])?[source.absoluteString]
        if let saved, !remote.isEmpty, FileManager.default.fileExists(atPath: cacheURL.path) {
            request.setValue(saved, forHTTPHeaderField: "If-None-Match")
        }
        URLSession.shared.dataTask(with: request) { data, response, error in
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            let result: Result<Data?, Error>
            if error == nil, status == 304 {
                result = .success(nil)
            } else if let data, error == nil, status == 200 {
                result = .success(data)
            } else {
                result = .failure(error ?? failure("取得できませんでした (\(status))\n\(request.url?.absoluteString ?? "")"))
            }
            let etag = http?.value(forHTTPHeaderField: "ETag")
            DispatchQueue.main.async { completion(result, etag) }
        }.resume()
    }

    private static func fetch(url: URL, _ completion: @escaping (Result<Data, Error>) -> Void) {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            let result: Result<Data, Error>
            if let data, error == nil, status == 200 {
                result = .success(data)
            } else {
                result = .failure(error ?? failure("取得できませんでした (\(status))\n\(url.absoluteString)"))
            }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    static func installBundled(then done: @escaping () -> Void) {
        let marker = directory.appendingPathComponent("bundled.stamp")
        guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("Plugins"),
              let stamp = try? String(contentsOf: bundled.appendingPathComponent(".build-stamp"), encoding: .utf8),
              stamp != (try? String(contentsOf: marker, encoding: .utf8)) else { return done() }
        DispatchQueue.global(qos: .userInitiated).async {
            let rejected = copyBundled(bundled)
            try? stamp.write(to: marker, atomically: true, encoding: .utf8)
            DispatchQueue.main.async {
                invalidate()
                done()
                guard !rejected.isEmpty else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    Toasts.post("同梱のプラグイン \(rejected.count) 個をインストールしませんでした", message: rejected.joined(separator: "\n"))
                }
            }
        }
    }

    private static func copyBundled(_ bundled: URL) -> [String] {
        let fm = FileManager.default
        let ids = (try? fm.contentsOfDirectory(atPath: bundled.path))?.filter { isValidID($0) && !builtIn.contains($0) } ?? []
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var rejected: [String] = []
        for id in ids {
            let source = bundled.appendingPathComponent(id)
            guard let data = try? Data(contentsOf: source.appendingPathComponent("plugin.json")),
                  let info = try? JSONDecoder().decode(PluginInfo.self, from: data), info.id == id else { continue }
            let files = info.files ?? ["main.js"]
            guard files.allSatisfy(isSafe) else {
                rejected.append("\(info.name): plugin.json の files に不正なパスがあります")
                continue
            }
            if let reason = compatibility(info, raw: manifestObject(data)).map({ "\(info.name): \($0)" })
                ?? PluginTrust.verifyInstalled(source, info: info, files: files) {
                rejected.append(reason)
                continue
            }
            let staging = directory.appendingPathComponent(".\(id)-bundled-\(UUID().uuidString)")
            guard (try? fm.copyItem(at: source, to: staging)) != nil else { continue }
            if fm.fileExists(atPath: publishedFolder(id).path) {
                if (try? fm.replaceItemAt(publishedFolder(id), withItemAt: staging)) == nil { try? fm.removeItem(at: staging) }
            } else if (try? fm.moveItem(at: staging, to: publishedFolder(id))) == nil {
                try? fm.removeItem(at: staging)
            }
        }
        return rejected
    }

    static func compatibility(_ info: PluginInfo) -> String? { compatibility(info, raw: rawManifest(info.id)) }

    static func remoteCompatibility(_ info: PluginInfo) -> String? { compatibility(info, raw: remoteRaw[info.id]) }

    static func compatibility(_ info: PluginInfo, raw: [String: Any]?) -> String? {
        let cABI = HostAPI.isCABI(raw)
        guard cABI || (info.files?.contains(NativePlugins.binary) ?? (info.apiVersion != nil)) else { return nil }
        if cABI {
            return HostAPI.required(raw) <= HostAPI.version ? nil : "\(appName) を最新版にアップデートしてください"
        }
        guard let api = info.apiVersion, api <= NativePlugins.apiVersion else {
            return info.apiVersion == nil ? "この版の \(appName) には対応していません（プラグインの更新待ち）" : "\(appName) を最新版にアップデートしてください"
        }
        return api < NativePlugins.apiVersion ? "この版の \(appName) には対応していません（プラグインの更新待ち）" : nil
    }

    static func dependents(of id: String) -> [PluginInfo] {
        installedIDs.compactMap(installed).filter { $0.requires?.contains(id) == true }
    }

    static func confirmUninstall(_ id: String) -> Bool {
        let users = dependents(of: id)
        guard !users.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "\(info(id)?.name ?? id) を削除しますか？"
        alert.informativeText = "\(users.map(\.name).joined(separator: "、")) が動かなくなります"
        alert.addButton(withTitle: "削除")
        alert.addButton(withTitle: "キャンセル")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func requirementNames(_ info: PluginInfo) -> String? {
        guard let requires = info.requires, !requires.isEmpty else { return nil }
        return "必要: " + requires.map { PluginStore.info($0)?.name ?? $0 }.joined(separator: "、")
    }

    static func installed(_ id: String) -> PluginInfo? {
        if let cached = installedCache[id] { return cached }
        let found = readInstalled(id)
        installedCache[id] = .some(found)
        return found
    }

    private static func readInstalled(_ id: String) -> PluginInfo? {
        guard let data = try? Data(contentsOf: manifest(id)),
              let info = try? JSONDecoder().decode(PluginInfo.self, from: data),
              (info.files ?? ["main.js"]).allSatisfy({ FileManager.default.fileExists(atPath: folder(id).appendingPathComponent($0).path) })
        else { return nil }
        return info
    }

    static func isInstalled(_ id: String) -> Bool { installed(id) != nil }

    static func isBusy(_ id: String) -> Bool { busy.contains(id) }

    static var installedIDs: [String] {
        if let installedIDsCache { return installedIDsCache }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let ids = Set(names).union(PluginDev.ids).filter { isValidID($0) && !builtIn.contains($0) && isInstalled($0) }.sorted()
        installedIDsCache = ids
        return ids
    }

    static var catalog: [PluginInfo] {
        let ids = Set(remote.map(\.id))
        return remote + installedIDs.filter { !ids.contains($0) }.compactMap(installed)
    }

    static func info(_ id: String) -> PluginInfo? { installed(id) ?? remote.first { $0.id == id } }

    static func hasUpdate(_ id: String) -> Bool {
        guard !PluginDev.isActive(id), let local = installed(id), let latest = remote.first(where: { $0.id == id }) else { return false }
        return isNewer(latest.version, than: local.version) && remoteCompatibility(latest) == nil
            && UserDefaults.standard.string(forKey: skipKey(id)) != latest.version
    }

    private static var refreshedAt: Date?

    static func refreshCatalog(maxAge: TimeInterval = 0, then done: @escaping () -> Void = {}) {
        guard !loading, NativePlugins.enabled else { return done() }
        if maxAge > 0, let refreshedAt, Date().timeIntervalSince(refreshedAt) < maxAge { return done() }
        loading = true
        changed(catalogOnly: true)
        func finish() {
            changed(catalogOnly: true)
            done()
        }
        fetchCatalog { result, etag in
            if case .success(nil) = result {
                loading = false
                catalogError = nil
                refreshedAt = Date()
                DispatchQueue.main.async(execute: notifyUpdates)
                return finish()
            }
            guard case .success(let fetched) = result, let data = fetched else {
                loading = false
                if case .failure(let error) = result { catalogError = error }
                return finish()
            }
            fetch("index.sig") { signature in
                guard PluginTrust.isSigned(data, signature: try? signature.get()) || PluginTrust.allowUnsigned else {
                    loading = false
                    catalogError = failure("プラグイン一覧の署名を確認できませんでした")
                    return finish()
                }
                fetchFreshness(for: data) { freshnessError, sequence in
                loading = false
                if let freshnessError {
                    catalogError = failure(freshnessError)
                    return finish()
                }
                if let sequence { storeSequence(sequence) }
                if let list = try? JSONDecoder().decode([PluginInfo].self, from: data) {
                    remote = list.filter { isValidID($0.id) && !builtIn.contains($0.id) }
                    remoteRaw = rawCatalog(data)
                    catalogError = nil
                    refreshedAt = Date()
                    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try? data.write(to: cacheURL, options: .atomic)
                    UserDefaults.standard.set(etag.map { [source.absoluteString: $0] }, forKey: etagKey)
                    DispatchQueue.main.async(execute: notifyUpdates)
                } else {
                    catalogError = failure("プラグイン一覧の形式が正しくありません")
                }
                finish()
                }
            }
        }
    }

    private static let sequenceKey = "Plugins.CatalogSequence"

    private static func storedSequence() -> Int? {
        (UserDefaults.standard.dictionary(forKey: sequenceKey) as? [String: Int])?[source.absoluteString]
    }

    private static func storeSequence(_ value: Int) {
        var all = (UserDefaults.standard.dictionary(forKey: sequenceKey) as? [String: Int]) ?? [:]
        all[source.absoluteString] = max(all[source.absoluteString] ?? 0, value)
        UserDefaults.standard.set(all, forKey: sequenceKey)
    }

    static func catalogFreshness(index: Data, meta: Data?, signature: Data?, stored: Int?) -> (error: String?, sequence: Int?) {
        guard let meta else {
            return stored == nil ? (nil, nil) : ("カタログの発行情報を取得できませんでした。古いカタログに戻された可能性があるため、更新を止めました", nil)
        }
        guard PluginTrust.isSigned(meta, signature: signature) || PluginTrust.allowUnsigned else {
            return ("カタログの発行情報の署名を確認できませんでした", nil)
        }
        guard let object = try? JSONSerialization.jsonObject(with: meta) as? [String: Any],
              let sequence = object["sequence"] as? Int, let hash = object["indexSha256"] as? String,
              hash == PluginTrust.sha256(index) else {
            return ("カタログの発行情報が一覧と合いません。公開の途中かもしれないため、あとでもう一度確認します", nil)
        }
        if let stored, sequence < stored { return ("古いカタログが返されたため、更新を止めました", nil) }
        return (nil, sequence)
    }

    private static func fetchFreshness(for index: Data, completion: @escaping (String?, Int?) -> Void) {
        let stored = storedSequence()
        fetch("index.meta.json") { metaResult in
            fetch("index.meta.sig") { signatureResult in
                let outcome = catalogFreshness(index: index, meta: try? metaResult.get(), signature: try? signatureResult.get(), stored: stored)
                completion(outcome.error, outcome.sequence)
            }
        }
    }

    static func latestVersion(_ id: String) -> String? { remote.first { $0.id == id }?.version }

    static func update(_ id: String) {
        let name = info(id)?.name ?? id
        install(id) { error in
            if let error {
                Toasts.post("\(name) の更新に失敗しました", message: error.localizedDescription)
            } else {
                Toasts.post("\(name) を v\(installed(id)?.version ?? "") に更新しました")
            }
        }
    }

    static var updatableIDs: [String] { installedIDs.filter { hasUpdate($0) && !isBusy($0) } }

    static func updateAll(_ ids: [String]? = nil) { updateAll(ids, showsProgress: true) }

    static func updateAll(_ ids: [String]?, showsProgress: Bool) {
        let targets = (ids ?? updatableIDs).filter { hasUpdate($0) && !isBusy($0) }
        guard !targets.isEmpty else { return }
        if targets.count == 1 { return update(targets[0]) }
        let group = DispatchGroup()
        var done: [String] = []
        var failed: [(String, Error)] = []
        var outcomes: [String: Bool] = [:]
        let progress = showsProgress ? Toasts.progress("\(targets.count) 個のプラグインを更新中…") : nil
        for id in targets {
            group.enter()
            install(id) { error in
                let name = info(id)?.name ?? id
                outcomes[id] = error == nil
                progress?.update("\(outcomes.count) / \(targets.count)", Double(outcomes.count) / Double(targets.count))
                if let error { failed.append((name, error)) } else { done.append("\(name) v\(installed(id)?.version ?? "")") }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            progress?.finish(failed.isEmpty ? "更新が終わりました" : "更新が終わりました（\(failed.count) 個は失敗）", failed: !failed.isEmpty)
            let undone = revertBrokenGroups(outcomes)
            if !undone.isEmpty {
                let names = Set(undone.map { info($0)?.name ?? $0 })
                done = done.filter { line in !names.contains { line.hasPrefix($0 + " v") } }
                Toasts.post("\(undone.count) 個のプラグインを更新前の版に戻しました",
                            message: "依存し合うプラグインの更新が1つ失敗したため、組み合わせが壊れないよう戻しました\n" + names.sorted().joined(separator: "\n"))
            }
            if !done.isEmpty { Toasts.post("\(done.count) 個のプラグインを更新しました", message: done.sorted().joined(separator: "\n")) }
            if !failed.isEmpty {
                Toasts.post("\(failed.count) 個のプラグインの更新に失敗しました",
                            message: failed.map { "\($0.0): \($0.1.localizedDescription)" }.joined(separator: "\n"))
            }
        }
    }

    static func dependencyGroups(_ ids: [String], requires: (String) -> [String]) -> [[String]] {
        var parent: [String: String] = Dictionary(uniqueKeysWithValues: ids.map { ($0, $0) })
        func root(_ id: String) -> String {
            var current = id
            while let next = parent[current], next != current { current = next }
            return current
        }
        for id in ids {
            for dependency in requires(id) where parent[dependency] != nil { parent[root(id)] = root(dependency) }
        }
        var groups: [String: [String]] = [:]
        for id in ids { groups[root(id), default: []].append(id) }
        return groups.values.map { $0.sorted() }.sorted { $0.first ?? "" < $1.first ?? "" }
    }

    static func groupsToRevert(_ outcomes: [String: Bool], requires: (String) -> [String]) -> [String] {
        dependencyGroups(Array(outcomes.keys), requires: requires).flatMap { group -> [String] in
            group.contains { outcomes[$0] == false } ? group.filter { outcomes[$0] == true } : []
        }
    }

    private static func revertBrokenGroups(_ outcomes: [String: Bool]) -> [String] {
        let reverted = groupsToRevert(outcomes) { id in installed(id)?.requires ?? remote.first { $0.id == id }?.requires ?? [] }
        return reverted.filter { (try? performRollback($0, remember: false)) != nil }
    }

    private static var updateTimer: Timer?
    private static let updateInterval: TimeInterval = 6 * 60 * 60

    static func startPeriodicCheck() {
        guard updateTimer == nil else { return }
        let timer = Timer(timeInterval: updateInterval, repeats: true) { _ in refreshCatalog() }
        timer.tolerance = 600
        RunLoop.main.add(timer, forMode: .common)
        updateTimer = timer
    }

    private static func notifyUpdates() {
        var automatic: [String] = []
        var manual: [String] = []
        for id in updatableIDs {
            let grows = remote.first { $0.id == id }.map { !PluginPermission.added($0).isEmpty } ?? false
            if Settings.pluginAutoUpdate && !grows {
                automatic.append(id)
            } else if let latest = latestVersion(id), notified[id] != latest {
                notified[id] = latest
                manual.append(id)
            }
        }
        updateAll(automatic, showsProgress: false)
        guard !manual.isEmpty else { return }
        let lines = manual.compactMap { id in installed(id).map { "\($0.name)　v\($0.version) → v\(latestVersion(id) ?? "")" } }
        if manual.count == 1, let local = installed(manual[0]) {
            Toasts.post("\(local.name) のアップデートがあります", message: "v\(local.version) → v\(latestVersion(manual[0]) ?? "")",
                        actions: [("アップデート", { update(manual[0]) })])
        } else {
            Toasts.post("\(manual.count) 個のプラグインにアップデートがあります", message: lines.joined(separator: "\n"),
                        actions: [("すべてアップデート", { updateAll(manual) })])
        }
    }

    static func reinstallNeeded(_ id: String) -> Bool {
        guard !PluginDev.isActive(id), !hasUpdate(id), let current = installed(id), compatibility(current) != nil,
              let latest = remote.first(where: { $0.id == id }) else { return false }
        return remoteCompatibility(latest) == nil
    }

    static func reinstall(_ id: String, completion: @escaping (Error?) -> Void) {
        do { try uninstall(id) } catch { return completion(error) }
        install(id, completion: completion)
    }

    static func perform(_ id: String, completion: @escaping (Error?) -> Void) {
        if reinstallNeeded(id) { return reinstall(id, completion: completion) }
        if isInstalled(id) && !hasUpdate(id) {
            guard confirmUninstall(id) else { return completion(nil) }
            do { try uninstall(id); completion(nil) } catch { completion(error) }
        } else {
            install(id, completion: completion)
        }
    }

    private static func installChain(_ ids: [String], visiting: Set<String>, completion: @escaping (Error?) -> Void) {
        guard let first = ids.first else { return completion(nil) }
        install(first, visiting: visiting) { error in
            if let error { return completion(error) }
            installChain(Array(ids.dropFirst()), visiting: visiting, completion: completion)
        }
    }

    static func install(_ id: String, completion: @escaping (Error?) -> Void) { install(id, visiting: [], completion: completion) }

    private static func install(_ id: String, visiting: Set<String>, completion: @escaping (Error?) -> Void) {
        guard !visiting.contains(id) else { return completion(failure("プラグインの依存関係が循環しています（\(id)）")) }
        guard isValidID(id) else { return completion(failure("プラグインの ID が正しくありません（\(id)）")) }
        guard !PluginDev.isActive(id) else { return completion(failure("\(id) は開発版を使っています。開発版を外してからインストールしてください")) }
        if installWaiters[id] != nil {
            installWaiters[id]?.append(completion)
            return
        }
        guard !busy.contains(id) else { return completion(failure("\(info(id)?.name ?? id) は処理中です")) }
        busy.insert(id)
        installWaiters[id] = []
        changed()
        let finish: (Error?) -> Void = { error in
            busy.remove(id)
            detailsCache[id] = nil
            failureReasons[id] = error.map { "\(failureKind($0))で失敗: \($0.localizedDescription.components(separatedBy: "\n").first ?? "")" }
            let waiters = installWaiters.removeValue(forKey: id) ?? []
            changed()
            completion(error)
            waiters.forEach { $0(error) }
        }
        fetch("\(id)/plugin.json") { result in
            let data: Data
            switch result {
            case .failure(let error): return finish(error)
            case .success(let d): data = d
            }
            guard let info = try? JSONDecoder().decode(PluginInfo.self, from: data), info.id == id else {
                return finish(failure("plugin.json の形式が正しくありません"))
            }
            let files = info.files ?? ["main.js"]
            guard files.allSatisfy(isSafe), !files.contains("plugin.json"), !files.contains(PluginTrust.signatureFile) else {
                return finish(failure("plugin.json の files に不正なパスがあります"))
            }
            if let reason = compatibility(info, raw: manifestObject(data)) { return finish(failure("\(info.name): \(reason)", code: 3)) }
            fetch("\(id)/\(PluginTrust.signatureFile)") { signatureResult in
                let signature = try? signatureResult.get()
                do { try PluginTrust.checkManifest(data, signature: signature, name: info.name) } catch { return finish(error) }
                let asked = PluginPermission.added(info)
                if !asked.isEmpty, preapproved.remove(id) == nil, !PluginPermission.confirm(info, asked) {
                    return finish(failure("\(info.name) の権限が許可されなかったため、インストールしませんでした"))
                }
                let missing = (info.requires ?? []).filter { !isInstalled($0) }
                installChain(missing, visiting: visiting.union([id])) { error in
                    if let error {
                        return finish(failure("\(info.name) に必要なプラグインをインストールできませんでした\n\(error.localizedDescription)"))
                    }
                    download(info, files: files, manifest: data, signature: signature, finish: finish)
                }
            }
        }
    }

    private static func download(_ info: PluginInfo, files: [String], manifest data: Data, signature: Data?, finish: @escaping (Error?) -> Void) {
        let id = info.id
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("\(appName)-plugin-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try data.write(to: staging.appendingPathComponent("plugin.json"))
            try signature?.write(to: staging.appendingPathComponent(PluginTrust.signatureFile))
        } catch {
            return finish(error)
        }
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "\(appName).plugins.install.\(id)", qos: .userInitiated)
        var firstError: Error?
        for file in files {
            group.enter()
            fetch(url: source.appendingPathComponent("\(id)/\(file)")) { result in
                queue.async {
                    defer { group.leave() }
                    do {
                        let target = staging.appendingPathComponent(file)
                        let content = try result.get()
                        try PluginTrust.checkFile(file, data: content, hashes: info.hashes, name: info.name)
                        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try content.write(to: target)
                    } catch {
                        if firstError == nil { firstError = error }
                    }
                }
            }
        }
        group.notify(queue: queue) {
            defer { try? fm.removeItem(at: staging) }
            var outcome = firstError
            if outcome == nil {
                do {
                    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                    if fm.fileExists(atPath: publishedFolder(id).path) {
                        keepPrevious(id)
                        _ = try fm.replaceItemAt(publishedFolder(id), withItemAt: staging)
                    } else {
                        try fm.moveItem(at: staging, to: publishedFolder(id))
                    }
                } catch {
                    outcome = error
                }
            }
            DispatchQueue.main.async {
                invalidate()
                if outcome == nil { PluginPermission.grant(info) }
                finish(outcome)
            }
        }
    }

    private static func skipKey(_ id: String) -> String { "Plugins.Skip.\(id)" }

    static func previousFolder(_ id: String) -> URL { directory.appendingPathComponent(".previous").appendingPathComponent(id) }

    private static func keepPrevious(_ id: String) {
        let fm = FileManager.default
        let target = previousFolder(id)
        try? fm.removeItem(at: target)
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: publishedFolder(id), to: target)
    }

    static func previousVersion(_ id: String) -> PluginInfo? {
        guard isValidID(id), !PluginDev.isActive(id), let data = try? Data(contentsOf: previousFolder(id).appendingPathComponent("plugin.json")),
              let info = try? JSONDecoder().decode(PluginInfo.self, from: data), info.version != installed(id)?.version,
              compatibility(info, raw: manifestObject(data)) == nil else { return nil }
        return info
    }

    static func rollback(_ id: String) throws { try performRollback(id, remember: true) }

    private static func performRollback(_ id: String, remember: Bool) throws {
        guard let previous = previousVersion(id), let current = installed(id) else { throw failure("戻せる版がありません") }
        let fm = FileManager.default
        if let reason = PluginTrust.verifyInstalled(previousFolder(id), info: previous, files: previous.files ?? ["main.js"]) {
            throw failure(reason)
        }
        let staging = directory.appendingPathComponent(".\(id)-rollback-\(UUID().uuidString)")
        try fm.moveItem(at: previousFolder(id), to: staging)
        do {
            _ = try fm.replaceItemAt(publishedFolder(id), withItemAt: staging)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        if remember { UserDefaults.standard.set(current.version, forKey: skipKey(id)) }
        PluginPermission.grant(previous)
        invalidate()
        changed()
    }

    static func uninstall(_ id: String) throws {
        guard isValidID(id) else { return }
        if PluginDev.isActive(id) {
            return PluginDev.detach(id) { outcome in
                switch outcome {
                case .failed(let message), .restartNeeded(let message): Toasts.post("開発版の \(id)", message: message)
                default: break
                }
            }
        }
        try? FileManager.default.removeItem(at: previousFolder(id))
        UserDefaults.standard.removeObject(forKey: skipKey(id))
        try FileManager.default.removeItem(at: publishedFolder(id))
        detailsCache[id] = nil
        PluginPermission.revoke(id)
        changed()
    }

    static func uninstall(_ ids: [String], completion: @escaping (_ failed: [String]) -> Void) {
        let targets = ids.filter { isValidID($0) && !busy.contains($0) && !PluginDev.isActive($0) }
        guard !targets.isEmpty else { return completion([]) }
        busy.formUnion(targets)
        changed()
        let folders = targets.map(publishedFolder)
        let lock = NSLock()
        var failed: Set<String> = []
        fileQueue.async {
            DispatchQueue.concurrentPerform(iterations: folders.count) { index in
                do { try FileManager.default.removeItem(at: folders[index]) } catch {
                    lock.lock()
                    failed.insert(targets[index])
                    lock.unlock()
                }
            }
            DispatchQueue.main.async {
                busy.subtract(targets)
                for id in targets where !failed.contains(id) {
                    detailsCache[id] = nil
                    PluginPermission.revoke(id)
                }
                changed()
                completion(targets.filter(failed.contains))
            }
        }
    }

    static func preapprove(_ ids: [String]) { preapproved.formUnion(ids) }

    static func category(_ id: String) -> String {
        installed(id)?.category ?? remote.first { $0.id == id }?.category ?? otherCategory
    }

    static var categories: [String] {
        var seen: [String] = []
        for info in catalog where !seen.contains(category(info.id)) { seen.append(category(info.id)) }
        return seen.filter { $0 != otherCategory } + (seen.contains(otherCategory) ? [otherCategory] : [])
    }

    static func details(_ id: String, completion: @escaping (String) -> Void) {
        if let cached = detailsCache[id] { return completion(cached) }
        if isInstalled(id), let text = try? String(contentsOf: folder(id).appendingPathComponent("README.md"), encoding: .utf8) {
            detailsCache[id] = text
            return completion(text)
        }
        fetch("\(id)/README.md") { result in
            guard case .success(let data) = result, let text = String(data: data, encoding: .utf8) else {
                return completion(info(id)?.summary ?? "")
            }
            detailsCache[id] = text
            completion(text)
        }
    }

    static func search(_ query: String, category: String? = nil) -> [PluginInfo] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return catalog.filter { info in
            guard category == nil || self.category(info.id) == category else { return false }
            let text = [info.id, info.name, info.summary, info.author, self.category(info.id), info.fileExtensions.joined(separator: " ")]
                .joined(separator: " ").lowercased()
            return words.allSatisfy(text.contains)
        }
    }

    static func makeHighlighter(for url: URL) -> Highlighter? {
        guard !LargeFile.isLimited(url) else { return nil }
        let keys = [url.pathExtension.lowercased(), url.lastPathComponent.lowercased()].filter { !$0.isEmpty }
        for id in installedIDs {
            guard let info = installed(id), info.fileExtensions.contains(where: keys.contains) else { continue }
            if let cached = highlighters[id] { return cached }
            if let made = Highlighter(folder: folder(id), name: info.name) {
                highlighters[id] = made
                return made
            }
        }
        return nil
    }

    static func makeExtension(for url: URL, code: NSView) -> EditorExtension? {
        let ext = url.pathExtension.lowercased()
        return installedIDs.lazy
            .compactMap(installed)
            .filter { $0.fileExtensions.contains(ext) }
            .compactMap { ScriptExtension(info: $0, folder: folder($0.id), file: url, code: code) }
            .first
    }

    static func setting(_ id: String, _ key: String) -> String? {
        if let saved = Settings.pluginValue(id, key), !saved.isEmpty { return saved }
        return installed(id)?.settings?.first { $0.key == key }?.defaultValue
    }

    static func color(_ id: String, _ key: String) -> NSColor? { setting(id, key).flatMap { NSColor(hex: $0) } }

    static func pageURL(_ id: String) -> URL { URL(string: "\(scheme)://\(id)")! }

    static func id(from url: URL) -> String? { url.scheme == scheme ? url.host : nil }

    static func symbol(_ name: String, size: CGFloat) -> NSImage {
        (NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage(systemSymbolName: "puzzlepiece", accessibilityDescription: nil)!)
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular))!
    }

    static func iconView(_ name: String, box: CGFloat = 28, size: CGFloat = 15) -> NSImageView {
        let view = NSImageView(image: symbol(name, size: size))
        view.contentTintColor = .controlAccentColor
        view.imageScaling = .scaleProportionallyDown
        view.imageAlignment = .alignCenter
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: box), view.heightAnchor.constraint(equalToConstant: box)])
        return view
    }

    static func actionTitle(_ id: String, long: Bool = false) -> String {
        if isBusy(id) { return "取得中…" }
        if hasUpdate(id) { return "更新" }
        if reinstallNeeded(id) { return "再インストール" }
        if PluginDev.isActive(id) { return "開発版を外す" }
        if isInstalled(id) { return long ? "アンインストール" : "削除" }
        if let info = remote.first(where: { $0.id == id }), remoteCompatibility(info) != nil { return "非対応" }
        return "インストール"
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
