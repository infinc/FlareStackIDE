import AppKit

func performanceTests() {
    suite("HiddenRanges") {
        let hidden = HiddenRanges([NSRange(location: 20, length: 5), NSRange(location: 2, length: 3), NSRange(location: 4, length: 4)])
        check(hidden.contains(2))
        check(hidden.contains(7))
        check(!hidden.contains(8))
        check(hidden.contains(24))
        check(!hidden.contains(25))
        check(!HiddenRanges([]).contains(0))
    }

    suite("HighlightState") {
        let storage = NSTextStorage(string: "let a = 1\nlet b = 2\n")
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let state = HighlightState()
        state.watch(storage)
        let color = { (index: Int) in layout.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor }
        state.apply([(NSRange(location: 0, length: 3), .red), (NSRange(location: 10, length: 3), .red)], to: layout, length: storage.length)
        check(color(0) == .red, "先頭")
        check(color(4) == nil, "色なし")
        check(color(11) == .red, "2行目")
        storage.replaceCharacters(in: NSRange(location: 4, length: 0), with: "xy")
        state.apply([(NSRange(location: 0, length: 3), .red), (NSRange(location: 4, length: 2), .blue), (NSRange(location: 12, length: 3), .green)],
                    to: layout, length: storage.length)
        check(color(0) == .red, "変わらない範囲")
        check(color(4) == .blue, "編集した範囲")
        check(color(13) == .green, "後ろの範囲")
        check(color(7) == nil, "消えた色")
        state.apply([], to: layout, length: storage.length)
        check(color(0) == nil, "全部消す")
        check(color(13) == nil, "全部消す（後ろ）")
    }

    suite("Buffer.changedOnDisk") {
        let folder = try temporaryFolder()
        let url = folder.appendingPathComponent("a.txt")
        try "one".write(to: url, atomically: true, encoding: .utf8)
        let buffer = Buffer(url: url)
        check(buffer.changedOnDisk, "保存前は判定しない")
        buffer.text = "two"
        try buffer.save()
        check(!buffer.changedOnDisk, "自分の保存")
        try "three!".write(to: url, atomically: true, encoding: .utf8)
        check(buffer.changedOnDisk, "外部の変更")
        try? FileManager.default.removeItem(at: folder)
    }
}
