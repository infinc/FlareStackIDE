import AppKit
import JavaScriptCore

extension Notification.Name {
    static let pluginDevChanged = Notification.Name("FlareStackIDE.pluginDevChanged")
    static let pluginDevLog = Notification.Name("FlareStackIDE.pluginDevLog")
}

enum PluginDev {
    static let kind = "development"
    static let format = 1

    enum Scope: String, Codable { case build, folder }

    struct Record: Codable, Equatable {
        var kind = PluginDev.kind
        var format = PluginDev.format
        let id: String
        let source: String
        let generation: Int
        let manifest: String
        let artifacts: [String: String]
        let sourceDigest: String
        let scope: Scope
        let permissions: [String]

        var revision: String {
            let text = artifacts.keys.sorted().map { "\($0)=\(artifacts[$0]!)" }.joined(separator: "\n") + manifest
            return "dev-\(generation)-\(PluginTrust.sha256(Data(text.utf8)).prefix(16))"
        }
    }

    struct Request {
        let info: PluginInfo
        let source: URL
        let newPermissions: [String]
        let reason: String
    }

    enum Outcome {
        case applied
        case restartNeeded(String)
        case cancelled
        case failed(String)
    }

    private struct Store: Codable {
        var nextGeneration = 1
        var records: [String: Record] = [:]
    }

    private static let lock = NSRecursiveLock()
    private static var cached: Store?
    private static var checked: [String: String] = [:]
    private static var rejected: [String: String] = [:]
    private static var working: Set<String> = []

    static var directory: URL { PluginStore.directory.appendingPathComponent(".dev") }
    private static var storeURL: URL { directory.appendingPathComponent("trust.json") }

    static func failure(_ message: String) -> Error { PluginTrust.error(message) }

    private static func load() -> Store {
        if let cached { return cached }
        var store = (try? Data(contentsOf: storeURL)).flatMap { try? JSONDecoder().decode(Store.self, from: $0) } ?? Store()
        store.records = store.records.filter { $0.key == $0.value.id && $0.value.kind == kind && $0.value.format == format }
        let used = (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.compactMap(Int.init).max() ?? 0
        store.nextGeneration = max(store.nextGeneration, used + 1)
        cached = store
        return store
    }

    private static func save(_ store: Store) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let staging = directory.appendingPathComponent(".trust-\(UUID().uuidString)")
        guard fm.createFile(atPath: staging.path, contents: try encoder.encode(store), attributes: [.posixPermissions: 0o600]),
              rename(staging.path, storeURL.path) == 0 else {
            try? fm.removeItem(at: staging)
            throw failure("開発版の記録を保存できません")
        }
        cached = store
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        cached = nil
        checked = [:]
        rejected = [:]
        working = []
    }

    static func folder(of record: Record) -> URL {
        directory.appendingPathComponent("\(record.generation)/Plugins/\(record.id)")
    }

