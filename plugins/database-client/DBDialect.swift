import Foundation

enum DBKind: String, Codable, CaseIterable {
    case postgres, mysql

    var title: String { self == .postgres ? "PostgreSQL" : "MySQL" }
    var port: Int { self == .postgres ? 5432 : 3306 }
    func placeholder(_ index: Int) -> String { self == .postgres ? "$\(index)" : "?" }
    var readOnlyViolation: String { self == .postgres ? "25006" : "1792" }
}

struct DBIdentifier: Hashable {
    let name: String

    init(_ name: String) { self.name = name }

    func sql(_ kind: DBKind) throws -> String {
        guard !name.isEmpty, !name.utf8.contains(0) else { throw DBFailure.local("名前が不正です") }
        let quote = kind == .postgres ? "\"" : "`"
        return quote + name.replacingOccurrences(of: quote, with: quote + quote) + quote
    }
}

struct DBParameter: Equatable {
    var value: String?
    var integer = false
}

struct DBTable: Hashable {
    enum Kind: String { case table, view, other }
    let schema: String
    let name: String
    var kind = Kind.table
    var transactional = true

    func sql(_ dialect: DBKind) throws -> String { try DBIdentifier(schema).sql(dialect) + "." + DBIdentifier(name).sql(dialect) }
}

struct DBField: Equatable {
    var name: String
    var type: String
    var nullable = true
    var generated = false
    var key = 0

    var binary: Bool {
        let type = type.lowercased()
        return ["bytea", "blob", "binary", "bit", "geometry", "vector", "point", "polygon", "linestring", "geomcollection"].contains { type.contains($0) }
    }

    var integer: Bool {
        let type = type.lowercased()
        return type.contains("int") && !type.contains("interval") && !type.contains("point") && !type.contains("range")
    }
}

struct DBTableInfo: Equatable {
    let table: DBTable
    var fields: [DBField]

    var keys: [Int] { fields.indices.filter { fields[$0].key > 0 }.sorted { fields[$0].key < fields[$1].key } }

    var locked: String? {
        if table.kind != .table { return "ビューなど、表ではないものは編集できません" }
        if !table.transactional { return "トランザクションに対応していない表は編集できません" }
        if keys.isEmpty { return "主キーがない表は編集できません" }
        if keys.contains(where: { fields[$0].binary }) { return "主キーがバイナリの表は編集できません" }
        return nil
    }

    func editable(_ column: Int) -> Bool { locked == nil && fields.indices.contains(column) && fields[column].key == 0 && !fields[column].generated && !fields[column].binary }
}
