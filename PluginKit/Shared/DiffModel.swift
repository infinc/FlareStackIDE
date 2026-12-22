import Foundation

struct DiffRow: Equatable {
    enum Kind { case same, removed, added, changed }
    let kind: Kind
    let old: (number: Int, text: String)?
    let new: (number: Int, text: String)?

    static func == (a: DiffRow, b: DiffRow) -> Bool {
        a.kind == b.kind && a.old?.number == b.old?.number && a.old?.text == b.old?.text
            && a.new?.number == b.new?.number && a.new?.text == b.new?.text
    }
}

enum DiffModel {
    static func lines(_ text: String) -> [String] {
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    static func rows(old: String, new: String) -> [DiffRow] {
        let a = lines(old), b = lines(new)
        let difference = b.difference(from: a).inferringMoves()
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var rows: [DiffRow] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            var gone: [Int] = [], came: [Int] = []
            while i < a.count, removed.contains(i) { gone.append(i); i += 1 }
            while j < b.count, inserted.contains(j) { came.append(j); j += 1 }
            if gone.isEmpty && came.isEmpty {
                guard i < a.count, j < b.count else { break }
                rows.append(DiffRow(kind: .same, old: (i + 1, a[i]), new: (j + 1, b[j])))
                i += 1
                j += 1
                continue
            }
            for k in 0..<max(gone.count, came.count) {
                let o = k < gone.count ? (gone[k] + 1, a[gone[k]]) : nil
                let n = k < came.count ? (came[k] + 1, b[came[k]]) : nil
                rows.append(DiffRow(kind: o == nil ? .added : n == nil ? .removed : .changed, old: o, new: n))
            }
        }
        return rows
    }

    static func unified(_ rows: [DiffRow]) -> [(prefix: Character, text: String, kind: DiffRow.Kind)] {
        rows.flatMap { row -> [(prefix: Character, text: String, kind: DiffRow.Kind)] in
            switch row.kind {
            case .same: return [(" ", row.new?.text ?? "", .same)]
            case .removed: return [("-", row.old?.text ?? "", .removed)]
            case .added: return [("+", row.new?.text ?? "", .added)]
            case .changed: return [("-", row.old?.text ?? "", .removed), ("+", row.new?.text ?? "", .added)]
            }
        }
    }
}