    static func canonical(_ url: URL) -> String {
        guard let path = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(path) }
        return String(cString: path)
    }

    static func storedRecord(_ id: String) -> Record? {
        lock.lock(); defer { lock.unlock() }
        return load().records[id]
    }

    static func record(_ id: String) -> Record? {
        lock.lock(); defer { lock.unlock() }
        guard let record = load().records[id] else { return nil }
        if checked[id] == record.revision { return record }
        if rejected[id] == record.revision { return nil }
        if let reason = verify(record: record) {
            rejected[id] = record.revision
            PluginDevLog.add(id, reason, error: true)
            DispatchQueue.main.async { Toasts.post("開発版の \(id) を読み込みませんでした", message: reason) }
            return nil
        }
        checked[id] = record.revision
        return record
    }

    static func isActive(_ id: String) -> Bool { record(id) != nil }

    static var ids: [String] {
        lock.lock()
        let all = load().records.keys.sorted()
        lock.unlock()
        return all.filter(isActive)
    }

    static func folder(_ id: String) -> URL? { record(id).map(folder(of:)) }

    static func isDevelopment(_ folder: URL) -> Bool { folder.path.hasPrefix(directory.path + "/") }

    static func verify(record: Record) -> String? {
        let folder = folder(of: record)
        guard record.kind == kind, record.format == format else { return "開発版の記録の形式が違います" }
        guard let manifest = try? Data(contentsOf: folder.appendingPathComponent("plugin.json")) else { return "開発版のファイルがありません" }
        guard PluginTrust.sha256(manifest) == record.manifest else { return "plugin.json が、許可したときの内容と違います" }
        guard let info = try? JSONDecoder().decode(PluginInfo.self, from: manifest), info.id == record.id else { return "plugin.json の id が違います" }
        let files = info.files ?? ["main.js"]
        guard Set(files) == Set(record.artifacts.keys) else { return "ファイルの一覧が、許可したときと違います" }
        guard Set(info.permissions ?? []).isSubset(of: record.permissions) else { return "許可していない権限があります" }
        for file in files {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)), PluginTrust.sha256(data) == record.artifacts[file] else {
                return "\(file) が、許可したビルドと違います"
            }
        }
        return nil
    }

    static func trustIssue(_ id: String, info: PluginInfo, files: [String]) -> String? {
        if let record = record(id) { return verify(record: record) }
        return PluginTrust.verifyInstalled(PluginStore.publishedFolder(id), info: info, files: files)
    }

    static func confirmationReason(_ info: PluginInfo, source: URL, manifest: String, artifacts: [String: String]) -> String? {
        guard let current = storedRecord(info.id) else { return "この開発版を初めて読み込みます" }
        if current.source != canonical(source) { return "前に許可したフォルダと場所が違います" }
        if !Set(info.permissions ?? []).isSubset(of: current.permissions) { return "権限が増えています" }
        if current.scope == .folder { return nil }
        return current.manifest == manifest && current.artifacts == artifacts ? nil : "前に許可したビルドと内容が違います"
    }

    static func ask(_ request: Request) -> Scope? {
        let alert = NSAlert()
        alert.messageText = "開発版の \(request.info.name) を読み込みますか？"
        let permissions = request.info.permissions ?? []
        alert.informativeText = [
            request.reason,
            "フォルダ: \(request.source.path)",
            "権限の申告: " + (permissions.isEmpty ? "なし" : permissions.map(PluginPermission.title).joined(separator: "、")),
            request.info.isNative ? "C API のプラグインは本体と同じ操作ができます。中身を確かめたものだけを許可してください。" : nil,
        ].compactMap { $0 }.joined(separator: "\n\n")
        alert.addButton(withTitle: "このビルドだけ許可")
        alert.addButton(withTitle: "このフォルダの今後のビルドも許可")
        alert.addButton(withTitle: "キャンセル")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .build
        case .alertSecondButtonReturn: return .folder
        default: return nil
        }
    }

    static func apply(source: URL, built: URL, sourceDigest: String, confirm: (Request) -> Scope? = ask,
                      completion: @escaping (Outcome) -> Void) {
        do {
            guard !PluginGuard.safeMode else { throw failure("セーフモードでは開発版を読み込めません") }
            let data = try Data(contentsOf: built.appendingPathComponent("plugin.json"))
            guard let info = try? JSONDecoder().decode(PluginInfo.self, from: data) else { throw failure("plugin.json の形式が正しくありません") }
            guard PluginStore.isValidID(info.id) else { throw failure("プラグインの ID が正しくありません（\(info.id)）") }
            let raw = PluginStore.manifestObject(data)
            let files = info.files ?? ["main.js"]
            guard files.allSatisfy(PluginStore.isSafe), !files.contains("plugin.json"), !files.contains(PluginTrust.signatureFile) else {
                throw failure("plugin.json の files に不正なパスがあります")
            }
            guard !files.contains(NativePlugins.binary) || HostAPI.isCABI(raw) else { throw failure("開発版で読み込めるのは JS と C API のプラグインだけです") }
            if let reason = PluginStore.compatibility(info, raw: raw) { throw failure(reason) }
            if let missing = (info.requires ?? []).first(where: { !PluginStore.isInstalled($0) }) { throw failure("必要なプラグイン \(missing) がありません") }
            guard !working.contains(info.id) else { throw failure("\(info.name) は入れ替え中です") }

            var contents: [String: Data] = [:]
            for file in files { contents[file] = try Data(contentsOf: built.appendingPathComponent(file)) }
            let artifacts = contents.mapValues(PluginTrust.sha256)
            let manifest = PluginTrust.sha256(data)
            let previous = storedRecord(info.id)
            var scope = previous?.scope ?? .build
            if let reason = confirmationReason(info, source: source, manifest: manifest, artifacts: artifacts) {
                let known = Set(previous?.permissions ?? [])
                let request = Request(info: info, source: URL(fileURLWithPath: canonical(source)),
                                      newPermissions: (info.permissions ?? []).filter { !known.contains($0) }, reason: reason)
                guard let chosen = confirm(request) else { return completion(.cancelled) }
                scope = chosen
            }

            lock.lock()
            var store = load()
            let generation = store.nextGeneration
            store.nextGeneration += 1
            lock.unlock()
            try save(store)
            let record = Record(id: info.id, source: canonical(source), generation: generation, manifest: manifest, artifacts: artifacts,
                                sourceDigest: sourceDigest, scope: scope, permissions: info.permissions ?? [])
            let target = folder(of: record)
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                try data.write(to: target.appendingPathComponent("plugin.json"))
                for (file, content) in contents {
                    let url = target.appendingPathComponent(file)
                    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try content.write(to: url)
                }
                if let reason = verify(record: record) { throw failure(reason) }
            } catch {
                discard(record)
                throw error
            }
            working.insert(info.id)
            PluginDevReload.swap(info.id, to: record) { outcome in
                working.remove(info.id)
                if case .failed = outcome { discard(record) }
                completion(outcome)
            }
        } catch {
            completion(.failed(error.localizedDescription))
        }
    }

    static func detach(_ id: String, completion: @escaping (Outcome) -> Void = { _ in }) {
        guard storedRecord(id) != nil else { return completion(.applied) }
        guard !working.contains(id) else { return completion(.failed("\(id) は入れ替え中です")) }
        working.insert(id)
        PluginDevReload.swap(id, to: nil) { outcome in
            working.remove(id)
            completion(outcome)
        }
    }

    static func commit(_ id: String, _ record: Record?) throws {
        lock.lock(); defer { lock.unlock() }
        var store = load()
        store.records[id] = record
        try save(store)
        checked[id] = nil
        rejected[id] = nil
    }

    private static func discard(_ record: Record) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(record.generation)"))
    }

    static func cleanUp() {
        lock.lock()
        let used = Set(load().records.values.map { "\($0.generation)" })
        lock.unlock()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where Int(name) != nil && !used.contains(name) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    static func prepare(_ context: JSContext, folder: URL) {
        guard isDevelopment(folder) else { return }
        let id = folder.lastPathComponent
        let write: (Bool) -> @convention(block) () -> Void = { error in
            {
                let text = (JSContext.currentArguments() ?? []).map { "\($0)" }.joined(separator: " ")
                PluginDevLog.add(id, text, error: error)
            }
        }
        let console = JSValue(newObjectIn: context)
        for name in ["log", "info", "debug"] { console?.setObject(write(false), forKeyedSubscript: name as NSString) }
        for name in ["warn", "error"] { console?.setObject(write(true), forKeyedSubscript: name as NSString) }
        context.setObject(console, forKeyedSubscript: "console" as NSString)
    }
}

enum PluginDevLog {
    struct Entry {
        let id: String
        let text: String
        let error: Bool
        let date: Date
    }

    private static let limit = 1000
    private static let lock = NSLock()
    private static var stored: [Entry] = []

    static var entries: [Entry] {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    static func add(_ id: String, _ text: String, error: Bool = false) {
        lock.lock()
        stored.append(Entry(id: id, text: String(text.prefix(4000)), error: error, date: Date()))
        if stored.count > limit { stored.removeFirst(stored.count - limit) }
        lock.unlock()
        DispatchQueue.main.async { NotificationCenter.default.post(name: .pluginDevLog, object: nil) }
    }

    static func clear() {
        lock.lock()
        stored = []
        lock.unlock()
        NotificationCenter.default.post(name: .pluginDevLog, object: nil)
    }
}
