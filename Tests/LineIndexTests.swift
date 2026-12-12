import AppKit

func lineIndexTests() {
    suite("LineIndex") {
        check(LineIndex.starts("a\nb\nc" as NSString), [0, 2, 4], "LF")
        check(LineIndex.starts("a\r\nb\r\nc" as NSString), [0, 3, 6], "CRLF は1つの改行")
        check(LineIndex.starts("a\rb\nc" as NSString), [0, 2, 4], "単独の CR も改行（NSTextView と同じ）")
        check(LineIndex.starts("a\r" as NSString), [0, 2], "末尾の CR")
        check(LineIndex.position(of: 2, in: "a\rb" as NSString).line, 1, "CR の後は次の行")
        check(LineIndex.position(of: 2, in: "a\r\nb" as NSString).line, 0, "CR と LF の間は同じ行")

        var lineCount = 0
        "a\rb\r\nc\nd".enumerateLines { _, _ in lineCount += 1 }
        check(LineIndex.starts("a\rb\r\nc\nd" as NSString).count, lineCount, "検索（enumerateLines）と同じ行数")

        let storage = NSTextStorage(string: "a\r\nb\nc")
        _ = LineIndex.starts(of: storage)
        let edits: [(NSRange, String)] = [
            (NSRange(location: 2, length: 1), ""),
            (NSRange(location: 2, length: 0), "\n"),
            (NSRange(location: 1, length: 1), ""),
            (NSRange(location: 1, length: 0), "\r"),
            (NSRange(location: 0, length: 0), "x\r"),
            (NSRange(location: 3, length: 0), "\r\n\r"),
            (NSRange(location: 0, length: 4), "q"),
        ]
        for (range, text) in edits {
            storage.replaceCharacters(in: range, with: text)
            check(LineIndex.starts(of: storage), LineIndex.starts(storage.mutableString), "差分更新が全体の計算と同じ: \(storage.string.debugDescription)")
        }
    }
}
