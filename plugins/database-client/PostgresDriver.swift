import CommonCrypto
import CryptoKit
import Foundation

struct DBStatement {
    var id: UInt32 = 0
    var sql: String
    var columns: [DBColumn]
    var parameters: Int
}

protocol DBDriver: AnyObject {
    var kind: DBKind { get }
    var version: String { get }
    var inTransaction: Bool { get }
    func login(user: String, database: String, password: String?) throws
    func begin(readOnly: Bool) throws
    func command(_ sql: String) throws
    func prepare(_ sql: String) throws -> DBStatement
    func execute(_ statement: DBStatement, _ parameters: [DBParameter], limit: Int) throws -> DBResult
    func fail(_ reason: DBFailure)
    func goodbye()
    func interrupter() -> (_ host: DBTransport, _ user: String, _ password: String?) throws -> Void
}

struct Scram {
    static let iterations = 4096...1_000_000
    let user: String
    let password: String
    let nonce: String
    private var expected: [UInt8] = []

    init(user: String = "", password: String, nonce: String = Scram.randomNonce()) {
        self.user = user
        self.password = password
        self.nonce = nonce
    }

    static func randomNonce() -> String { SymmetricKey(size: .init(bitCount: 192)).withUnsafeBytes { Data($0).base64EncodedString() } }

    static func prepared(_ password: String) -> String {
        guard !password.utf8.allSatisfy({ $0 < 128 }) else { return password }
        var out = String.UnicodeScalarView()
        for scalar in password.unicodeScalars {
            switch scalar.value {
            case 0xAD, 0x34F, 0x1806, 0x180B...0x180D, 0x200B...0x200D, 0x2060, 0xFE00...0xFE0F, 0xFEFF: continue
            default: out.append(scalar.value != 32 && scalar.properties.generalCategory == .spaceSeparator ? " " : scalar)
            }
        }
        let text = String(out).precomposedStringWithCompatibilityMapping
        let banned = text.isEmpty || text.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .unassigned, .privateUse, .surrogate, .lineSeparator, .paragraphSeparator: return true
            default: return false
            }
        }
        return banned ? password : text
    }

    private var bare: String { "n=\(user),r=\(nonce)" }
    var first: String { "n,," + bare }

    private static func fields(_ text: String) -> [Character: String] {
        text.split(separator: ",").reduce(into: [:]) { result, part in
            guard part.count >= 2, part.dropFirst().first == "=", let key = part.first, result[key] == nil else { return }
            result[key] = String(part.dropFirst(2))
        }
    }

    mutating func final(_ challenge: String) throws -> String {
        let fields = Self.fields(challenge)
        guard fields["m"] == nil, let theirs = fields["r"], theirs.hasPrefix(nonce), theirs.utf8.count > nonce.utf8.count else { throw DBFailure.authentication("サーバーの nonce が不正です") }
        guard let salt = fields["s"].flatMap({ Data(base64Encoded: $0) }), !salt.isEmpty else { throw DBFailure.authentication("サーバーの salt が不正です") }
        guard let rounds = fields["i"].flatMap(Int.init), Self.iterations.contains(rounds) else { throw DBFailure.authentication("反復回数が範囲外です") }
        let secret = Array(Self.prepared(password).utf8)
        var salted = [UInt8](repeating: 0, count: 32)
        let status = secret.withUnsafeBytes { raw in
            salt.withUnsafeBytes { salt in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), raw.bindMemory(to: CChar.self).baseAddress ?? UnsafePointer(bitPattern: 1), secret.count,
                                     salt.bindMemory(to: UInt8.self).baseAddress, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &salted, 32)
            }
        }
        guard status == kCCSuccess else { throw DBFailure.authentication("鍵を計算できませんでした") }
        func mac(_ key: [UInt8], _ text: String) -> [UInt8] { Array(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key))) }
        let client = mac(salted, "Client Key"), stored = Array(SHA256.hash(data: client))
        let bare = "c=biws,r=\(theirs)", message = "\(self.bare),\(challenge),\(bare)"
        let proof = zip(client, mac(stored, message)).map { $0 ^ $1 }
        expected = mac(mac(salted, "Server Key"), message)
        return bare + ",p=" + Data(proof).base64EncodedString()
    }

    func verify(_ outcome: String) throws {
        let fields = Self.fields(outcome)
        guard !expected.isEmpty, let signature = fields["v"].flatMap({ Data(base64Encoded: $0) }), signature.count == expected.count,
              zip(signature, expected).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else { throw DBFailure.authentication("サーバーの署名が正しくありません") }
    }
}

final class PostgresDriver: DBDriver {
    static let sslRequest: UInt32 = 80_877_103
    static let cancelRequest: UInt32 = 80_877_102
    let kind = DBKind.postgres
    private let transport: DBTransport
    private let tls: Bool
    private var framer = PGFramer()
    private var status: UInt8 = 0x49
    private var process: UInt32 = 0
    private var secret: [UInt8] = []
    private(set) var version = ""
    var inTransaction: Bool { status != 0x49 }

