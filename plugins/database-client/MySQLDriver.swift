import CryptoKit
import Foundation

struct MyGreeting: Equatable {
    var version: String
    var thread: UInt32
    var salt: [UInt8]
    var capabilities: UInt32
    var plugin: String

    init(_ payload: [UInt8]) throws {
        if payload.first == 0xFF { throw MySQLDriver.error(payload) }
        var body = DBCursor(payload)
        guard try body.byte() == 10 else { throw DBFailure.unsupported("対応していないプロトコルです") }
        version = try body.cString()
        thread = UInt32(try body.little(4))
        salt = try body.take(8)
        _ = try body.take(1)
        capabilities = UInt32(try body.little(2))
        plugin = ""
        guard body.remaining > 0 else { return }
        _ = try body.take(3)
        capabilities |= UInt32(try body.little(2)) << 16
        let length = Int(try body.byte())
        _ = try body.take(10)
        salt += try body.take(max(13, length - 8)).prefix(max(12, length - 9))
        if body.remaining > 0 { plugin = try body.cString() }
    }

    func check() throws {
        if version.lowercased().contains("mariadb") || version.hasPrefix("5.5.5-") { throw DBFailure.unsupported("MariaDB（\(version)）には対応していません") }
        guard let major = version.split(separator: ".").first.flatMap({ Int($0) }), major >= 8 else { throw DBFailure.unsupported("MySQL 8.0 以降に対応しています（サーバーは \(version)）") }
        guard capabilities & MySQLDriver.ssl != 0 else { throw DBFailure.tlsRefused }
    }
}

final class MySQLDriver: DBDriver {
    static let ssl: UInt32 = 0x800
    static let connectWithDatabase: UInt32 = 0x8
    static let capabilities: UInt32 = 0x1 | 0x2 | 0x4 | 0x200 | ssl | 0x2000 | 0x8000 | 0x80000 | 0x200000 | 0x1000000
    static let method = "caching_sha2_password"
    let kind = DBKind.mysql
    private let transport: DBTransport
    private var framer = MyFramer()
    private var status: UInt16 = 0
    private var thread: UInt32 = 0
    private var selectLimit: Int?
    private(set) var version = ""
    var inTransaction: Bool { status & 1 != 0 }

    init(transport: DBTransport) { self.transport = transport }

    func fail(_ reason: DBFailure) { transport.fail(reason) }

    private func reject(_ failure: DBFailure) -> DBFailure {
        transport.fail(failure)
        return failure
    }

    private func next() throws -> [UInt8] {
        while true {
            do { if let payload = try framer.next() { return payload } } catch { throw reject(error as? DBFailure ?? .closed) }
            framer.feed(try transport.read(max: 65536))
        }
    }

    private func send(_ payload: [UInt8]) throws { try transport.write(MyFramer.packets(payload, sequence: &framer.sequence)) }

    private func ask(_ command: UInt8, _ body: [UInt8]) throws {
        framer.sequence = 0
        try send([command] + body)
    }

    static func error(_ payload: [UInt8]) -> DBFailure {
        var body = DBCursor(payload)
        _ = try? body.take(1)
        let code = (try? body.little(2)) ?? 0
        if body.peek == 0x23 { _ = try? body.take(6) }
        return .server(code: "\(code)", message: String(decoding: (try? body.take(body.remaining)) ?? [], as: UTF8.self))
    }

    static func scramble(_ password: String, _ salt: [UInt8]) -> [UInt8] {
        guard !password.isEmpty else { return [] }
        let once = Array(SHA256.hash(data: Data(password.utf8))), twice = Array(SHA256.hash(data: once))
        return zip(once, Array(SHA256.hash(data: twice + salt))).map { $0 ^ $1 }
    }

    func login(user: String, database: String, password: String?) throws {
        do { try authenticate(user, database, password) } catch {
            let failure = error as? DBFailure ?? .closed
            guard case .server = failure else { throw reject(failure) }
            throw reject(.authentication(failure.errorDescription ?? ""))
        }
        try command("SET SESSION sql_mode = CONCAT_WS(',', NULLIF(@@session.sql_mode, ''), 'STRICT_ALL_TABLES')")
    }

