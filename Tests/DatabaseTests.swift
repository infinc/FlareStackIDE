import AppKit
import CryptoKit

private final class ScriptedTransport: DBTransport {
    var secured = true
    var incoming: [UInt8] = []
    var chunk = Int.max
    var sent: [UInt8] = []
    var reason: DBFailure?
    var upgraded = 0
    var answer: ((ScriptedTransport, [UInt8]) -> [UInt8])?

    func write(_ bytes: [UInt8]) throws {
        if let reason { throw reason }
        sent += bytes
        if let answer { incoming += answer(self, bytes) }
    }

    func read(max: Int) throws -> [UInt8] {
        if let reason { throw reason }
        guard !incoming.isEmpty else { throw DBFailure.closed }
        let part = Array(incoming.prefix(min(max, chunk)))
        incoming.removeFirst(part.count)
        return part
    }

    func startTLS() throws { upgraded += 1 }
    func fail(_ reason: DBFailure) { if self.reason == nil { self.reason = reason } }
}

private final class FakeDriver: DBDriver {
    let kind = DBKind.postgres
    let version = "fake"
    var inTransaction = false
    let gate = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var broken: DBFailure?
    var stuck = false
    var interrupted = 0

    func login(user: String, database: String, password: String?) throws { if stuck { gate.wait() }; if let broken = lock.withLock({ broken }) { throw broken } }
    func begin(readOnly: Bool) throws { inTransaction = true }
    func command(_ sql: String) throws { inTransaction = false }
    func prepare(_ sql: String) throws -> DBStatement { DBStatement(sql: sql, columns: [], parameters: 0) }
    func execute(_ statement: DBStatement, _ parameters: [DBParameter], limit: Int) throws -> DBResult { DBResult() }
    func fail(_ reason: DBFailure) { lock.withLock { if broken == nil { broken = reason } }; gate.signal() }
    func goodbye() {}
    func interrupter() -> (DBTransport, String, String?) throws -> Void {
        { [weak self] _, _, _ in self?.lock.withLock { self?.interrupted += 1 }; self?.gate.signal() }
    }

    func work(_ seconds: Double) throws {
        _ = gate.wait(timeout: .now() + seconds)
        try lock.withLock {
            if let broken { throw broken }
            if interrupted > 0 { interrupted = 0; throw DBFailure.server(code: "57014", message: "canceled") }
        }
    }
}

private func pump(_ seconds: Double, until done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    return done()
}

private func fails(_ expected: (DBFailure) -> Bool, _ label: String, _ body: () throws -> Void, line: UInt = #line) {
    do {
        try body()
        check(false, "\(label): 失敗するはず", line: line)
    } catch { check((error as? DBFailure).map(expected) ?? false, "\(label): \(error)", line: line) }
}

private func pg(_ type: Character, _ body: [UInt8]) -> [UInt8] { PostgresDriver.message(type, body) }
private func auth(_ code: UInt32, _ rest: [UInt8] = []) -> [UInt8] { var body: [UInt8] = []; body.big(code); return pg("R", body + rest) }

