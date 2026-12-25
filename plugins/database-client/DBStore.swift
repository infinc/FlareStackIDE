import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

struct DBProfile: Codable, Equatable {
    var id = UUID()
    var name = ""
    var kind = DBKind.postgres
    var host = "localhost"
    var port = 5432
    var database = ""
    var user = ""
    var tls = true
    var authority: String?
    var pin: String?
    var readOnly = true

    static func isLocal(_ host: String) -> Bool { ["localhost", "127.0.0.1", "::1"].contains(host.lowercased()) }

    var problem: String? {
        if host.trimmingCharacters(in: .whitespaces).isEmpty { return "ホストを入力してください" }
        if !(1...65535).contains(port) { return "ポートは 1〜65535 で入力してください" }
        if user.isEmpty { return "ユーザー名を入力してください" }
        if !tls, kind == .mysql { return "MySQL では TLS を切れません" }
        if !tls, !Self.isLocal(host) { return "TLS を切れるのは、localhost の PostgreSQL だけです" }
        return nil
    }

    var title: String { name.isEmpty ? "\(user)@\(host)" + (database.isEmpty ? "" : "/\(database)") : name }
}

final class DBStore {
    static var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("\(appName)/Databases")
    static let changed = Notification.Name("database-client.changed")

    private struct Exported: Codable {
        var name: String, kind: DBKind, host: String, port: Int, database: String, user: String, tls: Bool, readOnly: Bool
    }

    static var file: URL { folder.appendingPathComponent("connections.json") }

    static func load() throws -> [DBProfile] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([DBProfile].self, from: Data(contentsOf: file))
    }

    static func save(_ profiles: [DBProfile]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let temporary = folder.appendingPathComponent(".connections-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: try encoder.encode(profiles), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temporary.path, file.path) == 0 else {
            try? FileManager.default.removeItem(at: temporary)
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func put(_ profile: DBProfile) throws {
        var all = try load()
        if let index = all.firstIndex(where: { $0.id == profile.id }) { all[index] = profile } else { all.append(profile) }
        try save(all)
    }

    static func exported(_ profiles: [DBProfile]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(profiles.map {
            Exported(name: $0.name, kind: $0.kind, host: $0.host, port: $0.port, database: $0.database, user: $0.user, tls: $0.tls, readOnly: $0.readOnly)
        })
    }

    static func imported(_ data: Data) throws -> [DBProfile] {
        try JSONDecoder().decode([Exported].self, from: data).map {
            DBProfile(name: $0.name, kind: $0.kind, host: $0.host, port: $0.port, database: $0.database, user: $0.user, tls: $0.tls || !DBProfile.isLocal($0.host) || $0.kind == .mysql, readOnly: $0.readOnly)
        }
    }
}
