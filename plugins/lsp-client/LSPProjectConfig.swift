import Foundation

struct LSPProjectEntry {
    var command: [String]?
    var initializationOptions: Any?
    var settings: [String: Any]?

    func setting(section: String?) -> Any {
        guard let settings else { return NSNull() }
        guard let section, !section.isEmpty else { return settings }
        var current: Any = settings
        for key in section.split(separator: ".").map(String.init) {
            guard let next = (current as? [String: Any])?[key] else { return settings[section] ?? NSNull() }
            current = next
        }
        return current
    }
}

enum LSPProjectConfig {
    static let relativePath = ".flarestack/lsp.json"
    static let template = """
    {
      "python": {
        "command": "",
        "args": [],
        "initializationOptions": {},
        "settings": {}
      }
    }

    """

    static func url(root: URL) -> URL { root.appendingPathComponent(relativePath) }

    static func stamp(root: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url(root: root).path))?[.modificationDate] as? Date
    }

    static func entry(root: URL, server: String) -> LSPProjectEntry? {
        guard let data = try? Data(contentsOf: url(root: root)) else { return nil }
        return entry(from: data, server: server)
    }

    static func entry(from data: Data, server: String) -> LSPProjectEntry? {
        guard let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let item = all[server] as? [String: Any] else { return nil }
        var entry = LSPProjectEntry()
        if let command = (item["command"] as? String)?.trimmingCharacters(in: .whitespaces), !command.isEmpty {
            entry.command = command.split(separator: " ").map(String.init) + (item["args"] as? [String] ?? [])
        }
        let options = item["initializationOptions"]
        if let dictionary = options as? [String: Any], !dictionary.isEmpty { entry.initializationOptions = dictionary }
        if let settings = item["settings"] as? [String: Any], !settings.isEmpty { entry.settings = settings }
        return entry
    }
}

enum LSPStall {
    static let threshold: TimeInterval = 10

    static func oldestWait(_ sent: [Int: Date], now: Date = Date()) -> TimeInterval {
        sent.values.map { now.timeIntervalSince($0) }.max() ?? 0
    }

    static func isStalled(_ sent: [Int: Date], now: Date = Date()) -> Bool {
        oldestWait(sent, now: now) >= threshold
    }
}
