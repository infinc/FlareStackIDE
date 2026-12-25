import Foundation

indirect enum NotebookJSON: Equatable {
    case object([Member]), array([NotebookJSON]), string(String), number(String), bool(Bool), null

    struct Member: Equatable {
        var key: String
        var value: NotebookJSON
    }

    subscript(key: String) -> NotebookJSON? {
        get {
            guard case .object(let members) = self else { return nil }
            return members.first { $0.key == key }?.value
        }
        set {
            guard case .object(var members) = self else { return }
            if let index = members.firstIndex(where: { $0.key == key }) {
                if let newValue { members[index].value = newValue } else { members.remove(at: index) }
            } else if let newValue {
                members.insert(Member(key: key, value: newValue), at: members.firstIndex { $0.key > key } ?? members.count)
            }
            self = .object(members)
        }
    }

    var string: String? { if case .string(let value) = self { return value } else { return nil } }
    var int: Int? { if case .number(let raw) = self { return Int(raw) } else { return nil } }
    var items: [NotebookJSON]? { if case .array(let value) = self { return value } else { return nil } }
    var members: [Member]? { if case .object(let value) = self { return value } else { return nil } }

    var joined: String? {
        if let string { return string }
        guard let items else { return nil }
        let parts = items.compactMap(\.string)
        return parts.count == items.count ? parts.joined() : nil
    }

    static func lines(_ text: String) -> NotebookJSON {
        var result: [NotebookJSON] = [], line: [UInt8] = []
        for byte in text.utf8 {
            line.append(byte)
            if byte == 10 {
                result.append(.string(String(decoding: line, as: UTF8.self)))
                line.removeAll(keepingCapacity: true)
            }
        }
        if !line.isEmpty { result.append(.string(String(decoding: line, as: UTF8.self))) }
        return .array(result)
    }

    init(any value: Any) {
        switch value {
        case var value as String:
            value.makeContiguousUTF8()
            self = .string(value)
        case let value as NSNumber:
            if CFGetTypeID(value) == CFBooleanGetTypeID() { self = .bool(value.boolValue) } else { self = .number(value.stringValue) }
        case let value as [Any]: self = .array(value.map(NotebookJSON.init(any:)))
        case let value as [String: Any]: self = .object(value.keys.sorted().map { Member(key: $0, value: NotebookJSON(any: value[$0]!)) })
        default: self = .null
        }
    }

    init(data: Data) throws {
        var parser = NotebookJSONParser(bytes: [UInt8](data))
        self = try parser.document()
    }

    func write(indent: String) -> String {
        var out: [UInt8] = []
        let unit = Array(indent.utf8)
        append(to: &out, unit: unit, depth: 0)
        return String(decoding: out, as: UTF8.self)
    }

    private func append(to out: inout [UInt8], unit: [UInt8], depth: Int) {
        func newline(_ depth: Int) {
            out.append(10)
            for _ in 0..<depth { out += unit }
        }
        switch self {
        case .null: out += Array("null".utf8)
        case .bool(let value): out += Array((value ? "true" : "false").utf8)
        case .number(let raw): out += Array(raw.utf8)
        case .string(let value): Self.quote(value, to: &out)
        case .array(let items):
            guard !items.isEmpty else { out += [91, 93]; return }
            out.append(91)
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(44) }
                newline(depth + 1)
                item.append(to: &out, unit: unit, depth: depth + 1)
            }
            newline(depth)
            out.append(93)
        case .object(let members):
            guard !members.isEmpty else { out += [123, 125]; return }
            out.append(123)
            for (index, member) in members.enumerated() {
                if index > 0 { out.append(44) }
                newline(depth + 1)
                Self.quote(member.key, to: &out)
                out += [58, 32]
                member.value.append(to: &out, unit: unit, depth: depth + 1)
            }
            newline(depth)
            out.append(125)
        }
    }

    private static func quote(_ text: String, to out: inout [UInt8]) {
        out.append(34)
        for byte in text.utf8 {
            switch byte {
            case 34: out += [92, 34]
            case 92: out += [92, 92]
            case 10: out += [92, 110]
            case 13: out += [92, 114]
            case 9: out += [92, 116]
            case 8: out += [92, 98]
            case 12: out += [92, 102]
            case 0..<32: out += Array(String(format: "\\u%04x", byte).utf8)
            default: out.append(byte)
            }
        }
        out.append(34)
    }
}

struct NotebookJSONParser {
    struct Failure: LocalizedError {
        let offset: Int
        var errorDescription: String? { "JSON として読めません（\(offset) バイト目）" }
    }

    let bytes: [UInt8]
    private var at = 0

