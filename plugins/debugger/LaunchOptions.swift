import Foundation

struct LaunchOptions: Equatable {
    var cwd: URL
    var args: [String] = []
    var env: [String: String] = [:]
}

struct SharedRunConfig: Decodable, Equatable {
    var id: String
    var name: String
    var directory: String
    var script: String
    var environment: String
    var parameters: String
    var envFile: String

    private enum CodingKeys: String, CodingKey { case id, name, directory, script, environment, parameters, envFile }

    init(id: String, name: String, directory: String = "", script: String, environment: String = "", parameters: String = "", envFile: String = "") {
        (self.id, self.name, self.directory, self.script) = (id, name, directory, script)
        (self.environment, self.parameters, self.envFile) = (environment, parameters, envFile)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        directory = try values.decodeIfPresent(String.self, forKey: .directory) ?? ""
        script = try values.decode(String.self, forKey: .script)
        environment = try values.decodeIfPresent(String.self, forKey: .environment) ?? ""
        parameters = try values.decodeIfPresent(String.self, forKey: .parameters) ?? ""
        envFile = try values.decodeIfPresent(String.self, forKey: .envFile) ?? ""
    }

    static func load(project: String, defaults: UserDefaults = .standard) -> (configs: [SharedRunConfig], selected: String?) {
        struct Saved: Decodable { var configs: [SharedRunConfig]; var selected: String? }
        guard let data = defaults.data(forKey: "Runner.\(project)"),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return ([], nil) }
        return (saved.configs, saved.selected)
    }

    static func resolve(_ text: String, base: URL) -> URL {
        let path = (text.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        if path.isEmpty { return base }
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)
    }

    func program(base: URL) -> URL? {
        let script = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !script.isEmpty else { return nil }
        let file = Self.resolve(script, base: directory(base: base))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        return file
    }

    func directory(base: URL) -> URL { Self.resolve(directory, base: base) }

    func options(base: URL) -> LaunchOptions {
        let dir = directory(base: base)
        var env: [String: String] = [:]
        let file = envFile.trimmingCharacters(in: .whitespaces)
        if !file.isEmpty, let text = try? String(contentsOf: Self.resolve(file, base: dir), encoding: .utf8) {
            env.merge(Self.environment(text)) { $1 }
        }
        env.merge(Self.environment(environment)) { $1 }
        return LaunchOptions(cwd: dir, args: Self.arguments(parameters), env: env)
    }

    static func environment(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard !line.hasPrefix("#"), let equal = line.firstIndex(of: "=") else { continue }
            let key = line[..<equal].trimmingCharacters(in: .whitespaces)
            guard key.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else { continue }
            var value = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }
        return result
    }

    static func arguments(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var started = false
        var escaped = false
        for char in text {
            if escaped { current.append(char); escaped = false; started = true; continue }
            if char == "\\", quote != "'" { escaped = true; continue }
            if let open = quote {
                if char == open { quote = nil } else { current.append(char) }
                continue
            }
            if char == "\"" || char == "'" { quote = char; started = true; continue }
            if char.isWhitespace {
                if started { result.append(current); current = ""; started = false }
                continue
            }
            current.append(char)
            started = true
        }
        if started { result.append(current) }
        return result
    }
}

enum TypeScriptRuntime: Equatable {
    case tsx(String)
    case stripTypes
    case unavailable

    static let extensions: Set<String> = ["ts", "mts", "cts", "tsx"]

    static func nodeVersion(_ text: String) -> [Int] {
        text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "v"))
            .split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }

    static func choose(file: URL, root: URL, nodeVersion: String?, globalTsx: String?) -> TypeScriptRuntime {
        var dir = file.deletingLastPathComponent()
        while dir.path.hasPrefix(root.path) {
            let local = dir.appendingPathComponent("node_modules/.bin/tsx")
            if FileManager.default.isExecutableFile(atPath: local.path) { return .tsx(local.path) }
            if dir.path == root.path || dir.path == "/" { break }
            dir.deleteLastPathComponent()
        }
        if let globalTsx { return .tsx(globalTsx) }
        let version = nodeVersion.map(Self.nodeVersion) ?? []
        if file.pathExtension.lowercased() != "tsx", version.lexicographicallyPrecedes([22, 6]) == false, !version.isEmpty { return .stripTypes }
        return .unavailable
    }

    static func needsFlag(_ version: String?) -> Bool {
        (version.map(Self.nodeVersion) ?? []).lexicographicallyPrecedes([23, 6])
    }
}

func sourceMapOptions(root: URL) -> [String: Any] {
    [
        "sourceMaps": true,
        "outFiles": ["\(root.path)/**/*.(m|c|)js", "!**/node_modules/**"],
        "resolveSourceMapLocations": ["\(root.path)/**", "!**/node_modules/**"],
        "skipFiles": ["<node_internals>/**"],
    ]
}
