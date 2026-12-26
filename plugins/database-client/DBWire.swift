import Foundation

enum DBValue: Equatable, Hashable {
    case null
    case text(String)
    case bytes([UInt8])

    var string: String? {
        switch self {
        case .null: return nil
        case .text(let text): return text
        case .bytes(let bytes): return "0x" + bytes.map { String(format: "%02x", $0) }.joined()
        }
    }

    var display: String {
        switch self {
        case .null: return "NULL"
        case .text(let text): return text
        case .bytes(let bytes): return "0x" + bytes.prefix(32).map { String(format: "%02x", $0) }.joined() + (bytes.count > 32 ? "… (\(bytes.count) B)" : "")
        }
    }
}

struct DBColumn: Equatable {
    var name: String
    var type = 0
    var binary = false
    var numeric = false
}

struct DBResult: Equatable {
    var columns: [DBColumn] = []
    var rows: [[DBValue]] = []
    var affected: Int?
    var truncated = false
}

struct DBCursor {
    let bytes: [UInt8]
    var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var remaining: Int { bytes.count - offset }
    var peek: UInt8? { offset < bytes.count ? bytes[offset] : nil }

    mutating func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, count <= remaining else { throw DBFailure.malformed("データが途中で終わっています") }
        defer { offset += count }
        return Array(bytes[offset..<offset + count])
    }

    mutating func byte() throws -> UInt8 { try take(1)[0] }
    mutating func big(_ count: Int) throws -> UInt64 { try take(count).reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func little(_ count: Int) throws -> UInt64 { try take(count).reversed().reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func int32() throws -> Int { Int(Int32(truncatingIfNeeded: try big(4))) }

    mutating func cString() throws -> String {
        guard let end = bytes[offset...].firstIndex(of: 0) else { throw DBFailure.malformed("文字列の終わりがありません") }
        defer { offset = end + 1 }
        return String(decoding: bytes[offset..<end], as: UTF8.self)
    }

    mutating func lengthEncoded() throws -> Int {
        let first = try byte()
        switch first {
        case 0xFC: return Int(try little(2))
        case 0xFD: return Int(try little(3))
        case 0xFE:
            guard let value = Int(exactly: try little(8)) else { throw DBFailure.malformed("長さが大きすぎます") }
            return value
        case 0xFB, 0xFF: throw DBFailure.malformed("長さの形式が不正です")
        default: return Int(first)
        }
    }

    mutating func lengthString() throws -> [UInt8] { try take(try lengthEncoded()) }
}

extension Array where Element == UInt8 {
    mutating func big<T: FixedWidthInteger>(_ value: T) { Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) } }
    mutating func little<T: FixedWidthInteger>(_ value: T) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func cString(_ text: String) throws {
        guard !text.utf8.contains(0) else { throw DBFailure.local("NUL 文字は使えません") }
        append(contentsOf: text.utf8)
        append(0)
    }

    mutating func lengthEncoded(_ value: Int) {
        switch value {
        case ..<251: append(UInt8(value))
        case ..<65536: append(0xFC); little(UInt16(value))
        case ..<16_777_216: append(0xFD); append(contentsOf: [UInt8(value & 255), UInt8(value >> 8 & 255), UInt8(value >> 16)])
        default: append(0xFE); little(UInt64(value))
        }
    }
}

struct DBInbox {
    static let limit = 64 * 1024 * 1024
    private var bytes: [UInt8] = []
    private var start = 0
    var count: Int { bytes.count - start }

    mutating func feed(_ more: [UInt8]) {
        if start > 0, start == bytes.count || start > 1 << 20 {
            bytes.removeFirst(start)
            start = 0
        }
        bytes.append(contentsOf: more)
    }

    func peek(_ offset: Int) -> UInt8 { bytes[start + offset] }

    mutating func take(_ count: Int) -> [UInt8] {
        defer { start += count }
        return Array(bytes[start..<start + count])
    }
}

struct PGMessage: Equatable {
    let type: Character
    let body: [UInt8]
}

struct PGFramer {
    var inbox = DBInbox()

    mutating func feed(_ bytes: [UInt8]) { inbox.feed(bytes) }

    mutating func next() throws -> PGMessage? {
        guard inbox.count >= 5 else { return nil }
        let length = (1...4).reduce(0) { $0 << 8 | Int(inbox.peek($1)) }
        guard length >= 4 else { throw DBFailure.malformed("長さが不正です（\(length)）") }
        guard length <= DBInbox.limit else { throw DBFailure.malformed("1つのメッセージが 64 MB を超えています") }
        guard inbox.count >= length + 1 else { return nil }
        let head = inbox.take(5)
        return PGMessage(type: Character(UnicodeScalar(head[0])), body: inbox.take(length - 4))
    }
}

struct MyFramer {
    static let full = 0xFF_FFFF
    var inbox = DBInbox()
    var sequence: UInt8 = 0
    private var partial: [UInt8] = []

    mutating func feed(_ bytes: [UInt8]) { inbox.feed(bytes) }

    mutating func next() throws -> [UInt8]? {
        while inbox.count >= 4 {
            let length = Int(inbox.peek(0)) | Int(inbox.peek(1)) << 8 | Int(inbox.peek(2)) << 16
            guard inbox.peek(3) == sequence else { throw DBFailure.malformed("パケットの順序番号が合いません（\(inbox.peek(3)) / \(sequence)）") }
            guard partial.count + length <= DBInbox.limit else { throw DBFailure.malformed("1つのメッセージが 64 MB を超えています") }
            guard inbox.count >= length + 4 else { return nil }
            _ = inbox.take(4)
            sequence &+= 1
            partial += inbox.take(length)
            if length < Self.full {
                defer { partial = [] }
                return partial
            }
        }
        return nil
    }

    static func packets(_ payload: [UInt8], sequence: inout UInt8) -> [UInt8] {
        var out: [UInt8] = [], offset = 0
        while true {
            let length = min(payload.count - offset, full)
            out += [UInt8(length & 255), UInt8(length >> 8 & 255), UInt8(length >> 16), sequence]
            out += payload[offset..<offset + length]
            sequence &+= 1
            offset += length
            if length < full { return out }
        }
    }
}
