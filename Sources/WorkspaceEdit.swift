import Foundation

struct WorkspaceEdit {
    struct Change: Equatable {
        var range: NSRange
        var text: String
    }

    struct File {
        var url: URL
        var changes: [Change]
    }

    var title: String
    private(set) var files: [File] = []
    private var index: [DocumentID: Int] = [:]

    init(title: String) { self.title = title }

    var count: Int { files.reduce(0) { $0 + $1.changes.count } }

    mutating func add(_ changes: [Change], to url: URL) {
        guard !changes.isEmpty else { return }
        let id = DocumentID.of(url)
        if let found = index[id] {
            files[found].changes += changes
        } else {
            index[id] = files.count
            files.append(File(url: url, changes: changes))
        }
    }

    static func ordered(_ changes: [Change], length: Int) -> [Change]? {
        let sorted = changes.enumerated().sorted {
            let a = $0.element.range, b = $1.element.range
            if a.location != b.location { return a.location < b.location }
            if (a.length == 0) != (b.length == 0) { return a.length == 0 }
            return $0.offset < $1.offset
        }.map(\.element)
        var end = 0
        for change in sorted {
            guard change.range.location >= end, change.range.length >= 0, NSMaxRange(change.range) <= length else { return nil }
            end = NSMaxRange(change.range)
        }
        return sorted
    }

    static func apply(_ changes: [Change], to text: String) -> String? {
        let old = text as NSString
        guard let sorted = ordered(changes, length: old.length) else { return nil }
        let out = NSMutableString(capacity: old.length)
        var position = 0
        for change in sorted {
            out.append(old.substring(with: NSRange(location: position, length: change.range.location - position)))
            out.append(change.text)
            position = NSMaxRange(change.range)
        }
        out.append(old.substring(from: position))
        return out as String
    }

    func plan(encoding: (URL) -> TextEncoding? = { _ in nil }) throws -> EditPlan {
        var plan = EditPlan(title: title)
        var unreadable: [String] = [], overlapping: [String] = []
        for file in files {
            guard let data = try? Data(contentsOf: file.url), let read = TextFile.read(data, encoding: encoding(file.url)),
                  (try? TextFile.encode(read.text, format: read.format)) == data else {
                unreadable.append(file.url.path)
                continue
            }
            guard let text = Self.apply(file.changes, to: read.text) else {
                overlapping.append(file.url.path)
                continue
            }
            try plan.add(file.url, original: data, text: text, format: read.format, count: file.changes.count)
        }
        if !unreadable.isEmpty { throw RefactorFailure(message: "読み込めないか、元の文字コードのまま保存できないファイルがあるため、何も変更していません", files: unreadable) }
        if !overlapping.isEmpty { throw RefactorFailure(message: "編集する範囲が重なっているか、本文と合わないため、何も変更していません", files: overlapping) }
        return plan
    }
}

struct EditPlan {
    struct Item {
        var url: URL
        var original: Data
        var data: Data
        var modified: Date?
        var count: Int
    }

    var title: String
    private(set) var items: [Item] = []

    init(title: String) { self.title = title }

    var count: Int { items.reduce(0) { $0 + $1.count } }

    mutating func add(_ url: URL, original: Data, text: String, format: TextFormat, count: Int) throws {
        let data: Data
        do { data = try TextFile.encode(text, format: format) } catch {
            throw RefactorFailure(message: error.localizedDescription + "\n" + L("何も変更していません"), files: [url.path])
        }
        guard data != original else { return }
        items.append(Item(url: url, original: original, data: data, modified: DiskStamp(url)?.date, count: count))
    }

    var transaction: RefactorTransaction {
        RefactorTransaction(title: title, writes: items.map { .init(path: $0.url.path, original: $0.original, data: $0.data, modified: $0.modified) })
    }
}