func databaseTests() {
    suite("DB: PostgreSQL の受信") {
        let messages = pg("Z", [0x49]) + pg("C", Array("SELECT 1\0".utf8)) + pg("n", [])
        for size in [1, 2, 5, 7, messages.count] {
            var framer = PGFramer(), found: [PGMessage] = []
            for start in stride(from: 0, to: messages.count, by: size) {
                framer.feed(Array(messages[start..<min(start + size, messages.count)]))
                while let message = try framer.next() { found.append(message) }
            }
            check(found.map(\.type), ["Z", "C", "n"], "\(size) バイトずつ")
            check(found[1].body, Array("SELECT 1\0".utf8))
        }
        for bad in [[0x5A, 0, 0, 0, 3], [0x5A, 0x7F, 0xFF, 0xFF, 0xFF], [0x5A, 0xFF, 0xFF, 0xFF, 0xFF]] as [[UInt8]] {
            var framer = PGFramer()
            framer.feed(bad)
            fails({ if case .malformed = $0 { return true } else { return false } }, "不正な長さ") { _ = try framer.next() }
        }
        var cursor = DBCursor([1, 2])
        fails({ if case .malformed = $0 { return true } else { return false } }, "途中で終わるデータ") { _ = try cursor.big(4) }
    }
    suite("DB: MySQL の受信") {
        var sequence: UInt8 = 0
        let payloads: [[UInt8]] = [[1, 2, 3], [], Array(repeating: 7, count: 300)]
        let wire = payloads.flatMap { MyFramer.packets($0, sequence: &sequence) }
        check(sequence, 3)
        for size in [1, 3, 64, wire.count] {
            var framer = MyFramer(), found: [[UInt8]] = []
            for start in stride(from: 0, to: wire.count, by: size) {
                framer.feed(Array(wire[start..<min(start + size, wire.count)]))
                while let payload = try framer.next() { found.append(payload) }
            }
            check(found, payloads, "\(size) バイトずつ")
        }
        var big = [UInt8](repeating: 9, count: MyFramer.full), next: UInt8 = 0
        let exact = MyFramer.packets(big, sequence: &next)
        check(next, 2, "ちょうど 16MB は空のパケットが続く")
        var framer = MyFramer()
        framer.feed(exact)
        check(try framer.next()?.count, MyFramer.full)
        big += [1, 2, 3]
        next = 0
        framer = MyFramer()
        framer.feed(MyFramer.packets(big, sequence: &next))
        check(try framer.next() == big, "16MB を超えるパケットの組み立て")
        framer = MyFramer()
        framer.feed([1, 0, 0, 5, 0])
        fails({ if case .malformed = $0 { return true } else { return false } }, "順序番号") { _ = try framer.next() }
    }
    suite("DB: SCRAM-SHA-256") {
        let challenge = "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
        func fresh() -> Scram { Scram(user: "user", password: "pencil", nonce: "rOprNGfwEbeRWgbNEkqO") }
        var scram = fresh()
        check(scram.first, "n,,n=user,r=rOprNGfwEbeRWgbNEkqO")
        check(try scram.final(challenge), "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=", "RFC 7677")
        try scram.verify("v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=")
        let refused: (DBFailure) -> Bool = { if case .authentication = $0 { return true } else { return false } }
        fails(refused, "偽の署名") { try scram.verify("v=7rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=") }
        fails(refused, "署名なし") { try scram.verify("e=other-error") }
        for (label, text) in [("nonce が違う", challenge.replacingOccurrences(of: "r=rOpr", with: "r=xOpr")), ("nonce に追加がない", "r=rOprNGfwEbeRWgbNEkqO,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"),
                              ("反復が少ない", challenge.replacingOccurrences(of: "4096", with: "1")), ("反復が多い", challenge.replacingOccurrences(of: "4096", with: "99999999")),
                              ("salt がない", "r=rOprNGfwEbeRWgbNEkqOabc,i=4096"), ("未知の拡張", "m=x," + challenge)] {
            fails(refused, label) { var scram = fresh(); _ = try scram.final(text) }
        }
        check(Scram.prepared("I\u{AD}X"), "IX")
        check(Scram.prepared("\u{2168}"), "IX")
        check(Scram.prepared("a\u{A0}b"), "a b")
        check(Scram.prepared("a\u{7}é"), "a\u{7}é", "使えない文字があればそのまま")
    }
    suite("DB: PostgreSQL の認証でパスワードを漏らさない") {
        let secret = "s3cret-パス"
        func attempt(_ reply: [UInt8], tls: Bool = false, chunk: Int = .max) -> (DBFailure?, ScriptedTransport) {
            let wire = ScriptedTransport(), driver = PostgresDriver(transport: wire, tls: tls)
            wire.incoming = reply
            wire.chunk = chunk
            do { try driver.login(user: "u", database: "d", password: secret); return (nil, wire) } catch { return (error as? DBFailure, wire) }
        }
        func leaked(_ wire: ScriptedTransport) -> Bool { String(decoding: wire.sent, as: UTF8.self).contains(secret) }
        let (refused, plain) = attempt([0x4E], tls: true)
        check(refused, .tlsRefused)
        check(plain.sent.count == 8 && plain.upgraded == 0 && plain.reason == .tlsRefused, "TLS を断られたら、要求の8バイト以外は送らない")
        for (code, name) in [(UInt32(3), "平文"), (5, "MD5")] {
            let (failure, wire) = attempt(auth(code, [1, 2, 3, 4]))
            check(failure?.errorDescription?.contains(name) == true && wire.reason != nil && !leaked(wire), "\(name) は断る")
        }
        let (skipped, wire) = attempt(auth(10, Array("SCRAM-SHA-256\0\0".utf8)) + auth(0) + pg("Z", [0x49]))
        check(skipped != nil && !leaked(wire), "署名を見せずに成功を名乗るサーバーを拒否")
        let (order, _) = attempt(auth(11, Array("r=x".utf8)))
        check(order != nil, "順序の違う応答")
        check(attempt(auth(0) + pg("K", [0, 0, 0, 1, 0, 0, 0, 2]) + pg("Z", [0x49]), chunk: 1).0, nil, "1バイトずつ届く認証")
        check(attempt(Array(auth(10, Array("SCRAM-SHA-256\0\0".utf8)).prefix(9))).0, .closed, "途中の切断")
        let error = PostgresDriver.error(Array("SERROR\0C42P01\0Mno table\0HTry again\0\0".utf8))
        check(error, .server(code: "42P01", message: "no table\nTry again"))
    }
    suite("DB: MySQL の認証と応答") {
        func greeting(_ version: String = "8.4.3", ssl: Bool = true) -> [UInt8] {
            var body: [UInt8] = [10] + Array(version.utf8) + [0]
            body.little(UInt32(7))
            body += [UInt8](repeating: 1, count: 8) + [0]
            let capabilities = MySQLDriver.capabilities & ~(ssl ? 0 : MySQLDriver.ssl)
            body.little(UInt16(capabilities & 0xFFFF))
            body += [255, 2, 0]
            body.little(UInt16(capabilities >> 16))
            body += [21] + [UInt8](repeating: 0, count: 10) + [UInt8](repeating: 2, count: 12) + [0]
            return body + Array("caching_sha2_password\0".utf8)
        }
        let parsed = try MyGreeting(greeting())
        check(parsed.salt == [UInt8](repeating: 1, count: 8) + [UInt8](repeating: 2, count: 12) && parsed.thread == 7 && parsed.plugin == "caching_sha2_password")
        let secret = "s3cret-pw", ok: [UInt8] = [0, 0, 0, 2, 0, 0, 0]
        func packet(_ body: [UInt8], _ sequence: UInt8) -> [UInt8] { var next = sequence; return MyFramer.packets(body, sequence: &next) }
        func attempt(_ wire: [UInt8], secured: Bool = true, chunk: Int = .max) -> (DBFailure?, ScriptedTransport) {
            let transport = ScriptedTransport(), driver = MySQLDriver(transport: transport)
            transport.incoming = wire
            transport.secured = secured
            transport.chunk = chunk
            do { try driver.login(user: "u", database: "", password: secret); return (nil, transport) } catch { return (error as? DBFailure, transport) }
        }
        func leaked(_ wire: ScriptedTransport) -> Bool { String(decoding: wire.sent, as: UTF8.self).contains(secret) }
        for version in ["11.4.2-MariaDB", "5.5.5-10.11.6-MariaDB-log"] {
            let (failure, wire) = attempt(packet(greeting(version), 0))
            check(failure?.errorDescription?.contains("MariaDB") == true && wire.sent.isEmpty, version)
        }
        check(attempt(packet(greeting("5.7.44"), 0)).1.sent.isEmpty, "5.7 には送らない")
        let (refused, plain) = attempt(packet(greeting(ssl: false), 0))
        check(refused == .tlsRefused && plain.sent.isEmpty, "TLS がなければ何も送らない")
        let (native, wire) = attempt(packet(greeting(), 0) + packet([0xFE] + Array("mysql_native_password\0".utf8) + [1, 2, 3, 0], 3))
        check(native?.errorDescription?.contains("mysql_native_password") == true && !leaked(wire) && wire.upgraded == 1, "対応外の方式の名前を示す")
        let (exposed, bare) = attempt(packet(greeting(), 0) + packet([1, 4], 3), secured: false)
        check(exposed != nil && !leaked(bare), "暗号化を確認できなければパスワードを送らない")
        for chunk in [1, 1000] {
            let (done, _) = attempt(packet(greeting(), 0) + packet([1, 3], 3) + packet(ok, 4) + packet(ok, 1), chunk: chunk)
            check(done, nil, "\(chunk) バイトずつ届く認証")
        }
        check(attempt(packet(greeting(), 0) + packet([1, 3], 9)).0 != nil, "順序番号の違い")
        let (greedy, thief) = attempt(packet(greeting(), 0) + packet(ok, 3) + packet([0xFB] + Array("/etc/passwd".utf8), 1))
        check(greedy?.errorDescription?.contains("LOCAL INFILE") == true && thief.reason != nil, "ファイルの要求は断って切断する")
        check(MySQLDriver.capabilities & (0x80 | 0x10000), 0, "LOCAL INFILE と複数文を有効にしない")
        check(MySQLDriver.date([0xE8, 7, 2, 29, 1, 2, 3, 0x40, 0xE2, 1, 0], dateOnly: false, 3), "2024-02-29 01:02:03.123")
        check(MySQLDriver.time([1, 1, 0, 0, 0, 2, 3, 4], 0), "-26:03:04")
    }
    suite("DB: 取り消しと完了・切断の競合") {
        func session() -> (DBSession, FakeDriver) {
            let driver = FakeDriver(), made = DBSession(DBProfile(user: "u", tls: false))
            made.makeTransport = { _ in ScriptedTransport() }
            made.makeDriver = { _, _ in driver }
            var ready = false
            made.connect(password: nil) { _ in ready = true }
            check(pump(2) { ready } && made.state == .ready)
            return (made, driver)
        }
        for mode in ["cancel", "disconnect"] {
            var wrong = 0
            for round in 0..<100 {
                let (db, driver) = session()
                var calls = 0
                db.perform({ _ in try driver.work(Double(round % 10) / 5000) }) { _ in calls += 1 }
                RunLoop.main.run(until: Date().addingTimeInterval(Double(round % 7) / 4000))
                if mode == "cancel" { db.cancel() } else { db.disconnect() }
                _ = pump(2) { calls > 0 && (mode == "cancel" ? db.state == .ready : db.state == .disconnected) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.003))
                if calls != 1 || db.state != (mode == "cancel" ? .ready : .disconnected) { wrong += 1 }
            }
            check(wrong, 0, "\(mode): 完了処理は必ず1回")
        }
        let (db, driver) = session()
        db.limits.query = 0.1
        var outcome: Result<Void, DBFailure>?
        db.perform({ _ in try driver.work(5) }) { outcome = $0 }
        check(pump(2) { outcome != nil })
        if case .failure(let error)? = outcome { check(error, .timeout("クエリ")) } else { check(false, "時間切れ") }
        check(db.state, .ready)
        db.limits.cancel = 0.2
        outcome = nil
        db.perform({ _ in Thread.sleep(forTimeInterval: 0.8) }) { outcome = $0 }
        db.cancel()
        check(pump(0.6) { outcome != nil } && db.state == .disconnected, "応答しなければ接続ごと切る")
        var stale = 0
        db.perform({ _ in }) { if case .failure = $0 { stale += 1 } }
        check(stale, 1, "切断後は実行しない")
        let slow = DBSession(DBProfile(user: "u", tls: false)), blocked = FakeDriver()
        blocked.stuck = true
        slow.makeTransport = { _ in ScriptedTransport() }
        slow.makeDriver = { _, _ in blocked }
        var results: [DBFailure?] = []
        slow.connect(password: "x") { results.append($0) }
        slow.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        check(results, [.cancelled], "認証中の取り消し")
        slow.makeDriver = { _, _ in let next = FakeDriver(); next.stuck = true; return next }
        slow.limits.connect = 0.1
        slow.connect(password: "x") { results.append($0) }
        check(pump(2) { results.count == 2 } && results[1] == .timeout("接続"), "接続の時間切れ")
    }
    suite("DB: 名前・設定・パスワード") {
        check(try DBIdentifier("a\"b").sql(.postgres), "\"a\"\"b\"")
        check(try DBIdentifier("a`b").sql(.mysql), "`a``b`")
        fails({ if case .local = $0 { return true } else { return false } }, "NUL") { _ = try DBIdentifier("a\0b").sql(.postgres) }
        let id = DBField(name: "id", type: "integer", key: 1), body = DBField(name: "body", type: "text"), made = DBField(name: "g", type: "text", generated: true), raw = DBField(name: "b", type: "bytea")
        let info = DBTableInfo(table: DBTable(schema: "s", name: "t"), fields: [id, body, made, raw])
        check((0..<4).map(info.editable), [false, true, false, false])
        check(DBTableInfo(table: info.table, fields: [body]).locked != nil && DBTableInfo(table: DBTable(schema: "s", name: "t", transactional: false), fields: [id]).locked != nil)
        check(DBProfile(host: "db.example.com", user: "u", tls: false).problem != nil && DBProfile(kind: .mysql, host: "localhost", user: "u", tls: false).problem != nil)
        check(DBProfile(user: "u", tls: false).problem, nil)

        let folder = DBStore.folder
        DBStore.folder = try temporaryFolder().appendingPathComponent("db")
        defer { try? FileManager.default.removeItem(at: DBStore.folder.deletingLastPathComponent()); DBStore.folder = folder }
        var profile = DBProfile(name: "本番", host: "db", user: "u", authority: "/secret/ca.pem", pin: "AA:BB")
        try DBStore.put(profile)
        profile.name = "検証"
        try DBStore.put(profile)
        check(try DBStore.load(), [profile])
        check((try FileManager.default.attributesOfItem(atPath: DBStore.file.path)[.posixPermissions] as? Int), 0o600)
        let text = String(decoding: try DBStore.exported([profile]), as: UTF8.self)
        check(!text.contains(profile.id.uuidString) && !text.contains("secret") && !text.contains("AA:BB") && !text.lowercased().contains("password"), "書き出しに秘密情報を入れない")
        let back = try DBStore.imported(Data(text.utf8))
        check(back.count == 1 && back[0].id != profile.id && back[0].host == "db" && back[0].readOnly)
        check(try DBStore.imported(Data(#"[{"name":"","kind":"postgres","host":"far","port":1,"database":"","user":"u","tls":false,"readOnly":true}]"#.utf8))[0].tls, "外部の TLS は切れない")

        let (copy, add, remove) = (DBKeychain.copy, DBKeychain.add, DBKeychain.remove)
        defer { (DBKeychain.copy, DBKeychain.add, DBKeychain.remove) = (copy, add, remove) }
        DBKeychain.copy = { _, _ in errSecItemNotFound }
        check(DBKeychain.password(profile.id), .missing)
        for status in [errSecUserCanceled, errSecInteractionNotAllowed, errSecAuthFailed] {
            DBKeychain.copy = { _, _ in status }
            if case .denied = DBKeychain.password(profile.id) {} else { check(false, "拒否・ロック中を「ない」と区別する") }
        }
        DBKeychain.remove = { _ in errSecInteractionNotAllowed }
        fails({ if case .local = $0 { return true } else { return false } }, "保存の失敗") { try DBKeychain.save("p", for: profile.id) }
    }
}

struct DBLive {
    let kind: DBKind
    let port: Int
    let user: String
    let database: String
    let password: String
    let authority: String

    func profile(_ change: (inout DBProfile) -> Void = { _ in }) -> DBProfile {
        var made = DBProfile(name: "test", kind: kind, host: "localhost", port: port, database: database, user: user, authority: authority)
        change(&made)
        return made
    }
}

func databaseCertificateTests(_ live: DBLive, expect: String) {
    suite("本物の \(live.kind.title): 証明書 \(expect)") {
        let db = DBSession(live.profile())
        var result: DBFailure??
        db.connect(password: live.password) { result = $0 }
        check(pump(12) { result != nil })
        if case .untrusted? = result ?? nil { check(true) } else { check(false, "\(expect) を拒否: \(String(describing: result))") }
        check(db.state, .disconnected)
    }
}

func databaseLiveTests(_ live: DBLive) {
    let kind = live.kind
    func open(_ label: String = "", password: String? = nil, _ change: (inout DBProfile) -> Void = { _ in }) -> (DBSession, DBFailure?) {
        let db = DBSession(live.profile(change))
        db.secret = { live.password }
        var result: DBFailure??
        db.connect(password: password ?? live.password) { result = $0 }
        check(pump(12) { result != nil }, "接続の応答 \(label)")
        return (db, result ?? nil)
    }
    func ask<T>(_ db: DBSession, _ work: @escaping (DBDriver) throws -> T) -> Result<T, DBFailure> {
        var result: Result<T, DBFailure>?
        db.perform(work) { result = $0 }
        check(pump(30) { result != nil }, "応答")
        return result ?? .failure(.closed)
    }
    func exec(_ db: DBSession, _ sql: String, line: UInt = #line) {
        var result: Result<DBWritten, DBFailure>?
        db.write(sql, limit: 100) { result = $0 }
        check(pump(30) { result != nil })
        if case .failure(let error)? = result { return check(false, "\(sql): \(error)", line: line) }
        if db.state == .deciding {
            var done = false
            db.decide(commit: true) { _ in done = true }
            check(pump(10) { done })
        }
    }
    func rows(_ db: DBSession, _ sql: String) -> [[String?]] {
        guard case .success(let result) = ask(db, { try $0.rows(sql) }) else { return [["失敗"]] }
        return result.rows.map { $0.map(\.string) }
    }
    let q = kind == .postgres ? "\"" : "`", schema = "fs_test_\(getpid())"
    let table = DBTable(schema: schema, name: "t \(q)x")
    var ready = false

    suite("本物の \(kind.title): 接続") {
        let (db, failure) = open()
        guard failure == nil else { return check(false, "\(failure!)") }
        print("  \(kind.title) \(db.version)")
        exec(db, "CREATE SCHEMA \(schema)")
        let name = try table.sql(kind)
        exec(db, kind == .postgres
            ? "CREATE TABLE \(name) (a int, b text, body text, n numeric(8,2), twice int GENERATED ALWAYS AS (a * 2) STORED, raw bytea, at timestamptz DEFAULT now(), PRIMARY KEY (b, a))"
            : "CREATE TABLE \(name) (a bigint, b varchar(40), body text, n decimal(8,2), twice int GENERATED ALWAYS AS (a * 2) STORED, `raw` blob, at datetime(3) DEFAULT now(3), PRIMARY KEY (b, a))")
        exec(db, "INSERT INTO \(name) (a, b, body, n, raw) VALUES (1, 'k', 'one 日本語', 1.50, \(kind == .postgres ? "'\\x00ff'" : "x'00ff'")), (2, 'k', NULL, -2, NULL), (1, 'm', '', NULL, NULL)")
        guard case .success(let list) = ask(db, { try $0.tables() }), let found = list.first(where: { $0.schema == schema }) else {
            if kind == .mysql { ready = true; return db.disconnect() }
            return check(false, "一覧")
        }
        check(found, table)
        ready = true
        db.disconnect()
        check(db.state, .disconnected)
    }
    guard ready else { return }
    let place: (inout DBProfile) -> Void = { if kind == .mysql { $0.database = schema } }

    suite("本物の \(kind.title): 表示と編集") {
        let (db, _) = open("編集", place), name = try table.sql(kind)
        guard case .success(let list) = ask(db, { try $0.tables() }), list.contains(table) else { return check(false, "一覧に出る") }
        guard case .success(let info) = ask(db, { try $0.describe(table) }) else { return check(false, "列の情報") }
        check(info.fields.map(\.name), ["a", "b", "body", "n", "twice", "raw", "at"])
        check(info.keys, [1, 0], "複合主キーの順序")
        check((0..<7).map(info.editable), [false, false, true, true, false, false, true])
        guard case .success(let page) = ask(db, { try $0.page(info, offset: 0, limit: 2) }) else { return check(false, "表示") }
        check(page.rows.count == 2 && page.truncated, "行数の上限")
        check(Array(page.rows[0].prefix(6)), [.text("1"), .text("k"), .text("one 日本語"), .text("1.50"), .text("2"), .bytes([0, 255])])
        check(page.rows[1][2], .null)

        func apply(_ on: DBSession, _ edits: [DBRowEdit]) -> Result<[DBConflict], DBFailure> { ask(on) { try $0.apply(edits, to: info) } }
        func current() -> [[DBValue]] { if case .success(let page) = ask(db, { try $0.page(info, offset: 0, limit: 10) }) { return page.rows } else { return [] } }
        check(try apply(db, [DBRowEdit(original: page.rows[0], changes: [2: "it's \"new\" $1 ?", 3: nil]), DBRowEdit(original: page.rows[1], changes: [2: "二"])]).get(), [])
        var now = current()
        check(now.map { $0[2].string }, ["it's \"new\" $1 ?", "二", ""])
        check(now[0][3], .null)
        check(try apply(db, [DBRowEdit(original: now[2], changes: [2: ""])]).get(), [], "同じ値の更新も1行と数える")

        let (other, _) = open("もう1つ", place)
        exec(other, "UPDATE \(name) SET body = 'theirs' WHERE a = 2 AND b = 'k'")
        let edits = [DBRowEdit(original: now[0], changes: [2: "mine"]), DBRowEdit(original: now[1], changes: [2: "mine"])]
        guard case .success(let conflicts) = apply(db, edits) else { return check(false, "競合") }
        check(conflicts.count == 1 && conflicts[0].current?[2] == .text("theirs"), "変わった行だけを報告")
        check(current()[0][2].string, "it's \"new\" $1 ?", "競合したら全部取り消す")
        check(try apply(db, [DBRowEdit(original: conflicts[0].current!, changes: [2: "mine"])]).get(), [], "今の値を元に反映")
        exec(other, "DELETE FROM \(name) WHERE a = 1 AND b = 'm'")
        check(try apply(db, [DBRowEdit(original: now[2], changes: [2: "x"])]).get().map(\.current), [nil], "消えた行")
        fails({ if case .local = $0 { return true } else { return false } }, "主キーは編集できない") { _ = try apply(db, [DBRowEdit(original: now[0], changes: [0: "9"])]).get() }
        now = current()

        if kind == .postgres {
            exec(other, "CREATE FUNCTION \(schema).skip() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NULL; END $$")
            exec(other, "CREATE TRIGGER skip BEFORE UPDATE ON \(name) FOR EACH ROW WHEN (NEW.body = 'skip') EXECUTE FUNCTION \(schema).skip()")
            if case .failure(.local(let text)) = apply(db, [DBRowEdit(original: now[0], changes: [2: "kept?"]), DBRowEdit(original: now[1], changes: [2: "skip"])]) { check(text.contains("0 行"), text) } else { check(false, "更新行数が 1 でない") }
            check(current().map { $0[2] }, now.map { $0[2] }, "1行でも合わなければ全部取り消す")
        }
        other.disconnect()
        db.disconnect()
        check(try DBSession(live.profile()).perform({ _ in }) { _ in }, false)
    }

    suite("本物の \(kind.title): 読み取り専用") {
        let (db, _) = open("読み取り", place), name = try table.sql(kind), before = rows(db, "SELECT count(*) FROM \(name)")
        for sql in ["INSERT INTO \(name) (a, b) VALUES (9, 'z')", "DROP TABLE \(name)", "DELETE FROM \(name)", "CREATE TABLE \(schema).z (a int)", "TRUNCATE \(name)"] + (kind == .postgres
            ? ["SET TRANSACTION READ WRITE", "WITH x AS (DELETE FROM \(name) RETURNING a) SELECT * FROM x", "DO $$ BEGIN DELETE FROM \(name); END $$", "SELECT 1; DROP TABLE \(name)"]
            : ["SET TRANSACTION READ WRITE", "SELECT 1; DROP TABLE \(name)"]) {
            if case .failure(let error) = ask(db, { try $0.run(sql, readOnly: true, limit: 10) }) { check(!error.fatal, "\(sql): \(error)") } else { check(false, "拒否するはず: \(sql)") }
            check(db.state, .ready)
        }
        _ = ask(db) { try $0.run(kind == .postgres ? "SET SESSION CHARACTERISTICS AS TRANSACTION READ WRITE" : "SET SESSION TRANSACTION READ WRITE", readOnly: true, limit: 10) }
        _ = ask(db) { try $0.run("COMMIT", readOnly: true, limit: 10) }
        if case .success = ask(db, { try $0.run("DELETE FROM \(name)", readOnly: true, limit: 10) }) { check(false, "設定を変えた後も拒否する") }
        check(rows(db, "SELECT count(*) FROM \(name)"), before)
        db.disconnect()
    }

    suite("本物の \(kind.title): 書き込みの確認") {
        let (db, _) = open("書き込み", place), (other, _) = open("確認用", place), name = try table.sql(kind)
        func outcome(_ sql: String) -> DBOutcome? { try? ask(db) { try $0.run(sql, readOnly: false, limit: 10) }.get() }
        check(outcome("DELETE FROM \(name)"), .needsConfirmation, "実行前に確認")
        if kind == .postgres {
            check(outcome("INSERT INTO \(name) (a, b) VALUES (5, 'r') RETURNING a"), .needsConfirmation, "列を返す書き込み")
            check(outcome("SELECT nextval('\(schema).none')") == nil, "ない連番はエラー")
        }
        if case .rows(let result)? = outcome("SELECT 1 AS one") { check(result.rows, [[.text("1")]]) } else { check(false, "読むだけなら確認しない") }
        let count = rows(other, "SELECT count(*) FROM \(name)")
        func hold(_ sql: String) -> DBWritten? {
            var result: Result<DBWritten, DBFailure>?
            db.write(sql, limit: 10) { result = $0 }
            check(pump(10) { result != nil })
            return try? result?.get()
        }
        let written = hold("DELETE FROM \(name)")
        check(written?.held == true && written?.result.affected.map(String.init) == count[0][0], "実際の影響行数")
        check(db.state, .deciding)
        check(rows(other, "SELECT count(*) FROM \(name)"), count, "選ぶまで反映しない")
        var done = false
        db.decide(commit: false) { _ in done = true }
        check(pump(5) { done } && rows(db, "SELECT count(*) FROM \(name)") == count, "取り消し")
        db.limits.decision = 0.2
        var expired = false
        db.onExpire = { expired = true }
        _ = hold("DELETE FROM \(name)")
        check(pump(5) { expired } && db.state == .ready && rows(other, "SELECT count(*) FROM \(name)") == count, "選ばれなければ取り消す")
        if kind == .mysql { check(hold("CREATE TABLE \(schema).implicit (a int)")?.held, false, "DDL はすぐ確定する") }
        db.disconnect()
        other.disconnect()
    }

    suite("本物の \(kind.title): 取り消し・切断・認証") {
        let (db, _) = open("取り消し", place), sleep = kind == .postgres ? "SELECT pg_sleep(20)" : "SELECT count(*) FROM information_schema.COLUMNS a, information_schema.COLUMNS b, information_schema.COLUMNS c"
        var result: Result<DBOutcome, DBFailure>?
        let started = Date()
        db.perform({ try $0.run(sleep, readOnly: true, limit: 10) }) { result = $0 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        db.cancel()
        check(pump(8) { result != nil })
        if case .failure(let error)? = result { check(error, .cancelled) } else { check(false, "取り消し") }
        check(db.state == .ready && Date().timeIntervalSince(started) < 4, "取り消した後も使える \(db.state)")
        check(rows(db, "SELECT 7"), [["7"]])
        db.limits.query = 0.3
        result = nil
        db.perform({ try $0.run(sleep, readOnly: true, limit: 10) }) { result = $0 }
        check(pump(8) { result != nil })
        if case .failure(let error)? = result { check(error, .timeout("クエリ")) } else { check(false, "時間切れ") }
        db.limits.query = 60

        let (killer, _) = open("切断役", place)
        let pid = rows(db, kind == .postgres ? "SELECT pg_backend_pid()" : "SELECT CONNECTION_ID()")[0][0]!
        result = nil
        db.perform({ try $0.run(sleep, readOnly: true, limit: 10) }) { result = $0 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        if kind == .postgres { _ = rows(killer, "SELECT pg_terminate_backend(\(pid))") } else { exec(killer, "KILL \(pid)") }
        check(pump(8) { result != nil } && db.state == .disconnected, "サーバー側からの切断 \(db.state)")
        var again: DBFailure??
        db.connect(password: live.password) { again = $0 }
        check(pump(10) { again != nil } && db.state == .ready, "再接続")
        check(rows(db, "SELECT 8"), [["8"]])
        db.disconnect()
        killer.disconnect()

        let (_, bad) = open("違うパスワード", password: "wrong-pw-123")
        if case .authentication(let text)? = bad { check(!text.contains("wrong-pw-123"), "エラーにパスワードを出さない") } else { check(false, "認証の失敗 \(String(describing: bad))") }
        let (_, unknown) = open("未知の発行元") { $0.authority = nil }
        var mark = ""
        if case .untrusted(_, let found)? = unknown { mark = found } else { check(false, "未知の発行元 \(String(describing: unknown))") }
        let (pinned, fine) = open("指紋の登録") { $0.authority = nil; $0.pin = mark }
        check(fine, nil)
        pinned.disconnect()
        if case .certificateChanged? = open("変わった証明書", { $0.pin = "00:11" }).1 {} else { check(false, "登録した証明書が変わったら止める") }
        let shut = open("閉じたポート", { $0.port = 1 }).1
        if case .unreachable? = shut {} else { check(false, "閉じたポート \(String(describing: shut))") }
    }

    suite("本物の \(kind.title): 画面") {
        let folder = DBStore.folder
        DBStore.folder = try temporaryFolder().appendingPathComponent("db")
        defer { try? FileManager.default.removeItem(at: DBStore.folder.deletingLastPathComponent()); DBStore.folder = folder }
        let profile = live.profile { place(&$0); $0.readOnly = false }
        try DBStore.put(profile)
        let panel = DBPanel(), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        panel.readSecret = { $0 == profile.id ? .found(live.password) : .missing }
        func settled(_ done: @escaping () -> Bool) -> Bool { pump(10) { done() && [.ready, .disconnected, .deciding].contains(panel.session?.state ?? .disconnected) } }
        panel.connect()
        check(settled { panel.tables.contains(table) }, "接続して表の一覧が出る")
        panel.open(table)
        check(settled { panel.info?.table == table }, "表を開く")
        let before = panel.grid.result.rows
        check(before.count == 2 && panel.grid.table.tableColumns.count == 7, "\(before.count) 行")
        panel.change(0, 0, .some("9"))
        check(panel.edits.isEmpty, "主キーは変えられない")
        panel.change(0, 2, .some("from panel"))
        check(panel.edits.count, 1)
        panel.change(0, 2, .some(before[0][2].string))
        check(panel.edits.isEmpty, "元の値に戻せば変更なし")
        panel.change(0, 2, .some("from panel"))
        panel.change(1, 3, .some(nil))
        if let folder = ProcessInfo.processInfo.environment["DB_SNAPSHOTS"] {
            window.layoutIfNeeded()
            let image = panel.bitmapImageRepForCachingDisplay(in: panel.bounds)!
            panel.cacheDisplay(in: panel.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("db-\(kind.rawValue).png"))
        }
        let edits = Array(panel.edits.values), info = panel.info!
        let (other, _) = open("画面の外", place)
        let pid = rows(other, kind == .postgres ? "SELECT pid FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND application_name = 'FlareStackIDE' ORDER BY backend_start DESC LIMIT 1" : "SELECT max(id) FROM information_schema.processlist WHERE id <> CONNECTION_ID() AND user = 'fs'")[0][0]!
        if kind == .postgres { _ = rows(other, "SELECT pg_terminate_backend(\(pid))") } else { exec(other, "KILL \(pid)") }
        panel.reload()
        check(settled { panel.session?.state == .disconnected } && panel.grid.result.rows.isEmpty && panel.tables.isEmpty, "切断したら表を空にする")
        check(panel.edits.count, 2, "未反映の変更は残す")
        panel.connect()
        check(settled { panel.tables.contains(table) } && panel.edits.count == 2, "再接続")
        panel.apply(edits, info)
        check(settled { panel.edits.isEmpty && panel.info?.table == table }, "再接続してから反映")
        check(panel.grid.result.rows.map { $0[2].string }.contains("from panel") && panel.grid.result.rows[1][3] == .null)
        panel.query.string = "SELECT 1 AS a, NULL AS b"
        panel.runQuery()
        check(settled { panel.grid.result.columns.map(\.name) == ["a", "b"] }, "SQL の結果")
        let name = try table.sql(kind)
        panel.write("DELETE FROM \(name)", panel.session!)
        check(settled { panel.session?.state == .deciding }, "反映待ち")
        panel.decide(false)
        check(settled { panel.session?.state == .ready } && rows(other, "SELECT count(*) FROM \(name)") == [["2"]], "画面から取り消し")
        panel.close()
        other.disconnect()
        window.close()
    }

    suite("本物の \(kind.title): 後片付け") {
        let (db, _) = open()
        exec(db, "DROP SCHEMA \(schema)" + (kind == .postgres ? " CASCADE" : ""))
        db.disconnect()
    }
}
