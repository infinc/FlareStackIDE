import Foundation

enum DBOutcome: Equatable {
    case rows(DBResult)
    case needsConfirmation
}

struct DBWritten: Equatable {
    var result: DBResult
    var held: Bool
}

struct DBRowEdit: Equatable {
    var original: [DBValue]
    var changes: [Int: String?]
}

struct DBConflict: Equatable {
    var edit: DBRowEdit
    var current: [DBValue]?
}

extension DBDriver {
    func rollback() {
        for _ in 0..<3 where inTransaction { try? command("ROLLBACK") }
    }

    func commit() throws {
        do { try command("COMMIT") } catch {
            if (error as? DBFailure)?.fatal != false { throw DBFailure.uncertain }
            rollback()
            throw error
        }
    }

    private func violates(_ error: Error) -> Bool {
        if case .server(let code, _)? = error as? DBFailure { return code == kind.readOnlyViolation }
        return false
    }

    func run(_ sql: String, readOnly: Bool, limit: Int) throws -> DBOutcome {
        defer { rollback() }
        do {
            try begin(readOnly: true)
            let statement = try prepare(sql)
            if statement.columns.isEmpty, !readOnly { return .needsConfirmation }
            return .rows(try execute(statement, [], limit: limit))
        } catch {
            guard violates(error) else { throw error }
            if !readOnly { return .needsConfirmation }
            throw DBFailure.local("この接続は読み取り専用のため、サーバーが実行を拒否しました。\n\(error.localizedDescription)")
        }
    }

    func write(_ sql: String, limit: Int) throws -> DBWritten {
        do {
            try begin(readOnly: false)
            let result = try execute(try prepare(sql), [], limit: limit)
            return DBWritten(result: result, held: inTransaction)
        } catch {
            rollback()
            throw error
        }
    }

    func rows(_ sql: String, _ parameters: [String?] = [], limit: Int = 100_000) throws -> DBResult {
        defer { rollback() }
        try begin(readOnly: true)
        return try execute(try prepare(sql), parameters.map { DBParameter(value: $0) }, limit: limit)
    }

    private func locate(_ info: DBTableInfo, _ row: [DBValue], from index: Int) throws -> (String, [DBParameter]) {
        let parts = try info.keys.enumerated().map { try DBIdentifier(info.fields[$1].name).sql(kind) + " = " + kind.placeholder(index + $0) }
        return (parts.joined(separator: " AND "), info.keys.map { DBParameter(value: row[$0].string, integer: info.fields[$0].integer) })
    }

    func apply(_ edits: [DBRowEdit], to info: DBTableInfo) throws -> [DBConflict] {
        if let locked = info.locked { throw DBFailure.local(locked) }
        guard edits.allSatisfy({ $0.original.count == info.fields.count && $0.changes.keys.allSatisfy(info.editable) }) else { throw DBFailure.local("編集できない列が含まれています") }
        let edits = edits.filter { !$0.changes.isEmpty }.sorted { a, b in
            info.keys.map { a.original[$0].string ?? "" }.lexicographicallyPrecedes(info.keys.map { b.original[$0].string ?? "" })
        }
        let table = try info.table.sql(kind), names = try info.fields.map { try DBIdentifier($0.name).sql(kind) }
        do {
            try begin(readOnly: false)
            var conflicts: [DBConflict] = []
            for edit in edits {
                let (place, keys) = try locate(info, edit.original, from: 1)
                let found = try execute(try prepare("SELECT \(names.joined(separator: ", ")) FROM \(table) WHERE \(place) FOR UPDATE"), keys, limit: 2)
                guard found.rows.count < 2 else { throw DBFailure.local("主キーに当てはまる行が複数あるため、取り消しました") }
                if found.rows.first != edit.original { conflicts.append(DBConflict(edit: edit, current: found.rows.first)) }
            }
            guard conflicts.isEmpty else {
                rollback()
                return conflicts
            }
            for edit in edits {
                let columns = edit.changes.keys.sorted()
                let sets = try columns.enumerated().map { try DBIdentifier(info.fields[$1].name).sql(kind) + " = " + kind.placeholder($0 + 1) }
                let (place, keys) = try locate(info, edit.original, from: columns.count + 1)
                let values = columns.map { DBParameter(value: edit.changes[$0]!, integer: false) }
                let done = try execute(try prepare("UPDATE \(table) SET \(sets.joined(separator: ", ")) WHERE \(place)"), values + keys, limit: 1)
                guard done.affected == 1 else { throw DBFailure.local("1行だけを更新するはずが \(done.affected ?? 0) 行だったため、すべて取り消しました") }
            }
            try commit()
            return []
        } catch {
            rollback()
            throw error
        }
    }