    init(transport: DBTransport, tls: Bool) {
        self.transport = transport
        self.tls = tls
    }

    func fail(_ reason: DBFailure) { transport.fail(reason) }

    private func send(_ type: Character, _ body: [UInt8]) throws { try transport.write(Self.message(type, body)) }

    static func message(_ type: Character, _ body: [UInt8]) -> [UInt8] {
        var out = [type.asciiValue!]
        out.big(UInt32(body.count + 4))
        return out + body
    }

    private func next() throws -> PGMessage {
        while true {
            do {
                if let message = try framer.next() {
                    if "NA".contains(message.type) { continue }
                    if message.type == "S" {
                        var body = DBCursor(message.body)
                        let name = try body.cString(), value = try body.cString()
                        if name == "server_version" { version = value }
                        continue
                    }
                    return message
                }
            } catch {
                transport.fail(error as? DBFailure ?? .closed)
                throw error
            }
            framer.feed(try transport.read(max: 65536))
        }
    }

    private func reject(_ failure: DBFailure) -> DBFailure {
        transport.fail(failure)
        return failure
    }

    static func startTLS(_ transport: DBTransport) throws {
        var request: [UInt8] = []
        request.big(UInt32(8))
        request.big(sslRequest)
        try transport.write(request)
        guard try transport.read(max: 1) == [0x53] else {
            transport.fail(.tlsRefused)
            throw DBFailure.tlsRefused
        }
        try transport.startTLS()
    }

    func login(user: String, database: String, password: String?) throws {
        if tls { try Self.startTLS(transport) }
        var body: [UInt8] = []
        body.big(UInt32(196_608))
        for (key, value) in [("user", user), ("database", database.isEmpty ? user : database), ("client_encoding", "UTF8"), ("application_name", "FlareStackIDE"),
                             ("DateStyle", "ISO, YMD"), ("standard_conforming_strings", "on")] {
            try body.cString(key)
            try body.cString(value)
        }
        body.append(0)
        var out: [UInt8] = []
        out.big(UInt32(body.count + 4))
        try transport.write(out + body)
        var scram: Scram?, proven = false
        while true {
            let message = try next()
            switch message.type {
            case "E":
                let error = Self.error(message.body)
                throw reject(.authentication(error.errorDescription ?? ""))
            case "R":
                var body = DBCursor(message.body)
                switch try body.int32() {
                case 0:
                    guard scram == nil || proven else { throw reject(.authentication("サーバーの署名を確認できません")) }
                case 10:
                    var offered: [String] = []
                    while let next = body.peek, next != 0 { offered.append(try body.cString()) }
                    guard offered.contains("SCRAM-SHA-256") else { throw reject(.unsupported("対応していない認証方式です: \(offered.joined(separator: ", "))")) }
                    guard !tls || transport.secured else { throw reject(.tls("暗号化を確認できません")) }
                    guard let password else { throw reject(.authentication("パスワードが必要です")) }
                    let made = Scram(password: password)
                    scram = made
                    var reply: [UInt8] = []
                    try reply.cString("SCRAM-SHA-256")
                    reply.big(UInt32(made.first.utf8.count))
                    try send("p", reply + Array(made.first.utf8))
                case 11:
                    guard scram != nil else { throw reject(.malformed("認証の順序が不正です")) }
                    do {
                        let answer = try scram!.final(String(decoding: try body.take(body.remaining), as: UTF8.self))
                        try send("p", Array(answer.utf8))
                    } catch { throw reject(error as? DBFailure ?? .closed) }
                case 12:
                    do { try scram?.verify(String(decoding: try body.take(body.remaining), as: UTF8.self)) } catch { throw reject(error as? DBFailure ?? .closed) }
                    proven = scram != nil
                case let method:
                    let name = [2: "Kerberos", 3: "平文のパスワード", 5: "MD5", 7: "GSSAPI", 9: "SSPI"][method] ?? "\(method)"
                    throw reject(.unsupported("対応していない認証方式です: \(name)"))
                }
            case "K":
                var body = DBCursor(message.body)
                process = UInt32(try body.big(4))
                secret = try body.take(body.remaining)
            case "Z":
                status = message.body.first ?? 0x49
                return
            case "v": continue
            default: throw reject(.malformed("認証中に予期しない応答が届きました"))
            }
        }
    }

    static func error(_ body: [UInt8]) -> DBFailure {
        var cursor = DBCursor(body), fields: [UInt8: String] = [:]
        while let type = try? cursor.byte(), type != 0, let value = try? cursor.cString() { fields[type] = value }
        let extra = [fields[0x44], fields[0x48]].compactMap { $0 }
        return .server(code: fields[0x43] ?? "?", message: ([fields[0x4D] ?? "エラー"] + extra).joined(separator: "\n"))
    }

