import Foundation

enum LogRedactor {
    static let mark = "[伏せ字]"

    private static let patterns: [(NSRegularExpression, String)] = [
        (#"(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?(-----END [A-Z0-9 ]*PRIVATE KEY-----|$)"#, "[伏せ字]"),
        (#"(?i)\b([a-z][a-z0-9+.\-]*://)[^\s/@:]*(:[^\s/@]*)?@"#, "$1[伏せ字]@"),
        (#"(?i)\b((?:proxy-)?authorization["']?\s*[:=]\s*["']?)(?:(?:basic|bearer|token|digest|negotiate)\s+)?[^\s"',]+"#, "$1[伏せ字]"),
        (#"(?i)(--(?:password|passwd|token|secret|api-key)[ =])\S+"#, "$1[伏せ字]"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    static func redact(_ text: String) -> String {
        var result = text
        for (regex, template) in patterns {
            result = regex.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: template)
        }
        return CrashReport.redact(result)
    }
}

struct UTF8Stream {
    private var tail = Data()

    static func boundary(_ data: Data) -> Int {
        let bytes = [UInt8](data.suffix(4))
        for back in stride(from: 1, through: bytes.count, by: 1) {
            let byte = bytes[bytes.count - back]
            if byte & 0xC0 == 0x80 { continue }
            let need = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
            return need > back ? data.count - back : data.count
        }
        return data.count
    }

    mutating func take(_ data: Data) -> String {
        tail.append(data)
        let cut = Self.boundary(tail)
        defer { tail = Data(tail.dropFirst(cut)) }
        return String(decoding: tail.prefix(cut), as: UTF8.self)
    }

    mutating func finish() -> String {
        defer { tail = Data() }
        return String(decoding: tail, as: UTF8.self)
    }
}

struct ProcessLog {
    static let limit = 65_536
    static let lineLimit = 8192
    static let overlap = 1024
    private static let begin = Data("PRIVATE KEY-----".utf8), beginMark = Data("-----BEGIN".utf8), endMark = Data("-----END".utf8)

    private(set) var lines: [String] = []
    private(set) var size = 0
    private var pending = Data()
    private var inKey = false
    private var dropping = false

    var text: String { lines.joined(separator: "\n") }

    private mutating func add(_ line: String) {
        lines.append(line)
        size += line.utf8.count + 1
        var extra = 0
        while size > Self.limit, extra < lines.count - 1 {
            size -= lines[extra].utf8.count + 1
            extra += 1
        }
        lines.removeFirst(extra)
    }

    mutating func trim(to bytes: Int) {
        var extra = 0
        while size > bytes, extra < lines.count {
            size -= lines[extra].utf8.count + 1
            extra += 1
        }
        lines.removeFirst(extra)
    }

    private mutating func track(_ line: Data) -> Bool {
        let hidden = inKey
        guard line.range(of: Self.begin) != nil else { return hidden }
        let start = line.range(of: Self.beginMark, options: .backwards)?.lowerBound, stop = line.range(of: Self.endMark, options: .backwards)?.lowerBound
        if let start { inKey = stop.map { $0 < start } ?? true } else if stop != nil { inKey = false }
        return hidden || inKey
    }

    private mutating func line(_ data: Data) {
        if track(data) { return add(LogRedactor.mark) }
        var data = data
        if dropping {
            dropping = false
            data = data.firstIndex { $0 == 32 || $0 == 9 }.map { Data(data[$0...]) } ?? Data()
        }
        add(LogRedactor.redact(String(decoding: data, as: UTF8.self)))
    }

    mutating func append(_ data: Data) {
        var data = data
        if data.count > Self.limit * 2 {
            let cut = data.index(data.endIndex, offsetBy: -Self.limit)
            let start = data[cut...].firstIndex(of: 10).map { $0 + 1 } ?? cut
            let skipped = pending + data[..<start]
            pending = Data()
            _ = track(Data(skipped))
            dropping = start == cut
            add("…")
            data = Data(data[start...])
        }
        pending.append(data)
        var rest = pending[...]
        while let end = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            if end > rest.startIndex { long(Data(rest[..<end]), final: true) }
            rest = rest[(end + 1)...]
        }
        pending = Data(rest)
        if pending.count > Self.lineLimit + Self.overlap { pending = long(pending, final: false) }
    }

    @discardableResult
    private mutating func long(_ data: Data, final: Bool) -> Data {
        var rest = data
        while rest.count > Self.lineLimit + Self.overlap {
            let window = Data(rest.prefix(Self.lineLimit + Self.overlap))
            let whole = LogRedactor.redact(String(decoding: window.prefix(UTF8Stream.boundary(window)), as: UTF8.self))
            var cut: Int?
            for back in stride(from: 0, to: Self.overlap, by: 64) {
                let size = UTF8Stream.boundary(Data(window.prefix(Self.lineLimit - back)))
                let head = String(decoding: window.prefix(size), as: UTF8.self), tail = Data(window.dropFirst(size))
                if LogRedactor.redact(head) + LogRedactor.redact(String(decoding: tail.prefix(UTF8Stream.boundary(tail)), as: UTF8.self)) == whole { cut = size; break }
            }
            if let cut {
                line(Data(rest.prefix(cut)))
                rest = Data(rest.dropFirst(cut))
            } else {
                add(LogRedactor.mark)
                dropping = true
                rest = rest.firstIndex { $0 == 32 || $0 == 9 }.flatMap { $0 >= Self.lineLimit ? Data(rest[$0...]) : nil } ?? Data(rest.dropFirst(window.count))
            }
        }
        guard final else { return rest }
        line(rest)
        return Data()
    }

    mutating func finish() {
        if !pending.isEmpty { long(pending, final: true) }
        pending = Data()
    }
}
