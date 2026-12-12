import AppKit

extension Array {
    func ifEmpty(_ fallback: [Element]) -> [Element] { isEmpty ? fallback : self }
}

private var caretTable: [ObjectIdentifier: [Int]] = [:]
private var adjustingCarets: Set<ObjectIdentifier> = []

extension NSTextView {
    var extraCarets: [Int] {
        get { caretTable[ObjectIdentifier(self)] ?? [] }
        set {
            caretTable[ObjectIdentifier(self)] = newValue.count > 1 ? Array(Set(newValue)).sorted() : nil
            needsDisplay = true
        }
    }

    var caretsAreAdjusting: Bool { adjustingCarets.contains(ObjectIdentifier(self)) }

    var hasMultipleCarets: Bool { selectedRanges.count > 1 || extraCarets.count > 1 }

    private var sortedSelection: [NSRange] {
        let carets = extraCarets
        if carets.count > 1 { return carets.map { NSRange(location: $0, length: 0) } }
        return selectedRanges.map(\.rangeValue).sorted { $0.location < $1.location }
    }

    func setCarets(_ locations: [Int]) {
        let id = ObjectIdentifier(self)
        adjustingCarets.insert(id)
        defer { adjustingCarets.remove(id) }
        let sorted = Array(Set(locations)).sorted()
        guard let last = sorted.last else { return }
        setSelectedRange(NSRange(location: last, length: 0))
        extraCarets = sorted
    }

    func drawExtraCarets() {
        let carets = extraCarets
        guard carets.count > 1, let layout = layoutManager, let container = textContainer else { return }
        let length = (string as NSString).length
        insertionPointColor.setFill()
        for caret in carets where caret != selectedRange().location {
            let index = min(caret, length)
            var rect: NSRect
            if length == 0 {
                rect = NSRect(x: 0, y: 0, width: 1, height: font?.boundingRectForFont.height ?? 14)
            } else if index < length {
                let glyph = layout.glyphIndexForCharacter(at: index)
                rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            } else {
                let glyph = layout.glyphIndexForCharacter(at: length - 1)
                rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                if (string as NSString).character(at: length - 1) == 10 {
                    rect = NSRect(x: 0, y: rect.maxY, width: 1, height: rect.height)
                } else {
                    rect.origin.x = rect.maxX
                }
            }
            NSRect(x: rect.minX + textContainerOrigin.x, y: rect.minY + textContainerOrigin.y, width: 1.5, height: rect.height).fill()
        }
    }

    @discardableResult
    func replaceEachSelection(_ make: (NSRange) -> (range: NSRange, text: String)) -> Bool {
        let edits = sortedSelection.map(make)
        let length = (string as NSString).length
        guard edits.allSatisfy({ NSMaxRange($0.range) <= length && $0.range.location >= 0 }),
              shouldChangeText(inRanges: edits.map { NSValue(range: $0.range) }, replacementStrings: edits.map(\.text)),
              let storage = textStorage else { return false }
        storage.beginEditing()
        for edit in edits.reversed() { storage.replaceCharacters(in: edit.range, with: edit.text) }
        storage.endEditing()
        var shift = 0
        var carets: [NSValue] = []
        for edit in edits {
            let inserted = (edit.text as NSString).length
            carets.append(NSValue(range: NSRange(location: edit.range.location + shift + inserted, length: 0)))
            shift += inserted - edit.range.length
        }
        didChangeText()
        if carets.count > 1 {
            setCarets(carets.map(\.rangeValue.location))
        } else {
            selectedRanges = carets
        }
        return true
    }

    func multiInsert(_ text: String) {
        replaceEachSelection { ($0, text) }
    }

    func multiDeleteBackward() {
        let text = string as NSString
        replaceEachSelection { range in
            guard range.length == 0 else { return (range, "") }
            guard range.location > 0 else { return (range, "") }
            let previous = text.rangeOfComposedCharacterSequence(at: range.location - 1)
            return (previous, "")
        }
    }

    func multiDeleteForward() {
        let text = string as NSString
        replaceEachSelection { range in
            guard range.length == 0, range.location < text.length else { return (range, "") }
            return (text.rangeOfComposedCharacterSequence(at: range.location), "")
        }
    }

    func columnCarets(from start: NSPoint, to end: NSPoint) -> [Int]? {
        guard let layout = layoutManager, (string as NSString).length > 0 else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: min(characterIndexForInsertion(at: start), (string as NSString).length - 1))
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).height
        guard line > 0, abs(end.y - start.y) >= line, abs(end.x - start.x) < max(line / 3, 4) else { return nil }
        var result: [Int] = []
        for y in stride(from: min(start.y, end.y), through: max(start.y, end.y), by: line) {
            let index = characterIndexForInsertion(at: NSPoint(x: start.x, y: y))
            if result.last != index { result.append(index) }
        }
        return result.count > 1 ? result : nil
    }

    func collapseCarets() {
        let location = extraCarets.first ?? selectedRanges.first?.rangeValue.location ?? 0
        extraCarets = []
        setSelectedRange(NSRange(location: location, length: 0))
    }

    private func wordRange(at location: Int) -> NSRange {
        let text = string as NSString
        guard text.length > 0 else { return NSRange(location: 0, length: 0) }
        let range = selectionRange(forProposedRange: NSRange(location: min(location, text.length - 1), length: 0), granularity: .selectByWord)
        return range
    }

    @objc func addNextOccurrence(_ sender: Any?) {
        let text = string as NSString
        let ranges = sortedSelection
        guard let last = selectedRanges.last?.rangeValue else { return }
        if ranges.count == 1, last.length == 0 {
            let word = wordRange(at: last.location)
            guard word.length > 0 else { return }
            setSelectedRange(word)
            return
        }
        let needle = text.substring(with: last)
        guard !needle.isEmpty else { return }
        var found = text.range(of: needle, options: .literal, range: NSRange(location: NSMaxRange(last), length: text.length - NSMaxRange(last)))
        if found.location == NSNotFound { found = text.range(of: needle, options: .literal, range: NSRange(location: 0, length: last.location)) }
        guard found.location != NSNotFound, !ranges.contains(found) else { return }
        selectedRanges = selectedRanges + [NSValue(range: found)]
        scrollRangeToVisible(found)
    }

    @objc func selectAllOccurrences(_ sender: Any?) {
        let text = string as NSString
        var current = selectedRange()
        if current.length == 0 { current = wordRange(at: current.location) }
        guard current.length > 0 else { return }
        let needle = text.substring(with: current)
        var ranges: [NSValue] = []
        var search = NSRange(location: 0, length: text.length)
        while true {
            let found = text.range(of: needle, options: .literal, range: search)
            guard found.location != NSNotFound else { break }
            ranges.append(NSValue(range: found))
            search = NSRange(location: NSMaxRange(found), length: text.length - NSMaxRange(found))
            if ranges.count >= 10_000 { break }
        }
        if !ranges.isEmpty { selectedRanges = ranges }
    }

    @objc func addCaretsToLineEnds(_ sender: Any?) {
        let text = string as NSString
        let selection = selectedRange()
        guard selection.length > 0 else { return }
        var carets: [NSValue] = []
        text.enumerateSubstrings(in: text.lineRange(for: selection), options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            carets.append(NSValue(range: NSRange(location: NSMaxRange(line), length: 0)))
        }
        if !carets.isEmpty { setCarets(carets.map(\.rangeValue.location)) }
    }
}
