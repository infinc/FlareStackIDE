import AppKit
import CryptoKit

enum Recovery {
    struct Entry: Codable {
        let path: String
        let date: Date
        let reason: String
    }

    static var directoryOverride: URL?

    static var directory: URL {
        directoryOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName).appendingPathComponent("Recovery")
    }

    private static func key(_ url: URL) -> String {
        SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func textURL(_ url: URL) -> URL { directory.appendingPathComponent(key(url) + ".txt") }
    private static func metaURL(_ url: URL) -> URL { directory.appendingPathComponent(key(url) + ".json") }

    @discardableResult
    static func stash(_ url: URL, text: String, reason: String) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: textURL(url), options: .atomic)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(Entry(path: url.standardizedFileURL.path, date: Date(), reason: reason)).write(to: metaURL(url), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func clear(_ url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: metaURL(url).path) else { return }
        try? fm.removeItem(at: textURL(url))
        try? fm.removeItem(at: metaURL(url))
    }

    static func pending() -> [(entry: Entry, text: URL)] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { meta in
            guard let data = try? Data(contentsOf: meta), let entry = try? decoder.decode(Entry.self, from: data) else { return nil }
            let text = meta.deletingPathExtension().appendingPathExtension("txt")
            guard FileManager.default.fileExists(atPath: text.path) else { return nil }
            return (entry, text)
        }.sorted { $0.entry.date < $1.entry.date }
    }

    static func discard(_ item: (entry: Entry, text: URL)) {
        try? FileManager.default.removeItem(at: item.text)
        try? FileManager.default.removeItem(at: item.text.deletingPathExtension().appendingPathExtension("json"))
    }

    static func offer() {
        for item in pending() {
            let name = URL(fileURLWithPath: item.entry.path).lastPathComponent
            Toasts.notice("保存できなかった「\(name)」の内容を退避してあります",
                          message: "保存に失敗したため、本文を別の場所に残しました。\(item.entry.reason)",
                          actions: [("Finder で表示", { NSWorkspace.shared.activateFileViewerSelecting([item.text]) }),
                                    ("破棄", { discard(item) })])
        }
    }
}
