import AppKit

func indentGuidesTests() {
    suite("インデントの縦線") {
        let style = Settings.paragraphStyle
        check(NSParagraphStyle.default.defaultTabInterval, 0, "AppKit の既定は 0")
        let tab = IndentMeasure.tabWidth(style)
        check(tab, 28, "既定のタブ位置を使う")
        let custom = NSMutableParagraphStyle()
        custom.defaultTabInterval = 40
        check(IndentMeasure.tabWidth(custom), 40)
        let empty = NSMutableParagraphStyle()
        empty.tabStops = []
        check(IndentMeasure.tabWidth(empty), 28, "タブ位置がない")

        func width(_ line: String, tab: CGFloat) -> CGFloat {
            let text = line as NSString
            return IndentMeasure.indent(text, NSRange(location: 0, length: text.length), spaceWidth: 7, tabWidth: tab).width
        }
        check(width("\tx", tab: tab), 28)
        check(width("  \tx", tab: tab), 28, "空白の後のタブ")
        check(width("\t  x", tab: tab), 42, "タブの後の空白")
        check(width("\t\tx", tab: 0), 14, "タブ幅 0 でも有限")
        check(IndentMeasure.indent("\t\n", NSRange(location: 0, length: 2), spaceWidth: 7, tabWidth: tab).blank)

        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 100))
        view.textStorage?.setAttributedString(NSAttributedString(string: "  \t\tx", attributes: [.font: Settings.font, .paragraphStyle: style]))
        if let layout = view.layoutManager, let container = view.textContainer {
            layout.ensureLayout(for: container)
            let x = layout.location(forGlyphAt: 4).x - container.lineFragmentPadding
            check(abs(x - width("  \t\tx", tab: tab)) < 0.5, "実際の文字の位置と合う")
        }

        check(IndentMeasure.level(width: 56, unit: 28), 2)
        check(IndentMeasure.level(width: 27, unit: 28), 0)
        check(IndentMeasure.level(width: 56, unit: 0), 0)
        check(IndentMeasure.level(width: .nan, unit: 28), 0)
        check(IndentMeasure.level(width: .infinity, unit: 28), 0)

        check(IndentMeasure.unitSpaces("a\n  b\n    c\n", setting: nil), 2)
        check(IndentMeasure.unitSpaces("a\n    b\n        c\n", setting: nil), 4)
        check(IndentMeasure.unitSpaces("a\n  b\n", setting: "8"), 8)
        check(IndentMeasure.unitSpaces("a\n\tb\n", setting: nil), nil)
    }
}
