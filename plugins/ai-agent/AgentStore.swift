import CryptoKit
import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

struct AgentHeader: Codable {
    var version = 1
    let id: String
    let created: Date
    let project: String
    let connection: AgentConnection
    let permission: String
    let system: String
    let tools: String
}

final class AgentStore {
    static var directoryOverride: URL?
    static let maxConversations = 50
    static var directory: URL {
        directoryOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName).appendingPathComponent("Agent")
    }

    private static let stamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func folder(_ project: String) -> URL {
        directory.appendingPathComponent(SHA256.hash(data: Data(project.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined())
    }

    let header: AgentHeader
    let file: URL?
    private var handle: FileHandle?

    init(header: AgentHeader, saves: Bool) throws {
        self.header = header
        guard saves else {
            file = nil
            return
        }
        let folder = Self.folder(header.project)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(Self.directory.path, 0o700)
        chmod(folder.path, 0o700)
        let file = folder.appendingPathComponent(header.id + ".jsonl")
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentError(kind: .storage, message: "会話を保存できません。\(String(cString: strerror(errno)))") }
        self.file = file
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = try JSONSerialization.jsonObject(with: encoder.encode(header))
        try append("header", ["header": json])
        Self.prune(folder, keeping: file)
    }

    private init(header: AgentHeader, file: URL, length: Int) throws {
        self.header = header
        self.file = file
        guard truncate(file.path, off_t(length)) == 0 else { throw AgentError(kind: .storage, message: "会話を開けません。") }
        let fd = open(file.path, O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw AgentError(kind: .storage, message: "会話を開けません。") }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func append(_ type: String, _ fields: [String: Any] = [:]) throws {
        guard let handle else { return }
        var line = fields
        line["type"] = type
        line["at"] = Self.stamp.string(from: Date())
        do {
            try handle.write(contentsOf: try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) + Data([10]))
            try handle.synchronize()
        } catch { throw AgentError(kind: .storage, message: "会話を保存できません。\(error.localizedDescription)") }
    }

    struct Saved {
        let store: AgentStore
        var messages: [[String: Any]] = []
        var events: [[String: Any]] = []
        var started: Set<String> = []
        var notes: [String] = []
        var usage = AgentUsage()
        var lastUsage: AgentUsage?
        var discardedDrafts: [String] = []
        var approved: Set<String> = []
        var approvesAll = false
    }

    private static func lines(_ data: Data) -> (events: [[String: Any]], length: Int) {
        var events: [[String: Any]] = []
        var length = 0
        var start = data.startIndex
        while let end = data[start...].firstIndex(of: 10) {
            guard let json = (try? JSONSerialization.jsonObject(with: data[start..<end])) as? [String: Any] else { break }
            events.append(json)
            length = end - data.startIndex + 1
            start = data.index(after: end)
        }
        return (events, length)
    }

    private static func header(_ events: [[String: Any]]) -> AgentHeader? {
        guard let json = events.first?["header"], let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let header = try? decoder.decode(AgentHeader.self, from: data), header.version == 1 else { return nil }
        return header
    }

    static func load(_ file: URL) throws -> Saved {
        let (events, length) = lines(try Data(contentsOf: file))
        guard let header = header(events) else { throw AgentError(kind: .storage, message: "この会話は壊れているか、新しい版で作られたため開けません。") }
        var saved = Saved(store: try AgentStore(header: header, file: file, length: length))
        saved.events = events
        var finished: [String: [String: Any]] = [:]
        var pending: [String] = []
        for event in events {
            switch event["type"] as? String {
            case "message":
                guard let role = event["role"] as? String, let content = event["content"] as? [[String: Any]] else { continue }
                saved.messages.append(["role": role, "content": content])
                if role == "user", !content.contains(where: { $0["type"] as? String == "tool_result" }) { saved.notes = [] }
            case "tool_start": if let id = event["id"] as? String { saved.started.insert(id) }
            case "tool_end": if let id = event["id"] as? String, let result = event["result"] as? [String: Any] { finished[id] = result }
            case "draft":
                if let path = event["path"] as? String, !pending.contains(path) { pending.append(path) }
            case "edits": pending = []
            case "note": if let text = event["text"] as? String { saved.notes.append(text) }
            case "usage":
                let usage = AgentUsage(input: event["input"] as? Int ?? 0, output: event["output"] as? Int ?? 0,
                                       cacheRead: event["cache_read"] as? Int ?? 0, cacheWrite: event["cache_write"] as? Int ?? 0)
                saved.usage = saved.usage + usage
                saved.lastUsage = usage
            case "send_decision":
                saved.approved.formUnion(event["allowed"] as? [String] ?? [])
                if event["all"] as? Bool == true { saved.approvesAll = true }
            default: break
            }
        }
        saved.discardedDrafts = pending
        if let last = saved.messages.last, last["role"] as? String == "assistant" {
            let calls = (last["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "tool_use" }
            if !calls.isEmpty {
                let results: [[String: Any]] = calls.compactMap { call in
                    guard let id = call["id"] as? String else { return nil }
                    if let result = finished[id] { return result }
                    let text = saved.started.contains(id) ? "Interrupted when the app quit. It is unknown whether this ran. It was not run again."
                        : "Not run: the app quit first."
                    return ["type": "tool_result", "tool_use_id": id, "content": text, "is_error": true]
                }
                saved.messages.append(["role": "user", "content": results])
                try saved.store.append("message", ["role": "user", "content": results])
            }
        }
        if !pending.isEmpty { try saved.store.append("edits", ["discarded": pending]) }
        return saved
    }

    struct Summary {
        let file: URL
        let header: AgentHeader
        let title: String
        let modified: Date
    }

    static func list(_ project: String) -> [Summary] {
        files(folder(project)).compactMap { file, modified in
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
            let events = lines(data).events
            guard let header = header(events) else { return nil }
            let prompt = events.first { $0["type"] as? String == "prompt" }?["text"] as? String ?? ""
            let title = prompt.components(separatedBy: .newlines).first { !$0.isEmpty } ?? "—"
            return Summary(file: file, header: header, title: String(title.prefix(60)), modified: modified)
        }
    }

    private static func files(_ folder: URL) -> [(URL, Date)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.filter { $0.pathExtension == "jsonl" }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
    }

    private static func prune(_ folder: URL, keeping file: URL) {
        let old = files(folder).map(\.0).filter { $0.lastPathComponent != file.lastPathComponent }
        old.dropFirst(maxConversations - 1).forEach { try? FileManager.default.removeItem(at: $0) }
    }

    static func delete(_ file: URL) throws { try FileManager.default.removeItem(at: file) }

    static func deleteAll(project: String) throws {
        let folder = folder(project)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }
}
