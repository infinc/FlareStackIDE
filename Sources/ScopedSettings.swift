import CryptoKit
import Foundation

extension Notification.Name {
    static let scopedSettingsChanged = Notification.Name("FlareStackScopedSettingsChanged")
}

struct SettingKey<Value> {
    let id: String
    let appKey: String
    let fallback: Value
    var group: String?
    var personal = false
    var formats = false
    let parse: (Any) -> Value?
    var config: (EditorConfig) -> Value? = { _ in nil }
}

enum SettingSource: String { case editorConfig, projectLanguage, project, personal, appLanguage, app }

enum ScopedSettings {
    private static func bool(_ value: Any) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func number(_ value: Any) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    static let indentStyle = SettingKey<String?>(id: "indentStyle", appKey: "Editor.IndentStyle", fallback: nil, group: "indent",
                                                 parse: { ($0 as? String).flatMap { ["tab", "space"].contains($0) ? $0 : nil } },
                                                 config: { $0.indentStyle.flatMap { ["tab", "space"].contains($0) ? $0 : nil } })
    static let indentSize = SettingKey<Int>(id: "indentSize", appKey: "Editor.IndentSize", fallback: 4, group: "indent",
                                            parse: { number($0).flatMap { (1...16).contains($0) && $0 == $0.rounded() ? Int($0) : nil } },
                                            config: { $0.indentSize.flatMap { (1...16).contains($0) ? $0 : nil } })
    static let trim = SettingKey<Bool>(id: "trimTrailingWhitespace", appKey: "Base.TrimTrailingWhitespace", fallback: false,
                                       group: "trimTrailingWhitespace", formats: true, parse: bool, config: \.trimTrailingWhitespace)
    static let finalNewline = SettingKey<Bool>(id: "insertFinalNewline", appKey: "Base.InsertFinalNewline", fallback: false,
                                               group: "insertFinalNewline", formats: true, parse: bool, config: \.insertFinalNewline)
    static let wrap = SettingKey<Bool>(id: "wrap", appKey: "Editor.Wrap", fallback: false, parse: bool)
    static let autosave = SettingKey<Bool>(id: "autosave", appKey: "Base.Autosave", fallback: true, personal: true, parse: bool)

    static let shared: [String: (Any) -> Bool] = [
        indentStyle.id: { indentStyle.parse($0) != nil }, indentSize.id: { indentSize.parse($0) != nil }, trim.id: { trim.parse($0) != nil },
        finalNewline.id: { finalNewline.parse($0) != nil }, wrap.id: { wrap.parse($0) != nil },
    ]
    static let personalIDs: Set<String> = [autosave.id, "autosaveInterval"]
    static let languagesKey = "Editor.Languages"

    static var appLanguages: [String: [String: Any]] {
        get { UserDefaults.standard.dictionary(forKey: languagesKey) as? [String: [String: Any]] ?? [:] }
        set {
            let kept = newValue.filter { !$0.value.isEmpty }
            UserDefaults.standard.set(kept.isEmpty ? nil : kept, forKey: languagesKey)
        }
    }

    static func resolve<Value>(_ key: SettingKey<Value>, file: URL?, root: URL?) -> (value: Value, source: SettingSource) {
        let language = file.map(LanguageID.of), project = root.map(ProjectSettings.of)
        if key.personal {
            if let root, let value = PersonalSettings.value(key.id, root: root).flatMap(key.parse) { return (value, .personal) }
        } else {
            if let file, let value = key.config(EditorConfig.of(file)), key.group.map({ project?.ignored.contains($0) == true }) != true {
                return (value, .editorConfig)
            }
            if let project, !key.formats || project.formatAllowed == true {
                if let language, let value = project.languages[language]?[key.id].flatMap(key.parse) { return (value, .projectLanguage) }
                if let value = project.values[key.id].flatMap(key.parse) { return (value, .project) }
            }
            if let language, let value = appLanguages[language]?[key.id].flatMap(key.parse) { return (value, .appLanguage) }
        }
        return (UserDefaults.standard.object(forKey: key.appKey).flatMap(key.parse) ?? key.fallback, .app)
    }

    static func value<Value>(_ key: SettingKey<Value>, file: URL?, root: URL?) -> Value { resolve(key, file: file, root: root).value }

    static func indentUnit(file: URL, root: URL?) -> String? {
        switch value(indentStyle, file: file, root: root) {
        case "tab": return "\t"
        case "space": return String(repeating: " ", count: value(indentSize, file: file, root: root))
        default: return nil
        }
    }
}

enum PersonalSettings {
    private static func key(_ root: URL) -> String { "Project.Settings." + root.standardizedFileURL.path }

    static func value(_ id: String, root: URL) -> Any? { UserDefaults.standard.dictionary(forKey: key(root))?[id] }

    static func set(_ id: String, _ value: Any?, root: URL) {
        var all = UserDefaults.standard.dictionary(forKey: key(root)) ?? [:]
        all[id] = value
        UserDefaults.standard.set(all.isEmpty ? nil : all, forKey: key(root))
        NotificationCenter.default.post(name: .scopedSettingsChanged, object: root.standardizedFileURL.path, userInfo: ["keys": [id]])
    }
}

