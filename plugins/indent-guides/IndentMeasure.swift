import AppKit

enum IndentMeasure {
    static func unitSpaces(_ text: NSString, setting: String?) -> Int? {
        if let setting, let value = Int(setting), value > 0 { return value }
        var counts: [Int: Int] = [:]
        var previous = 0
        var index = 0
        var lines = 0
        let length = min(text.length, 200_000)
        while index < length, lines < 2000 {
            let range = text.lineRange(for: NSRange(location: index, length: 0))
            var spaces = 0
            var position = range.location
            while position < NSMaxRange(range), text.character(at: position) == 0x20 { spaces += 1; position += 1 }
            let blank = position >= NSMaxRange(range) || [0x0A, 0x0D].contains(text.character(at: position))
            if !blank, position < NSMaxRange(range), text.character(at: position) != 0x09 {
                let delta = abs(spaces - previous)
                if delta > 0 { counts[delta, default: 0] += 1 }
                previous = spaces
            }
            index = NSMaxRange(range)
            lines += 1
        }
        return counts.filter { (2...8).contains($0.key) }.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
    }

    static func tabWidth(_ style: NSParagraphStyle) -> CGFloat {
        if style.defaultTabInterval > 0 { return style.defaultTabInterval }
        if let first = style.tabStops.first?.location, first > 0 { return first }
        return 28
    }

    static func indent(_ text: NSString, _ range: NSRange, spaceWidth: CGFloat, tabWidth: CGFloat) -> (width: CGFloat, blank: Bool) {
        var x: CGFloat = 0
        var position = range.location
        while position < NSMaxRange(range) {
            let c = text.character(at: position)
            if c == 0x20 {
                x += spaceWidth
            } else if c == 0x09 {
                x = tabWidth > 0 ? (floor(x / tabWidth) + 1) * tabWidth : x + spaceWidth
            } else {
                break
            }
            position += 1
        }
        let blank = position >= NSMaxRange(range) || [0x0A, 0x0D].contains(text.character(at: position))
        return (x, blank)
    }

    static func level(width: CGFloat, unit: CGFloat) -> Int {
        guard unit > 0 else { return 0 }
        let value = (width + 0.5) / unit
        return value.isFinite ? Int(value) : 0
    }
}