    private func finish(_ handle: (PGMessage) throws -> Void) throws {
        var failure: Error?
        while true {
            let message = try next()
            switch message.type {
            case "Z":
                status = message.body.first ?? 0x49
                if let failure { throw failure }
                return
            case "E": failure = failure ?? Self.error(message.body)
            case "G":
                var reply: [UInt8] = []
                try reply.cString("COPY FROM STDIN is not supported")
                try send("f", reply)
                failure = failure ?? DBFailure.local("COPY … FROM STDIN には対応していません")
            case "H": failure = failure ?? DBFailure.local("COPY … TO STDOUT には対応していません")
            case "d", "c", "1", "2", "3", "I": continue
            default:
                guard failure == nil else { continue }
                do { try handle(message) } catch { throw reject(error as? DBFailure ?? .closed) }
            }
        }
    }

    func command(_ sql: String) throws {
        var body: [UInt8] = []
        try body.cString(sql)
        try send("Q", body)
        try finish { _ in }
    }

    func begin(readOnly: Bool) throws {
        try command(readOnly ? "BEGIN READ ONLY" : "BEGIN READ WRITE")
        if readOnly { try command("SELECT 1") }
    }

    private func columns(_ body: [UInt8]) throws -> [DBColumn] {
        var cursor = DBCursor(body)
        let count = Int(try cursor.big(2))
        return try (0..<count).map { _ in
            let name = try cursor.cString()
            _ = try cursor.take(6)
            let type = Int(try cursor.big(4))
            _ = try cursor.take(8)
            return DBColumn(name: name, type: type, binary: type == 17, numeric: [20, 21, 23, 26, 700, 701, 790, 1700].contains(type))
        }
    }

    func prepare(_ sql: String) throws -> DBStatement {
        var parse: [UInt8] = [0]
        try parse.cString(sql)
        parse.big(UInt16(0))
        try transport.write(Self.message("P", parse) + Self.message("D", [0x53, 0]) + Self.message("S", []))
        var found: [DBColumn] = [], parameters = 0
        try finish { message in
            switch message.type {
            case "t":
                var body = DBCursor(message.body)
                parameters = Int(try body.big(2))
            case "T": found = try self.columns(message.body)
            case "n": break
            default: throw DBFailure.malformed("予期しない応答です（\(message.type)）")
            }
        }
        return DBStatement(sql: sql, columns: found, parameters: parameters)
    }

    func execute(_ statement: DBStatement, _ parameters: [DBParameter], limit: Int) throws -> DBResult {
        guard parameters.count == statement.parameters else { throw DBFailure.local("値を入れる場所（$1 など）を含む SQL は実行できません") }
        var bind: [UInt8] = [0, 0]
        bind.big(UInt16(0))
        bind.big(UInt16(parameters.count))
        for parameter in parameters {
            if let value = parameter.value {
                bind.big(UInt32(value.utf8.count))
                bind += value.utf8
            } else { bind.big(Int32(-1)) }
        }
        bind.big(UInt16(0))
        var execute: [UInt8] = [0]
        execute.big(UInt32(limit + 1))
        try transport.write(Self.message("B", bind) + Self.message("E", execute) + Self.message("S", []))
        var result = DBResult(columns: statement.columns), size = 0
        try finish { message in
            switch message.type {
            case "D":
                size += message.body.count
                guard result.rows.count < limit, size <= DBInbox.limit * 2 else { result.truncated = true; return }
                var body = DBCursor(message.body)
                let count = Int(try body.big(2))
                guard count == result.columns.count else { throw DBFailure.malformed("列の数が合いません") }
                result.rows.append(try result.columns.map { column in
                    let length = try body.int32()
                    if length == -1 { return .null }
                    let raw = try body.take(length)
                    if column.binary { return .bytes(Self.hex(raw)) }
                    return .text(String(decoding: raw, as: UTF8.self))
                })
            case "C":
                var body = DBCursor(message.body)
                let words = try body.cString().split(separator: " ")
                if let verb = words.first, ["INSERT", "UPDATE", "DELETE", "MERGE", "COPY"].contains(verb) { result.affected = words.last.flatMap { Int($0) } }
            case "s": result.truncated = true
            default: throw DBFailure.malformed("予期しない応答です（\(message.type)）")
            }
        }
        return result
    }

    private static func hex(_ raw: [UInt8]) -> [UInt8] {
        guard raw.starts(with: [0x5C, 0x78]) else { return raw }
        func digit(_ byte: UInt8) -> UInt8 { byte < 58 ? byte &- 48 : (byte | 32) &- 87 }
        return stride(from: 2, to: raw.count - 1, by: 2).map { digit(raw[$0]) << 4 | digit(raw[$0 + 1]) }
    }

    func goodbye() { try? send("X", []) }

    func interrupter() -> (DBTransport, String, String?) throws -> Void {
        let process = process, secret = secret, tls = tls
        return { transport, _, _ in
            if tls { try Self.startTLS(transport) }
            var body: [UInt8] = []
            body.big(UInt32(12 + secret.count))
            body.big(Self.cancelRequest)
            body.big(process)
            try transport.write(body + secret)
            _ = try? transport.read(max: 1)
        }
    }
}