    func tables() throws -> [DBTable] {
        let sql = kind == .postgres ? """
            SELECT n.nspname, c.relname, c.relkind::text, 'YES' FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
            WHERE c.relkind IN ('r', 'p', 'v', 'm', 'f') AND n.nspname <> 'information_schema' AND n.nspname !~ '^pg_'
            ORDER BY n.nspname <> 'public', n.nspname, c.relname
            """ : """
            SELECT t.TABLE_SCHEMA, t.TABLE_NAME, IF(t.TABLE_TYPE = 'BASE TABLE', 'r', 'v'), COALESCE(e.TRANSACTIONS, 'NO')
            FROM information_schema.TABLES t LEFT JOIN information_schema.ENGINES e ON e.ENGINE = t.ENGINE
            WHERE IF(DATABASE() IS NULL, t.TABLE_SCHEMA NOT IN ('mysql', 'sys', 'information_schema', 'performance_schema'), t.TABLE_SCHEMA = DATABASE())
            ORDER BY t.TABLE_SCHEMA, t.TABLE_NAME
            """
        return try rows(sql).rows.map { row in
            let type = row[2].string ?? ""
            return DBTable(schema: row[0].string ?? "", name: row[1].string ?? "", kind: "rp".contains(type) ? .table : type == "v" || type == "m" ? .view : .other,
                           transactional: row[3].string == "YES")
        }
    }

    func describe(_ table: DBTable) throws -> DBTableInfo {
        let sql = kind == .postgres ? """
            SELECT a.attname, pg_catalog.format_type(a.atttypid, a.atttypmod), CASE WHEN a.attnotnull THEN 'NO' ELSE 'YES' END,
              CASE WHEN COALESCE(to_jsonb(a) ->> 'attgenerated', '') <> '' OR COALESCE(to_jsonb(a) ->> 'attidentity', '') = 'a' THEN 'YES' ELSE 'NO' END,
              COALESCE((SELECT k.place FROM pg_catalog.pg_index i, LATERAL unnest(i.indkey) WITH ORDINALITY AS k(number, place)
                        WHERE i.indrelid = c.oid AND i.indisprimary AND k.number = a.attnum), 0)
            FROM pg_catalog.pg_attribute a JOIN pg_catalog.pg_class c ON c.oid = a.attrelid JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = $1 AND c.relname = $2 AND a.attnum > 0 AND NOT a.attisdropped ORDER BY a.attnum
            """ : """
            SELECT c.COLUMN_NAME, c.COLUMN_TYPE, c.IS_NULLABLE, IF(c.GENERATION_EXPRESSION <> '', 'YES', 'NO'), COALESCE(k.ORDINAL_POSITION, 0)
            FROM information_schema.COLUMNS c LEFT JOIN information_schema.KEY_COLUMN_USAGE k ON k.TABLE_SCHEMA = c.TABLE_SCHEMA AND k.TABLE_NAME = c.TABLE_NAME
              AND k.COLUMN_NAME = c.COLUMN_NAME AND k.CONSTRAINT_NAME = 'PRIMARY'
            WHERE c.TABLE_SCHEMA = ? AND c.TABLE_NAME = ? ORDER BY c.ORDINAL_POSITION
            """
        let fields = try rows(sql, [table.schema, table.name]).rows.map { row in
            DBField(name: row[0].string ?? "", type: row[1].string ?? "", nullable: row[2].string == "YES", generated: row[3].string == "YES", key: row[4].string.flatMap { Int($0) } ?? 0)
        }
        guard !fields.isEmpty else { throw DBFailure.local("表の列を読み取れませんでした") }
        return DBTableInfo(table: table, fields: fields)
    }

    func page(_ info: DBTableInfo, offset: Int, limit: Int) throws -> DBResult {
        let names = try info.fields.map { try DBIdentifier($0.name).sql(kind) }.joined(separator: ", ")
        let order = try info.keys.map { try DBIdentifier(info.fields[$0].name).sql(kind) }.joined(separator: ", ")
        let sql = "SELECT \(names) FROM \(try info.table.sql(kind))" + (order.isEmpty ? "" : " ORDER BY \(order)") + " LIMIT \(limit + 1) OFFSET \(max(offset, 0))"
        return try rows(sql, limit: limit)
    }
}
