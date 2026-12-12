import Foundation

func textEncodingTests() {
    suite("TextEncoding") {
        let japanese = "日本語のテキスト\n二行目"
        check(TextFile.detect(Data(japanese.utf8))?.encoding, .utf8, "UTF-8")
        check(TextFile.detect(Data([0xEF, 0xBB, 0xBF]) + Data("abc".utf8))?.encoding, .utf8BOM, "UTF-8 BOM")
        check(TextFile.detect(Data([0xEF, 0xBB, 0xBF]) + Data("abc".utf8))?.text, "abc", "BOM は本文に入らない")
        check(TextFile.detect(Data([0xFF, 0xFE]) + "hi".data(using: .utf16LittleEndian)!)?.encoding, .utf16LE, "UTF-16 LE")
        check(TextFile.detect(Data([0xFE, 0xFF]) + "hi".data(using: .utf16BigEndian)!)?.encoding, .utf16BE, "UTF-16 BE")

        let sjis = japanese.data(using: TextEncoding.shiftJIS.encoding)!
        check(TextFile.detect(sjis)?.encoding, .shiftJIS, "Shift_JIS")
        check(TextFile.detect(sjis)?.text, japanese, "Shift_JIS の本文")
        let euc = japanese.data(using: .japaneseEUC)!
        check(TextFile.detect(euc)?.encoding, .eucJP, "EUC-JP")
        let jis = japanese.data(using: .iso2022JP)!
        check(TextFile.detect(jis)?.encoding, .iso2022JP, "ISO-2022-JP")

        check(TextFile.isBinary(Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00])), "NUL を含むとバイナリ")
        let plainLE = "hello 日本\nworld".data(using: .utf16LittleEndian)!
        check(TextFile.detect(plainLE)?.encoding, .utf16LEPlain, "BOM なしの UTF-16 LE")
        check(TextFile.detect(plainLE)?.text, "hello 日本\nworld", "BOM なしの UTF-16 LE の本文")
        check(TextFile.detect("abc def".data(using: .utf16BigEndian)!)?.encoding, .utf16BEPlain, "BOM なしの UTF-16 BE")
        check((try? TextFile.encode("ab", format: TextFormat(encoding: .utf16LEPlain, lineEnding: .lf)))?.count, 4, "BOM なしで保存")
        let latin = Data("café naïve".data(using: .isoLatin1)!)
        check(TextFile.detect(latin)?.encoding, .latin1, "UTF-8・Shift_JIS・EUC-JP で読めなければ Latin-1")
        check(TextFile.detect(latin)?.text, "café naïve", "Latin-1 の本文")
        check(TextFile.detect(Data([0x80, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0xFF, 0x81, 0x82]))?.encoding, nil, "制御文字が多ければテキストにしない")
        check(TextFile.detect(Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00])) == nil, "NUL を含むバイナリは UTF-16 にしない")
        check(TextFile.detect(Data((0..<64).flatMap { [UInt8($0 % 7), 0] })) == nil, "16ビットの数値の並びは UTF-16 にしない")
        check(TextFile.detect(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x1A])) == nil, "バイナリは読まない")

        check(TextFile.lineEnding(of: "a\nb\n"), .lf)
        check(TextFile.lineEnding(of: "a\r\nb\r\n"), .crlf)
        check(TextFile.lineEnding(of: "a\rb\r"), .cr)
        check(TextFile.lineEnding(of: "a\r\nb\n"), .lf, "混在は LF 扱い")

        let read = TextFile.read(Data("a\r\nb\r\n".utf8))
        check(read?.text, "a\nb\n", "読むと LF にそろう")
        check(read?.format.lineEnding, .crlf, "元の改行を覚える")
        let written = try TextFile.encode("a\nb\n", format: TextFormat(encoding: .shiftJIS, lineEnding: .crlf))
        check(written, "a\r\nb\r\n".data(using: TextEncoding.shiftJIS.encoding)!, "保存で改行と文字コードを戻す")
        check(try TextFile.encode("x", format: TextFormat(encoding: .utf8BOM)), Data([0xEF, 0xBB, 0xBF, 0x78]), "BOM を付けて保存")

        var threw = false
        do { _ = try TextFile.encode("😀", format: TextFormat(encoding: .shiftJIS)) } catch { threw = true }
        check(threw, "Shift_JIS で表せない文字は保存しない")
    }
}