    init(bytes: [UInt8]) {
        self.bytes = bytes
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { at = 3 }
    }

    mutating func document() throws -> NotebookJSON {
        let value = try parse(0)
        space()
        guard at == bytes.count else { throw Failure(offset: at) }
        return value
    }

    private mutating func space() {
        while at < bytes.count, [32, 10, 13, 9].contains(bytes[at]) { at += 1 }
    }

    private mutating func take(_ byte: UInt8) throws {
        space()
        guard at < bytes.count, bytes[at] == byte else { throw Failure(offset: at) }
        at += 1
    }

    private mutating func peek() throws -> UInt8 {
        space()
        guard at < bytes.count else { throw Failure(offset: at) }
        return bytes[at]
    }

    private mutating func parse(_ depth: Int) throws -> NotebookJSON {
        guard depth < 200 else { throw Failure(offset: at) }
        switch try peek() {
        case 123:
            at += 1
            var members: [NotebookJSON.Member] = []
            if try peek() == 125 { at += 1; return .object([]) }
            while true {
                guard try peek() == 34 else { throw Failure(offset: at) }
                let key = try text()
                try take(58)
                members.append(.init(key: key, value: try parse(depth + 1)))
                if try peek() == 44 { at += 1; continue }
                try take(125)
                return .object(members)
            }
        case 91:
            at += 1
            var items: [NotebookJSON] = []
            if try peek() == 93 { at += 1; return .array([]) }
            while true {
                items.append(try parse(depth + 1))
                if try peek() == 44 { at += 1; continue }
                try take(93)
                return .array(items)
            }
        case 34: return .string(try text())
        case 116: try word("true"); return .bool(true)
        case 102: try word("false"); return .bool(false)
        case 110: try word("null"); return .null
        default:
            let start = at
            while at < bytes.count, Self.numeric.contains(bytes[at]) { at += 1 }
            let raw = String(decoding: bytes[start..<at], as: UTF8.self)
            guard at > start, Double(raw) != nil else { throw Failure(offset: start) }
            return .number(raw)
        }
    }

    private static let numeric = Set("0123456789+-.eE".utf8)

    private mutating func word(_ word: String) throws {
        let expected = Array(word.utf8)
        guard at + expected.count <= bytes.count, Array(bytes[at..<at + expected.count]) == expected else { throw Failure(offset: at) }
        at += expected.count
    }

    private mutating func hex() throws -> UInt32 {
        guard at + 4 <= bytes.count, let value = UInt32(String(decoding: bytes[at..<at + 4], as: UTF8.self), radix: 16) else { throw Failure(offset: at) }
        at += 4
        return value
    }

    private mutating func text() throws -> String {
        try take(34)
        var out: [UInt8] = []
        while true {
            guard at < bytes.count else { throw Failure(offset: at) }
            let run = at
            while at < bytes.count, bytes[at] != 34, bytes[at] != 92 { at += 1 }
            out += bytes[run..<at]
            guard at < bytes.count else { throw Failure(offset: at) }
            at += 1
            if bytes[at - 1] == 34 { return String(decoding: out, as: UTF8.self) }
            guard at < bytes.count else { throw Failure(offset: at) }
            let escape = bytes[at]
            at += 1
            switch escape {
            case 34, 92, 47: out.append(escape)
            case 110: out.append(10)
            case 114: out.append(13)
            case 116: out.append(9)
            case 98: out.append(8)
            case 102: out.append(12)
            case 117:
                var value = try hex()
                if (0xD800..<0xDC00).contains(value), at + 6 <= bytes.count, bytes[at] == 92, bytes[at + 1] == 117 {
                    let mark = at
                    at += 2
                    let low = try hex()
                    if (0xDC00..<0xE000).contains(low) { value = 0x10000 + (value - 0xD800) << 10 + (low - 0xDC00) } else { at = mark }
                }
                out += Array(String(Character(Unicode.Scalar(value) ?? "\u{FFFD}")).utf8)
            default: throw Failure(offset: at)
            }
        }
    }
}

struct NotebookOutput: Equatable {
    var raw: NotebookJSON
    var stream: String?
    var text = ""
    var displayID: String?

    init(raw: NotebookJSON, displayID: String? = nil) {
        self.raw = raw
        self.displayID = displayID
        guard raw["output_type"]?.string == "stream", let joined = raw["text"]?.joined else { return }
        stream = raw["name"]?.string ?? "stdout"
        text = joined
    }

    init(stream name: String, text: String) {
        raw = .object([.init(key: "name", value: .string(name)), .init(key: "output_type", value: .string("stream")), .init(key: "text", value: .array([]))])
        stream = name
        self.text = text
        touched = true
    }

    var touched = false

