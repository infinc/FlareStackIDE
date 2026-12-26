import Foundation

func selectionExpansionTests() {
    suite("選択範囲の拡張") {
        func steps(_ source: String, from location: Int, _ count: Int) -> [String] {
            let text = source as NSString
            var selection = NSRange(location: location, length: 0)
            var out: [String] = []
            for _ in 0..<count {
                guard let next = SelectionExpansion.expand(text, from: selection) else { break }
                out.append(text.substring(with: next))
                selection = next
            }
            return out
        }
        check(steps("call(foo, bar)", from: 7, 3), ["foo", "foo, bar", "(foo, bar)"], "語 → 括弧の中 → 括弧ごと")
        check(steps("a = \"hello world\"", from: 6, 3), ["hello", "hello world", "\"hello world\""], "語 → 引用符の中 → 引用符ごと")
        let python = "def f():\n    x = 1\n    y = 2\nz = 3\n"
        check(steps(python, from: 13, 5).last, python, "最後はファイル全体")
        check(steps(python, from: 13, 4).contains("    x = 1\n    y = 2\n"), true, "字下げのブロックに広がる")
        check(SelectionExpansion.expand("" as NSString, from: NSRange(location: 0, length: 0)), nil, "空のファイルでは広がらない")
    }
}
