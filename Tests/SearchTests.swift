import Foundation

func searchTests() {
    suite("ProjectSearch") {
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let a = base.appendingPathComponent("a.txt"), b = base.appendingPathComponent("b.txt")
        try "foo 1\n".write(to: a, atomically: true, encoding: .utf8)
        try "foo 2\n".write(to: b, atomically: true, encoding: .utf8)
        let read = { (url: URL) in try String(contentsOf: url, encoding: .utf8) }

        let plan = ProjectSearch.replacements("foo", with: "bar", in: base, options: .init(regex: false, caseSensitive: true))
        check(plan.count, 2, "2つのファイルが対象")
        try "foo edited\n".write(to: b, atomically: true, encoding: .utf8)
        let applied = try ProjectSearch.apply(plan)
        check(try read(a), "bar 1\n", "変わっていないファイルは置換する")
        check(try read(b), "foo edited\n", "検索の後に変わったファイルは上書きしない")
        check(applied.skipped.map(\.lastPathComponent), ["b.txt"], "飛ばしたファイルを返す")

        try "bar 1 edited\n".write(to: a, atomically: true, encoding: .utf8)
        let skipped = try ProjectSearch.restore(applied)
        check(try read(a), "bar 1 edited\n", "置換の後に変わったファイルは戻さない")
        check(skipped.map(\.lastPathComponent), ["a.txt"], "戻さなかったファイルを返す")
    }
}