    var json: NotebookJSON {
        guard stream != nil, touched else { return raw }
        var value = raw
        value["text"] = .lines(text)
        return value
    }
}

struct NotebookCell: Equatable {
    enum Kind: String { case code, markdown, raw }

    let key = UUID()
    private(set) var original: NotebookJSON
    var kind: Kind
    var source: String
    private let loadedSource: String?
    var outputs: [NotebookOutput]
    var count: Int?

    static func == (a: NotebookCell, b: NotebookCell) -> Bool { a.json == b.json }

    init?(_ value: NotebookJSON) {
        guard let type = value["cell_type"]?.string, let kind = Kind(rawValue: type) else { return nil }
        original = value
        self.kind = kind
        let text = value["source"]?.joined
        guard text != nil || value["source"] == nil else { return nil }
        source = text ?? ""
        loadedSource = text
        outputs = value["outputs"]?.items?.map { NotebookOutput(raw: $0) } ?? []
        count = value["execution_count"]?.int
    }

    init(kind: Kind, source: String = "", withID: Bool) {
        var members: [NotebookJSON.Member] = [.init(key: "cell_type", value: .string(kind.rawValue))]
        if withID { members.append(.init(key: "id", value: .string(Self.freshID()))) }
        members.append(.init(key: "metadata", value: .object([])))
        original = .object(members)
        self.kind = kind
        self.source = source
        loadedSource = nil
        outputs = []
    }

    static func freshID() -> String { UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(8).description }

    var json: NotebookJSON {
        var value = original
        value["cell_type"] = .string(kind.rawValue)
        if source != loadedSource { value["source"] = .lines(source) }
        if kind == .code {
            value["execution_count"] = count.map { .number(String($0)) } ?? .null
            value["outputs"] = .array(outputs.map(\.json))
        } else {
            value["execution_count"] = nil
            value["outputs"] = nil
        }
        return value
    }
}

struct NotebookDocument {
    struct Unreadable: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    var cells: [NotebookCell]
    private var root: NotebookJSON
    private let indent: String
    private let newline: Bool
    let format: Int
    let minor: Int

    init(data: Data) throws {
        if data.allSatisfy({ [32, 9, 10, 13].contains($0) }) {
            self = .empty()
            return
        }
        let root = try NotebookJSON(data: data)
        guard let format = root["nbformat"]?.int else { throw Unreadable(reason: "ノートブックの形式ではありません（nbformat がありません）") }
        self.format = format
        minor = root["nbformat_minor"]?.int ?? 0
        self.root = root
        guard format == 4 else { throw Unreadable(reason: "nbformat \(format) には対応していません（4 だけ読み書きできます）。jupyter nbconvert --to notebook で変換してください。") }
        guard let items = root["cells"]?.items else { throw Unreadable(reason: "ノートブックにセルの一覧がありません") }
        let parsed = items.map(NotebookCell.init)
        guard !parsed.contains(where: { $0 == nil }) else { throw Unreadable(reason: "読めないセルがあるため、内容を守るために開きませんでした") }
        cells = parsed.compactMap { $0 }
        let head = String(decoding: data.prefix(200), as: UTF8.self).components(separatedBy: "\n")
        indent = head.count > 1 ? String(head[1].prefix { $0 == " " || $0 == "\t" }) : " "
        newline = data.last == 10
    }

    private init(root: NotebookJSON) {
        self.root = root
        cells = []
        format = 4
        minor = 5
        indent = " "
        newline = true
    }

    static func empty() -> NotebookDocument {
        var made = NotebookDocument(root: .object([
            .init(key: "cells", value: .array([])),
            .init(key: "metadata", value: NotebookJSON(any: ["kernelspec": ["display_name": "Python 3", "language": "python", "name": "python3"], "language_info": ["name": "python"]])),
            .init(key: "nbformat", value: .number("4")), .init(key: "nbformat_minor", value: .number("5")),
        ]))
        made.cells = [NotebookCell(kind: .code, withID: true)]
        return made
    }

    var data: Data {
        var value = root
        value["cells"] = .array(cells.map(\.json))
        return Data((value.write(indent: indent) + (newline ? "\n" : "")).utf8)
    }

    func fresh(_ kind: NotebookCell.Kind) -> NotebookCell { NotebookCell(kind: kind, withID: minor >= 5) }

    var kernelName: String? { root["metadata"]?["kernelspec"]?["name"]?.string }

    var language: String {
        root["metadata"]?["kernelspec"]?["language"]?.string ?? root["metadata"]?["language_info"]?["name"]?.string ?? "python"
    }

    func index(_ key: UUID) -> Int? { cells.firstIndex { $0.key == key } }
}