    private func authenticate(_ user: String, _ database: String, _ password: String?) throws {
        guard let password, !password.isEmpty else { throw DBFailure.authentication("パスワードが必要です") }
        let greeting = try MyGreeting(try next())
        try greeting.check()
        version = greeting.version
        thread = greeting.thread
        var head: [UInt8] = []
        head.little((Self.capabilities | (database.isEmpty ? 0 : Self.connectWithDatabase)) & (greeting.capabilities | Self.ssl))
        head.little(UInt32(1 << 30))
        head += [255] + [UInt8](repeating: 0, count: 23)
        try send(head)
        try transport.startTLS()
        var salt = greeting.salt, reply = head
        try reply.cString(user)
        let answer = Self.scramble(password, salt)
        reply.lengthEncoded(answer.count)
        reply += answer
        if !database.isEmpty { try reply.cString(database) }
        try reply.cString(Self.method)
        try send(reply)
        while true {
            let payload = try next()
            switch payload.first {
            case 0x00:
                try finished(payload)
                return
            case 0xFF: throw Self.error(payload)
            case 0xFE:
                var body = DBCursor(payload)
                _ = try body.byte()
                let name = body.remaining > 0 ? try body.cString() : "mysql_old_password"
                guard name == Self.method else { throw DBFailure.unsupported("対応していない認証方式です: \(name)") }
                salt = try body.take(body.remaining)
                if salt.last == 0 { salt.removeLast() }
                try send(Self.scramble(password, salt))
            case 0x01:
                switch payload.dropFirst().first {
                case 3: continue
                case 4:
                    guard transport.secured else { throw DBFailure.tls("暗号化を確認できません") }
                    var body: [UInt8] = []
                    try body.cString(password)
                    try send(body)
                default: throw DBFailure.malformed("認証中に予期しない応答が届きました")
                }
            default: throw DBFailure.malformed("認証中に予期しない応答が届きました")
            }
        }
    }

    @discardableResult
    private func finished(_ payload: [UInt8]) throws -> Int {
        var body = DBCursor(payload)
        _ = try body.byte()
        let affected = try body.lengthEncoded()
        _ = try body.lengthEncoded()
        status = UInt16(try body.little(2))
        return affected
    }

    func command(_ sql: String) throws {
        try ask(0x03, Array(sql.utf8))
        _ = try answer([], limit: 0, binary: false)
    }

    func begin(readOnly: Bool) throws {
        let mode = readOnly ? "READ ONLY" : "READ WRITE"
        try command("SET SESSION TRANSACTION \(mode)")
        try command("START TRANSACTION \(mode)")
    }

    private func column(_ payload: [UInt8]) throws -> (DBColumn, UInt8, Int) {
        var body = DBCursor(payload)
        for _ in 0..<4 { _ = try body.lengthString() }
        let name = String(decoding: try body.lengthString(), as: UTF8.self)
        _ = try body.lengthString()
        _ = try body.lengthEncoded()
        let charset = try body.little(2)
        _ = try body.take(4)
        let type = try body.byte(), flags = try body.little(2), decimals = Int(try body.byte())
        let binary = type == 16 || type == 255 || type == 242 || (charset == 63 && ([249, 250, 251, 252, 253, 254, 15].contains(type)))
        let numeric = [0, 1, 2, 3, 4, 5, 8, 9, 13, 246].contains(type)
        return (DBColumn(name: name, type: Int(type), binary: binary, numeric: numeric), flags & 0x20 != 0 ? 1 : 0, decimals)
    }

    func prepare(_ sql: String) throws -> DBStatement {
        try ask(0x16, Array(sql.utf8))
        let payload = try next()
        if payload.first == 0xFF { throw Self.error(payload) }
        do {
            var body = DBCursor(payload)
            guard try body.byte() == 0 else { throw DBFailure.malformed("予期しない応答です") }
            let id = UInt32(try body.little(4)), columns = Int(try body.little(2)), parameters = Int(try body.little(2))
            for _ in 0..<parameters { _ = try next() }
            let found = try (0..<columns).map { _ in try column(try next()).0 }
            return DBStatement(id: id, sql: sql, columns: found, parameters: parameters)
        } catch { throw reject(error as? DBFailure ?? .closed) }
    }

    func execute(_ statement: DBStatement, _ parameters: [DBParameter], limit: Int) throws -> DBResult {
        defer {
            var body: [UInt8] = []
            body.little(statement.id)
            try? ask(0x19, body)
        }
        guard parameters.count == statement.parameters else { throw DBFailure.local("値を入れる場所（?）を含む SQL は実行できません") }
        if selectLimit != limit, !statement.columns.isEmpty {
            try command("SET SESSION sql_select_limit = \(limit + 1)")
            selectLimit = limit
        }
        var body: [UInt8] = []
        body.little(statement.id)
        body.append(0)
        body.little(UInt32(1))
        if !parameters.isEmpty {
            var nulls = [UInt8](repeating: 0, count: (parameters.count + 7) / 8), types: [UInt8] = [], values: [UInt8] = []
            for (index, parameter) in parameters.enumerated() {
                if let value = parameter.value {
                    if parameter.integer, let number = Int64(value) {
                        types += [8, 0]
                        values.little(number)
                    } else if parameter.integer, let number = UInt64(value) {
                        types += [8, 0x80]
                        values.little(number)
                    } else {
                        types += [253, 0]
                        values.lengthEncoded(value.utf8.count)
                        values += value.utf8
                    }
                } else {
                    nulls[index / 8] |= 1 << (index % 8)
                    types += [6, 0]
                }
            }
            body += nulls + [1] + types + values
        }
        try ask(0x17, body)
        return try answer(statement.columns, limit: limit, binary: true)
    }