final class ProjectSettings {
    static let relativePath = ".flarestack/settings.json"
    static let schemaVersion = 1
    private static var table: [String: ProjectSettings] = [:]

    let root: URL
    var url: URL { root.appendingPathComponent(Self.relativePath) }
    private(set) var values: [String: Any] = [:]
    private(set) var languages: [String: [String: Any]] = [:]
    private(set) var ignored: Set<String> = []
    private(set) var problems: [String] = []
    private(set) var writable = true
    private var stamp: DiskStamp?
    private var digest: SHA256.Digest?
    private var loaded = false

    private init(root: URL) { self.root = root }

    static func of(_ root: URL) -> ProjectSettings {
        let path = root.standardizedFileURL.path
        if let found = table[path] { return found }
        let made = ProjectSettings(root: root.standardizedFileURL)
        table[path] = made
        made.refresh()
        return made
    }

    private var formatKey: String { "Project.Format." + root.path }

    var formatAllowed: Bool? {
        get { UserDefaults.standard.object(forKey: formatKey) as? Bool }
        set {
            UserDefaults.standard.set(newValue, forKey: formatKey)
            announce([ScopedSettings.trim.id, ScopedSettings.finalNewline.id])
        }
    }

    var asksFormat: Bool {
        formatAllowed == nil && ([values] + languages.values).contains { layer in
            [ScopedSettings.trim.id, ScopedSettings.finalNewline.id].contains { layer[$0] as? Bool == true }
        }
    }

    private func announce(_ keys: [String]) {
        NotificationCenter.default.post(name: .scopedSettingsChanged, object: root.path, userInfo: ["keys": keys])
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw failure(L("一番外側は { } にしてください")) }
        return object
    }

    private static func failure(_ message: String) -> Error { NSError(domain: appName, code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }

    @discardableResult
    func refresh() -> Bool {
        let now = DiskStamp(url)
        guard !loaded || now != stamp else { return false }
        loaded = true
        stamp = now
        guard let data = try? Data(contentsOf: url) else {
            guard digest != nil else { return false }
            digest = nil
            writable = true
            problems = []
            take([:])
            return true
        }
        let hash = SHA256.hash(data: data)
        guard hash != digest else { return false }
        digest = hash
        problems = []
        let object: [String: Any]
        do { object = try Self.object(data) } catch {
            writable = false
            problems = [L("JSON として読めないため、直前の正しい設定を使っています")]
            return true
        }
        guard let number = object["schemaVersion"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.intValue >= 1 else {
            writable = false
            problems = [L("schemaVersion がないため、読み込んでいません")]
            return true
        }
        writable = number.intValue <= Self.schemaVersion
        if !writable { problems.append(L("新しい版の設定です。知っている項目だけを使います")) }
        take(object)
        return true
    }

    private func take(_ object: [String: Any]) {
        let old = (values as NSDictionary, languages as NSDictionary, ignored)
        var invalid: [String] = []
        func valid(_ layer: [String: Any], _ prefix: String) -> [String: Any] {
            layer.filter { id, value in
                if ScopedSettings.personalIDs.contains(id) { invalid.append(prefix + id) }
                guard let check = ScopedSettings.shared[id] else { return false }
                if !check(value) { invalid.append(prefix + id) }
                return check(value)
            }
        }
        values = valid(object, "")
        languages = [:]
        for (language, layer) in object["languages"] as? [String: Any] ?? [:] {
            if let layer = layer as? [String: Any] { languages[language] = valid(layer, language + ".") } else { invalid.append(language) }
        }
        ignored = Set(object["ignoreEditorConfig"] as? [String] ?? [])
        if !invalid.isEmpty { problems.append(L("使えない値を飛ばしました: \(invalid.sorted().joined(separator: ", "))")) }
        if object["folders"] != nil { problems.append(L("folders にはまだ対応していません")) }
        if old.0 != values as NSDictionary || old.1 != languages as NSDictionary || old.2 != ignored { announce(Array(ScopedSettings.shared.keys)) }
    }

    func set(_ id: String, _ value: Any?, language: String? = nil, unsaved: Bool = false) throws {
        guard !unsaved else { throw Self.failure(L("settings.json に未保存の編集があります。保存してからもう一度変更してください")) }
        refresh()
        guard writable else { throw Self.failure(problems.first ?? L("この設定ファイルは書き換えられません")) }
        let target = url.resolvingSymlinksInPath(), data = try? Data(contentsOf: target)
        var object = try data.map(Self.object) ?? [:]
        object["schemaVersion"] = object["schemaVersion"] ?? Self.schemaVersion
        if let language {
            var all = object["languages"] as? [String: Any] ?? [:]
            var layer = all[language] as? [String: Any] ?? [:]
            layer[id] = value
            all[language] = layer.isEmpty ? nil : layer
            object["languages"] = all.isEmpty ? nil : all
        } else {
            object[id] = value
        }
        let output = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? Data(contentsOf: target)) == data else { throw Self.failure(L("設定ファイルが変更されました。もう一度実行してください")) }
        try (output + Data("\n".utf8)).write(to: target, options: .atomic)
        if [ScopedSettings.trim.id, ScopedSettings.finalNewline.id].contains(id), formatAllowed == nil { formatAllowed = true }
        refresh()
    }
}