    private func answer(_ expected: [DBColumn], limit: Int, binary: Bool) throws -> DBResult {
        let first = try next()
        switch first.first {
        case 0xFF: throw Self.error(first)
        case 0xFB: throw reject(.unsupported("サーバーがこの Mac のファイルを要求したため、切断しました（LOCAL INFILE）"))
        default: break
        }
        do {
            if first.first == 0x00 { return DBResult(affected: try finished(first)) }
            var head = DBCursor(first)
            let count = try head.lengthEncoded()
            guard count <= 4096 else { throw DBFailure.malformed("列の数が不正です") }
            let columns = try (0..<count).map { _ in try column(try next()) }
            var result = DBResult(columns: columns.map(\.0)), size = 0
            while true {
                let payload = try next()
                if payload.first == 0xFF { throw Self.error(payload) }
                if payload.first == 0xFE, payload.count < MyFramer.full {
                    try finished(payload)
                    return result
                }
                size += payload.count
                guard result.rows.count < limit, size <= DBInbox.limit * 2 else { result.truncated = true; continue }
                if binary { result.rows.append(try row(payload, columns)) }
            }
        } catch {
            let failure = error as? DBFailure ?? .closed
            if case .server = failure { throw failure }
            throw reject(failure)
        }
    }

    private func row(_ payload: [UInt8], _ columns: [(DBColumn, UInt8, Int)]) throws -> [DBValue] {
        var body = DBCursor(payload)
        guard try body.byte() == 0 else { throw DBFailure.malformed("行の形式が不正です") }
        let nulls = try body.take((columns.count + 9) / 8)
        return try columns.enumerated().map { index, item in
            let (column, unsigned, decimals) = item, bit = index + 2
            if nulls[bit / 8] & (1 << (bit % 8)) != 0 { return .null }
            func integer(_ size: Int) throws -> DBValue {
                let raw = try body.little(size)
                if unsigned == 1 { return .text(String(raw)) }
                let shift = UInt64(64 - size * 8)
                return .text(String(Int64(bitPattern: raw << shift) >> Int64(shift)))
            }
            switch column.type {
            case 1: return try integer(1)
            case 2, 13: return try integer(2)
            case 3, 9: return try integer(4)
            case 8: return try integer(8)
            case 4: return .text(Self.short("\(Float(bitPattern: UInt32(try body.little(4))))"))
            case 5: return .text(Self.short("\(Double(bitPattern: try body.little(8)))"))
            case 7, 10, 12: return .text(Self.date(try body.lengthString(), dateOnly: column.type == 10, decimals))
            case 11: return .text(Self.time(try body.lengthString(), decimals))
            default:
                let raw = try body.lengthString()
                return column.binary ? .bytes(raw) : .text(String(decoding: raw, as: UTF8.self))
            }
        }
    }

    private static func short(_ text: String) -> String { text.hasSuffix(".0") ? String(text.dropLast(2)) : text }

    private static func fraction(_ micros: Int, _ decimals: Int) -> String {
        guard (1...6).contains(decimals) else { return micros == 0 ? "" : String(format: ".%06d", micros) }
        return "." + String(format: "%06d", micros).prefix(decimals)
    }

    static func date(_ raw: [UInt8], dateOnly: Bool, _ decimals: Int) -> String {
        let b = raw.map(Int.init) + [Int](repeating: 0, count: max(0, 11 - raw.count))
        let day = String(format: "%04d-%02d-%02d", b[0] | b[1] << 8, b[2], b[3])
        if dateOnly { return day }
        return day + String(format: " %02d:%02d:%02d", b[4], b[5], b[6]) + fraction(b[7] | b[8] << 8 | b[9] << 16 | b[10] << 24, decimals)
    }

    static func time(_ raw: [UInt8], _ decimals: Int) -> String {
        let b = raw.map(Int.init) + [Int](repeating: 0, count: max(0, 12 - raw.count))
        let hours = (b[1] | b[2] << 8 | b[3] << 16 | b[4] << 24) * 24 + b[5]
        return (b[0] == 1 ? "-" : "") + String(format: "%02d:%02d:%02d", hours, b[6], b[7]) + fraction(b[8] | b[9] << 8 | b[10] << 16 | b[11] << 24, decimals)
    }

    func goodbye() { try? ask(0x01, []) }

    func interrupter() -> (DBTransport, String, String?) throws -> Void {
        let thread = thread
        return { transport, user, password in
            guard let password else { throw DBFailure.local("パスワードがありません") }
            let other = MySQLDriver(transport: transport)
            try other.login(user: user, database: "", password: password)
            try other.command("KILL QUERY \(thread)")
            other.goodbye()
        }
    }
}
