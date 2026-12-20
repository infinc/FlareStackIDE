import AppKit

final class HiddenRanges {
    let ranges: [NSRange]
    private let merged: [NSRange]

    init(_ ranges: [NSRange]) {
        self.ranges = ranges
        var merged: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) where range.length > 0 {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        self.merged = merged
    }

    func contains(_ index: Int) -> Bool {
        var low = 0, high = merged.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(merged[mid]) <= index { low = mid + 1 } else { high = mid }
        }
        return low < merged.count && NSLocationInRange(index, merged[low])
    }
}

final class HighlightState {
    var spans: [(range: NSRange, color: NSColor)] = []
    var generation = 0
    private(set) var edits = 0
    private var length = 0
    private var edited: NSRange?
    weak var storage: NSTextStorage?
    private var observer: NSObjectProtocol?

    func watch(_ storage: NSTextStorage) {
        guard storage !== self.storage else { return }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        self.storage = storage
        reset(length: storage.length)
        observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { [weak self] _ in
            guard storage.editedMask.contains(.editedCharacters) else { return }
            self?.noteEdit(storage.editedRange, delta: storage.changeInLength)
        }
    }

    func reset(length: Int) {
        spans = []
        edited = nil
        self.length = length
    }

    private func noteEdit(_ range: NSRange, delta: Int) {
        edits += 1
        guard let old = edited else {
            edited = range
            return
        }
        let start = min(old.location, range.location)
        let end = max(NSMaxRange(old) + max(delta, 0), NSMaxRange(range))
        edited = NSRange(location: start, length: end - start)
    }

    private static func same(_ a: (range: NSRange, color: NSColor), _ b: (range: NSRange, color: NSColor), shift: Int = 0) -> Bool {
        a.range.location + shift == b.range.location && a.range.length == b.range.length && a.color == b.color
    }

    func apply(_ new: [(range: NSRange, color: NSColor)], to layout: NSLayoutManager, length: Int) {
        let whole = NSRange(location: 0, length: length)
        let old = spans
        let delta = length - self.length
        var dirty = whole
        if !old.isEmpty {
            let limit = min(old.count, new.count)
            var head = 0
            while head < limit, Self.same(old[head], new[head]), edited.map({ NSMaxRange(old[head].range) <= $0.location }) ?? true { head += 1 }
            var tail = 0
            while tail < limit - head, Self.same(old[old.count - 1 - tail], new[new.count - 1 - tail], shift: delta),
                  edited.map({ new[new.count - 1 - tail].range.location >= NSMaxRange($0) }) ?? true { tail += 1 }
            var start = Int.max, end = Int.min
            func cover(_ location: Int, _ upper: Int) {
                start = min(start, location)
                end = max(end, upper)
            }
            for span in old[head..<(old.count - tail)] {
                cover(min(span.range.location, span.range.location + delta), max(NSMaxRange(span.range), NSMaxRange(span.range) + delta))
            }
            for span in new[head..<(new.count - tail)] { cover(span.range.location, NSMaxRange(span.range)) }
            if let edited { cover(edited.location, NSMaxRange(edited)) }
            guard start < end else {
                spans = new
                self.length = length
                edited = nil
                return
            }
            dirty = NSIntersectionRange(NSRange(location: max(start, 0), length: end - max(start, 0)), whole)
        }
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: dirty)
        for span in new {
            let clipped = NSIntersectionRange(span.range, dirty)
            if clipped.length > 0 { layout.addTemporaryAttribute(.foregroundColor, value: span.color, forCharacterRange: clipped) }
        }
        spans = new
        self.length = length
        edited = nil
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}

private final class BackgroundMarks {
    var owners: [String: [(range: NSRange, color: NSColor)]] = [:]
    weak var storage: NSTextStorage?
    var stale = true
    private var observer: NSObjectProtocol?

    func watch(_ storage: NSTextStorage) {
        guard storage !== self.storage else { return }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        self.storage = storage
        stale = true
        observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { [weak self] _ in
            if storage.editedMask.contains(.editedCharacters) { self?.stale = true }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}

extension NSTextView {
    var codeLength: Int { textStorage?.length ?? 0 }
    var codeText: NSString { textStorage?.mutableString ?? NSString() }
}

final class FixedLineHeights: NSObject, NSLayoutManagerDelegate {
    private struct Metrics {
        let height: CGFloat
        let spacing: CGFloat
        let baseline: CGFloat
    }

    private static var cached: Metrics?
    private static let reset: Void = {
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in cached = nil }
    }()

    private static var metrics: Metrics {
        _ = reset
        if let cached { return cached }
        let font = Settings.font
        let height = Settings.lineHeight
        let value = Metrics(height: height, spacing: Settings.lineSpacing,
                            baseline: (height - (font.ascender - font.descender)) / 2 + font.ascender)
        cached = value
        return value
    }

    private let hidden = NSMapTable<NSTextStorage, HiddenRanges>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    func setHidden(_ ranges: [NSRange], for textView: NSTextView, invalidating: Bool = true) {
        guard let storage = textView.textStorage else { return }
        let old = hidden.object(forKey: storage)?.ranges ?? []
        guard old != ranges else { return }
        if ranges.isEmpty { hidden.removeObject(forKey: storage) } else { hidden.setObject(HiddenRanges(ranges), forKey: storage) }
        if invalidating { invalidate(old + ranges, in: textView) }
    }

    func invalidate(_ ranges: [NSRange], in textView: NSTextView) {
        guard let storage = textView.textStorage, let layout = textView.layoutManager else { return }
        let whole = NSRange(location: 0, length: storage.length)
        for range in ranges {
            let clipped = NSIntersectionRange(NSRange(location: max(range.location - 1, 0), length: range.length + 1), whole)
            guard clipped.length > 0 else { continue }
            layout.invalidateGlyphs(forCharacterRange: clipped, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: clipped, actualCharacterRange: nil)
        }
        textView.needsDisplay = true
    }

    private func hidden(in layoutManager: NSLayoutManager) -> HiddenRanges? {
        layoutManager.textStorage.flatMap { hidden.object(forKey: $0) }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard let hidden = hidden(in: layoutManager) else { return 0 }
        var changed = Array(UnsafeBufferPointer(start: properties, count: glyphRange.length))
        for i in 0..<glyphRange.length where hidden.contains(characterIndexes[i]) { changed[i] = .null }
        layoutManager.setGlyphs(glyphs, properties: changed, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
        return glyphRange.length
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        hidden(in: layoutManager)?.contains(charIndex) == true ? .zeroAdvancement : action
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        let metrics = Self.metrics
        lineFragmentRect.pointee.size.height = metrics.height + metrics.spacing
        lineFragmentUsedRect.pointee.size.height = metrics.height
        baselineOffset.pointee = metrics.baseline
        return true
    }
}

final class CodeScrollView: NSScrollView {
    private var lastInset: CGFloat = 0

    var gutter: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let gutter { addSubview(gutter) }
            paintGutter()
            tile()
        }
    }

    static func make() -> CodeScrollView {
        let scroll = CodeScrollView()
        scroll.contentView = CodeClipView()
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let textView = CodeTextView(frame: .zero, textContainer: container)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width, .height]
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false
        return scroll
    }

    var gutterWidth: CGFloat { gutter?.frame.width ?? 0 }

    override var backgroundColor: NSColor {
        didSet {
            wantsLayer = true
            layer?.backgroundColor = Settings.isTranslucent(.editor) ? nil : backgroundColor.cgColor
            paintGutter()
        }
    }

    override var isOpaque: Bool { Settings.isTranslucent(.editor) ? false : super.isOpaque }

    override func updateLayer() {
        super.updateLayer()
        if Settings.isTranslucent(.editor) { layer?.backgroundColor = nil }
    }

    private func paintGutter() {
        guard let gutter else { return }
        gutter.wantsLayer = true
        gutter.layer?.backgroundColor = Settings.editorFill.cgColor
    }

    override func tile() {
        super.tile()
        (contentView as? CodeClipView)?.fitWidth()
        let inset = contentView.contentInsets.left
        if abs(inset - lastInset) > 0.5 {
            var origin = contentView.bounds.origin
            origin.x -= inset - lastInset
            lastInset = inset
            contentView.setBoundsOrigin(origin)
            reflectScrolledClipView(contentView)
        }
        guard let gutter else { return }
        let width = gutter.frame.width
        verticalScroller?.frame.origin.x -= width
        horizontalScroller?.frame.size.width -= width
        gutter.frame = NSRect(x: bounds.maxX - width, y: 0, width: width, height: bounds.height)
    }
}

final class CodeTextView: NSTextView {
    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard hasMultipleCarets, replacementRange.location == NSNotFound else { return super.insertText(string, replacementRange: replacementRange) }
        multiInsert((string as? NSAttributedString)?.string ?? (string as? String) ?? "")
    }

    override func insertNewline(_ sender: Any?) {
        guard hasMultipleCarets else { return super.insertNewline(sender) }
        multiInsert("\n")
    }

    override func deleteBackward(_ sender: Any?) {
        guard hasMultipleCarets else { return super.deleteBackward(sender) }
        multiDeleteBackward()
    }

    override func deleteForward(_ sender: Any?) {
        guard hasMultipleCarets else { return super.deleteForward(sender) }
        multiDeleteForward()
    }

    override func cancelOperation(_ sender: Any?) {
        guard hasMultipleCarets else { return super.cancelOperation(sender) }
        collapseCarets()
    }

    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option, event.clickCount == 1 else { return super.mouseDown(with: event) }
        let before = extraCarets.count > 1 ? extraCarets : (selectedRange().length == 0 ? [selectedRange().location] : [])
        let start = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
        if let window, let column = columnCarets(from: start, to: convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
            return setCarets(column)
        }
        guard selectedRanges.count == 1, selectedRange().length == 0, !before.isEmpty else { return }
        let caret = selectedRange().location
        setCarets(before.contains(caret) ? before.filter { $0 != caret }.ifEmpty([caret]) : before + [caret])
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if !caretsAreAdjusting, !extraCarets.isEmpty { extraCarets = [] }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawExtraCarets()
    }

    override func insertTab(_ sender: Any?) {
        guard let unit = editorConfigIndent, unit != "\t" else { return super.insertTab(sender) }
        let text = codeText, caret = selectedRange().location
        let lineStart = text.lineRange(for: NSRange(location: caret, length: 0)).location
        let column = text.substring(with: NSRange(location: lineStart, length: caret - lineStart)).count
        insertText(String(repeating: " ", count: unit.count - column % unit.count), replacementRange: selectedRange())
    }

    override func scroll(_ point: NSPoint) {
        var point = point
        if let clip = enclosingScrollView?.contentView, clip.documentView === self, frame.minX == 0,
           point.x <= 0, clip.bounds.minX < 0, clip.bounds.minX >= -clip.contentInsets.left - 0.5 {
            point.x = clip.bounds.minX
        }
        super.scroll(point)
    }

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        var rect = rect
        if let clip = enclosingScrollView?.contentView, clip.documentView === self, frame.minX == 0,
           clip.bounds.minX < 0, clip.bounds.minX >= -clip.contentInsets.left - 0.5 {
            let left = clip.bounds.minX + clip.contentInsets.left
            if rect.minX >= left, rect.minX < clip.bounds.maxX {
                rect.origin.x = left
                rect.size.width = 1
            }
        }
        return super.scrollToVisible(rect)
    }
}

final class CodeClipView: NSClipView {
    private var fullWidth: CGFloat = 0

    override var isOpaque: Bool { Settings.isTranslucent(.editor) ? false : super.isOpaque }

    private var reserved: CGFloat { (superview as? CodeScrollView)?.gutterWidth ?? 0 }

    override func setFrameSize(_ newSize: NSSize) {
        fullWidth = newSize.width
        super.setFrameSize(NSSize(width: max(newSize.width - reserved, 0), height: newSize.height))
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateMask), name: NSView.boundsDidChangeNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(updateMask), name: .settingsChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        updateMask()
    }

    @objc private func updateMask() {
        let inset = contentInsets.left
        guard inset > 0, Settings.isTranslucent(.editor) else {
            if layer?.mask != nil { layer?.mask = nil }
            return
        }
        wantsLayer = true
        let mask = layer?.mask ?? {
            let made = CALayer()
            made.backgroundColor = NSColor.black.cgColor
            layer?.mask = made
            return made
        }()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = NSRect(x: bounds.minX + inset, y: bounds.minY, width: max(bounds.width - inset, 0), height: bounds.height)
        CATransaction.commit()
    }

    func fitWidth() {
        guard fullWidth > 0 else { return }
        let width = max(fullWidth - reserved, 0)
        if abs(frame.width - width) > 0.5 { super.setFrameSize(NSSize(width: width, height: frame.height)) }
    }
}

enum CodeView {
    static let lineHeights = FixedLineHeights()
    private static let backgrounds = NSMapTable<NSTextView, BackgroundMarks>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    static func setBackgrounds(_ marks: [(range: NSRange, color: NSColor)], owner: String, in textView: NSTextView) {
        guard let layout = textView.layoutManager, let storage = textView.textStorage else { return }
        let table = backgrounds.object(forKey: textView) ?? BackgroundMarks()
        backgrounds.setObject(table, forKey: textView)
        table.watch(storage)
        let old = table.owners[owner] ?? []
        table.owners[owner] = marks.isEmpty ? nil : marks
        let whole = NSRange(location: 0, length: storage.length)
        let dirty: [NSRange]
        if table.stale || old.count + marks.count > 32 {
            dirty = [whole]
            table.stale = false
        } else {
            dirty = (old + marks).map { NSIntersectionRange($0.range, whole) }.filter { $0.length > 0 }
        }
        dirty.forEach { layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: $0) }
        for key in table.owners.keys.sorted() {
            for mark in table.owners[key] ?? [] where NSMaxRange(mark.range) <= storage.length {
                for area in dirty {
                    let clipped = NSIntersectionRange(mark.range, area)
                    if clipped.length > 0 { layout.addTemporaryAttribute(.backgroundColor, value: mark.color, forCharacterRange: clipped) }
                }
            }
        }
    }

    static func center(_ textView: NSTextView, on range: NSRange) {
        guard let layout = textView.layoutManager, let container = textView.textContainer, let scroll = textView.enclosingScrollView else { return }
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(NSMaxRange(range), textView.codeLength)))
        textView.sizeToFit()
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: 0, dy: textView.textContainerOrigin.y)
        let clip = scroll.contentView
        let top = max(min(rect.midY - clip.bounds.height / 2, textView.frame.height - clip.bounds.height), 0)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
        scroll.reflectScrolledClipView(clip)
    }

    static func configure(_ textView: NSTextView, scroll: NSScrollView) {
        textView.layoutManager?.delegate = lineHeights
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.isEditable = false
        textView.isHorizontallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.hasHorizontalScroller = true
    }

    static func applySettings(_ textView: NSTextView, scroll: NSScrollView) {
        textView.font = Settings.font
        let fill = Settings.editorFill
        let translucent = fill.alphaComponent < 1
        textView.backgroundColor = fill
        textView.drawsBackground = !translucent
        scroll.backgroundColor = fill
        scroll.drawsBackground = true
        textView.insertionPointColor = Settings.foreground
        textView.defaultParagraphStyle = Settings.paragraphStyle
        style(textView)
        let wrap = Settings.wrapLines
        textView.isHorizontallyResizable = !wrap
        textView.textContainer?.widthTracksTextView = wrap
        scroll.hasHorizontalScroller = !wrap
        if wrap {
            textView.autoresizingMask = [.width]
            textView.frame.size.width = scroll.contentView.frame.width
            textView.textContainer?.containerSize = NSSize(width: scroll.contentView.frame.width, height: CGFloat.greatestFiniteMagnitude)
        } else {
            textView.autoresizingMask = []
            textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    static func replace(_ textView: NSTextView, with text: String) {
        guard let storage = textView.textStorage else { return }
        let old = storage.string as NSString, new = text as NSString
        var head = 0
        let limit = min(old.length, new.length)
        while head < limit, old.character(at: head) == new.character(at: head) { head += 1 }
        var tail = 0
        while tail < limit - head, old.character(at: old.length - 1 - tail) == new.character(at: new.length - 1 - tail) { tail += 1 }
        let range = NSRange(location: head, length: old.length - head - tail)
        let inserted = new.substring(with: NSRange(location: head, length: new.length - head - tail))
        let selection = textView.selectedRange()
        let delta = (inserted as NSString).length - range.length
        let shift = { (i: Int) in i >= NSMaxRange(range) ? i + delta : min(i, head + (inserted as NSString).length) }
        storage.beginEditing()
        storage.replaceCharacters(in: range, with: NSAttributedString(string: inserted, attributes: textView.typingAttributes))
        storage.endEditing()
        let start = shift(selection.location), end = shift(NSMaxRange(selection))
        textView.setSelectedRange(NSRange(location: start, length: max(end - start, 0)))
        textView.undoManager?.removeAllActions()
    }

    static func replaceLayoutManager(_ textView: NSTextView, with layout: NSLayoutManager) {
        let rulers = textView.enclosingScrollView?.rulersVisible
        layout.delegate = lineHeights
        layout.allowsNonContiguousLayout = true
        textView.textContainer?.replaceLayoutManager(layout)
        if let rulers { textView.enclosingScrollView?.rulersVisible = rulers }
    }

    static func diskText(_ url: URL) -> String? { TextFile.read(url)?.text }

    static func visibleRange(_ textView: NSTextView) -> NSRange? {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return nil }
        let rect = textView.visibleRect.offsetBy(dx: -textView.textContainerOrigin.x, dy: -textView.textContainerOrigin.y)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: rect, in: container)
        return layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    private static let highlightStates = NSMapTable<NSTextView, HighlightState>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    private static func highlightState(_ textView: NSTextView) -> HighlightState? {
        guard let storage = textView.textStorage else { return nil }
        let state = highlightStates.object(forKey: textView) ?? HighlightState()
        highlightStates.setObject(state, forKey: textView)
        state.watch(storage)
        return state
    }

    static func highlight(_ textView: NSTextView, with highlighter: Highlighter?, file: URL?) {
        guard let layout = textView.layoutManager, let state = highlightState(textView) else { return }
        state.generation += 1
        let length = textView.codeLength
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
        state.reset(length: length)
        guard let highlighter, let file else { return }
        let visible = Highlighter.needsWindow(length) ? visibleRange(textView) : nil
        let spans = highlighter.spans(textView.string, file: file, visible: visible)
        for span in spans {
            layout.addTemporaryAttribute(.foregroundColor, value: span.color, forCharacterRange: span.range)
        }
        state.spans = spans
    }

    static func highlightLater(_ textView: NSTextView, with highlighter: Highlighter?, file: URL?, then done: @escaping () -> Void) {
        guard let highlighter, let file, let state = highlightState(textView) else {
            highlight(textView, with: highlighter, file: file)
            return done()
        }
        state.generation += 1
        let generation = state.generation, edits = state.edits
        let length = textView.codeLength
        let visible = Highlighter.needsWindow(length) ? visibleRange(textView) : nil
        highlighter.spans(textView.string, file: file, visible: visible) { [weak textView] spans in
            guard let textView, state.generation == generation, state.edits == edits,
                  state.storage === textView.textStorage, textView.codeLength == length,
                  let layout = textView.layoutManager else { return }
            state.apply(spans, to: layout, length: length)
            done()
        }
    }

    static func onScroll(_ scroll: NSScrollView, _ observer: Any, _ selector: Selector) {
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(observer, selector: selector, name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    static func style(_ textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: Settings.font, .foregroundColor: Settings.foreground,
                                                    .paragraphStyle: Settings.paragraphStyle]
        storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
        textView.typingAttributes = attrs
    }
}

final class SplitPane: NSView, NSTextViewDelegate {
    var onEmpty: (() -> Void)?
    var onChange: (() -> Void)?
    var onMoveLeft: ((URL) -> Void)?
    var baseDirectory: (() -> URL?)?
    var tabColor: ((URL) -> NSColor?)?
    private let scroll = CodeScrollView.make()
    var textView: NSTextView { scroll.documentView as! NSTextView }
    private var strip: TabStrip!
    private(set) lazy var addons = TextAddons(code: self)
    private var tabs: [URL: TabItemView] = [:]
    private(set) var buffers: [URL: Buffer] = [:]
    private var current: Buffer?
    private var highlighter: Highlighter?
    private var recolorWork: DispatchWorkItem?
    private let barHost = NSView()
    private let bodyHost = NSView()
    private var barHeight: NSLayoutConstraint!
    private var floatConstraints: [NSLayoutConstraint] = []
    private var overlays: [NSView] = []
    private var overlayTrailing: [NSLayoutConstraint] = []
    private var overlayInset: CGFloat = 0
    private var ext: EditorExtension?

    init() {
        super.init(frame: .zero)
        let close = FeedView.barButton(symbol: "xmark", tip: "分割を閉じる", target: nil, action: nil)
        strip = TabStrip(trailing: close)
        close.target = self
        close.action = #selector(closeAll)
        CodeView.configure(textView, scroll: scroll)
        textView.delegate = self
        scroll.clipsToBounds = true
        [barHost, bodyHost].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.clipsToBounds = true
        }
        addSubview(bodyHost)
        addSubview(barHost)
        addSubview(strip)
        barHeight = barHost.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: topAnchor),
            strip.leadingAnchor.constraint(equalTo: leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: trailingAnchor),
            barHost.topAnchor.constraint(equalTo: strip.bottomAnchor),
            barHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            barHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            barHeight,
            bodyHost.topAnchor.constraint(equalTo: barHost.bottomAnchor),
            bodyHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            bodyHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            bodyHost.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        host(scroll, in: bodyHost)
        CodeView.onScroll(scroll, self, #selector(scrolled))
        NotificationCenter.default.addObserver(self, selector: #selector(largeFileAllowed), name: .largeFileAllowed, object: nil)
        applyPlugins()
        applySettings()
    }

    required init?(coder: NSCoder) { fatalError() }

    var urls: [URL] { strip.stack.arrangedSubviews.compactMap { view in tabs.first { $0.value === view }?.key } }

    var dirty: Bool { buffers.values.contains { $0.dirty } }

    func contains(_ url: URL) -> Bool { tabs[url] != nil }

    func colorTabs() { tabs.forEach { $0.value.tint = tabColor?($0.key) } }

    func open(_ buffer: Buffer) {
        storeCurrent()
        let url = buffer.url
        buffers[url] = buffer
        if tabs[url] == nil {
            let tab = TabItemView(title: url.lastPathComponent, closable: true)
            tab.url = url
            tab.toolTip = url.path
            tab.draggable = true
            tab.tint = tabColor?(url)
            tab.onSelect = { [weak self] in
                guard let self, self.current?.url != url, let buffer = self.buffers[url] else { return }
                self.open(buffer)
            }
            tab.onClose = { [weak self] in self?.close(url) }
            tab.contextMenu = { [weak self] in self?.menu(for: url) }
            tabs[url] = tab
            strip.stack.addArrangedSubview(tab)
        }
        tabs.forEach { $0.value.selected = $0.key == url }
        if let tab = tabs[url] { strip.reveal(tab) }
        current = buffer
        syncAddons()
        textView.string = buffer.text
        textView.applyEditorConfig(for: url)
        CodeView.style(textView)
        textView.isEditable = buffer.editable
        highlighter = buffer.editable ? PluginStore.makeHighlighter(for: url) : nil
        recolor()
        addons.each { $0.fileOpened() }
        attachExtension()
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
        window?.makeFirstResponder(textView)
        if LargeFile.isLimited(url) { LargeFile.notify(url, in: window) }
    }

    private func syncAddons() {
        guard let current else { return addons.sync() }
        if LargeFile.isLimited(current.url) { return addons.detachAll() }
        NativePlugins.request(for: current.url)
        addons.sync()
    }

    @objc private func largeFileAllowed(_ notification: Notification) {
        guard let current, current.url.standardizedFileURL == notification.object as? URL else { return }
        storeCurrent()
        syncAddons()
        textView.isEditable = current.editable
        highlighter = current.editable ? PluginStore.makeHighlighter(for: current.url) : nil
        recolor()
        addons.each { $0.fileOpened() }
        attachExtension()
    }

    func select(_ url: URL) {
        if current?.url != url, let buffer = buffers[url] { open(buffer) }
        window?.makeFirstResponder(textView)
    }

    func take(_ url: URL) -> Buffer? {
        guard let buffer = buffers[url] else { return nil }
        storeCurrent()
        remove(url)
        return buffer
    }

    private func menu(for url: URL) -> NSMenu {
        let menu = NSMenu()
        let left = NSMenuItem(title: "左に開く", action: #selector(moveLeftItem(_:)), keyEquivalent: "")
        left.target = self
        left.representedObject = url
        menu.addItem(left)
        if (window?.windowController as? EditorWindowController)?.canAddPane == true {
            let split = NSMenuItem(title: "新しい分割で開く", action: #selector(newSplitItem(_:)), keyEquivalent: "")
            split.target = self
            split.representedObject = url
            menu.addItem(split)
        }
        if let tab = tabs[url], let pin = tab.onPin { menu.addItem(TabItemView.pinItem(tab.pinned, pin)) }
        let close = NSMenuItem(title: "閉じる", action: #selector(closeItem(_:)), keyEquivalent: "")
        close.target = self
        close.representedObject = url
        menu.addItem(close)
        return menu
    }

    @objc private func moveLeftItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        onMoveLeft?(url)
    }

    @objc private func closeItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        close(url)
    }

    private func close(_ url: URL) {
        if current?.url == url { storeCurrent() }
        if let buffer = buffers[url], buffer.dirty, buffer.editable {
            do {
                try buffer.save()
            } catch {
                if let window { NSAlert(error: error).beginSheetModal(for: window) }
                return
            }
        }
        remove(url)
        onChange?()
    }

    private func remove(_ url: URL) {
        guard let tab = tabs[url] else { return }
        let order = strip.stack.arrangedSubviews.filter { $0 is TabItemView }
        let index = order.firstIndex(of: tab) ?? 0
        tab.removeFromSuperview()
        tabs[url] = nil
        buffers[url] = nil
        guard current?.url == url else { return }
        current = nil
        let remaining = strip.stack.arrangedSubviews.filter { $0 is TabItemView }
        if let next = remaining.isEmpty ? nil : tabs.first(where: { $0.value === remaining[min(index, remaining.count - 1)] })?.key,
           let buffer = buffers[next] {
            open(buffer)
        } else {
            detachExtension()
            onEmpty?()
        }
    }

    @objc func closeAll() {
        if let error = saveAll() {
            if let window { NSAlert(error: error).beginSheetModal(for: window) }
            return
        }
        tabs.values.forEach { $0.removeFromSuperview() }
        tabs = [:]
        buffers = [:]
        current = nil
        detachExtension()
        onChange?()
        onEmpty?()
    }

    func remap(_ map: (URL) -> URL?) {
        storeCurrent()
        let order = urls
        let selected = current?.url
        tabs.values.forEach { $0.removeFromSuperview() }
        tabs = [:]
        buffers = [:]
        current = nil
        let reopened = order.compactMap(map)
        reopened.forEach { open(Buffer(url: $0)) }
        if let selected, let target = map(selected), let buffer = buffers[target] { open(buffer) }
        if reopened.isEmpty { onEmpty?() }
    }

    private func storeCurrent() {
        guard let current, current.editable else { return }
        current.text = textView.string
    }

    func reloadExternal(_ changed: (URL) -> Bool) {
        for (url, buffer) in buffers where buffer.editable && !buffer.dirty && changed(url) && buffer.changedOnDisk {
            guard let text = buffer.diskText() else { continue }
            if buffer === current {
                guard text != textView.string, !textView.hasMarkedText() else { continue }
                addons.each { $0.dismiss() }
                CodeView.replace(textView, with: text)
                buffer.text = text
                addons.each { $0.textChanged() }
                recolor()
                ext?.update(text: text)
            } else {
                buffer.text = text
            }
        }
    }

    @discardableResult
    func saveAll() -> Error? {
        storeCurrent()
        for buffer in buffers.values where buffer.dirty && buffer.editable {
            do {
                try buffer.save()
            } catch {
                return error
            }
        }
        return nil
    }

    func applySettings() {
        strip.paint(.midTab)
        CodeView.applySettings(textView, scroll: scroll)
        recolor()
        ext?.applySettings()
        if ext?.floating == true { layoutExtensionBar() }
    }

    func applyPlugins() {
        syncAddons()
        if let current {
            storeCurrent()
            highlighter = current.editable ? PluginStore.makeHighlighter(for: current.url) : nil
            recolor()
            attachExtension()
        }
    }

    private func host(_ view: NSView, in host: NSView) {
        host.subviews.filter { $0 !== view }.forEach { $0.removeFromSuperview() }
        view.isHidden = false
        guard view.superview !== host else { return }
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
    }

    private func attachExtension() {
        detachExtension()
        guard let current else { return }
        guard !LargeFile.isLimited(current.url) else {
            textView.isEditable = false
            return
        }
        let viewer = NativePlugins.viewer(for: current.url)
        textView.isEditable = current.editable && viewer == nil
        ext = viewer ?? (current.editable ? NativePlugins.codePreview(for: current.url, code: scroll) ?? PluginStore.makeExtension(for: current.url, code: scroll) : nil)
        guard let ext else { return detachExtension() }
        host(ext.body, in: bodyHost)
        layoutExtensionBar()
        if let split = ext.body as? NSSplitView {
            NotificationCenter.default.addObserver(self, selector: #selector(codeResized), name: NSSplitView.didResizeSubviewsNotification, object: split)
        }
        codeResized()
        ext.update(text: textView.string)
    }

    private var codeInset: CGFloat {
        guard ext != nil, scroll.isDescendant(of: bodyHost) else { return 0 }
        return max(0, bodyHost.bounds.maxX - scroll.convert(scroll.bounds, to: bodyHost).maxX)
    }

    @objc private func codeResized() {
        let inset = codeInset
        overlayTrailing.forEach { $0.constant = -4 - overlayInset - inset }
        floatConstraints.first { $0.firstItem === ext?.bar && $0.firstAttribute == .trailing }?.constant = -18 - overlayInset - inset
    }

    private func layoutExtensionBar() {
        guard let ext else { return }
        let bar = ext.bar
        NSLayoutConstraint.deactivate(floatConstraints)
        floatConstraints = []
        bar.removeFromSuperview()
        barHost.subviews.forEach { $0.removeFromSuperview() }
        guard ext.floating else {
            host(bar, in: barHost)
            barHeight.constant = 30
            return
        }
        barHeight.constant = 0
        bar.translatesAutoresizingMaskIntoConstraints = false
        bodyHost.addSubview(bar)
        let corner = ext.corner
        let ruler = scroll.rulersVisible ? scroll.verticalRulerView?.ruleThickness ?? 0 : 0
        floatConstraints = [
            bar.heightAnchor.constraint(equalToConstant: 28),
            corner.right ? bar.trailingAnchor.constraint(equalTo: bodyHost.trailingAnchor, constant: -18 - overlayInset - codeInset)
                : bar.leadingAnchor.constraint(equalTo: bodyHost.leadingAnchor, constant: 18 + ruler),
        ]
        if corner.top {
            let top = bar.topAnchor.constraint(equalTo: bodyHost.topAnchor, constant: 14)
            top.priority = .defaultHigh
            floatConstraints.append(top)
            if corner.right {
                floatConstraints += overlays.filter { $0.superview != nil }.map { bar.topAnchor.constraint(greaterThanOrEqualTo: $0.bottomAnchor, constant: 8) }
            }
        } else {
            floatConstraints.append(bar.bottomAnchor.constraint(equalTo: bodyHost.bottomAnchor, constant: -14))
        }
        NSLayoutConstraint.activate(floatConstraints)
    }

    private func detachExtension() {
        NSLayoutConstraint.deactivate(floatConstraints)
        floatConstraints = []
        ext?.bar.removeFromSuperview()
        ext = nil
        NotificationCenter.default.removeObserver(self, name: NSSplitView.didResizeSubviewsNotification, object: nil)
        barHost.subviews.forEach { $0.removeFromSuperview() }
        barHeight.constant = 0
        host(scroll, in: bodyHost)
        codeResized()
    }

    private func recolor() {
        recolorWork?.cancel()
        recolorWork = nil
        guard let layout = textView.layoutManager else { return }
        CodeView.highlight(textView, with: highlighter, file: current?.url)
        addons.decorate(layout)
    }

    private func recolorLater() {
        recolorWork = nil
        CodeView.highlightLater(textView, with: highlighter, file: current?.url) { [weak self] in
            guard let self, let layout = self.textView.layoutManager else { return }
            self.addons.decorate(layout)
        }
    }

    private func scheduleRecolor() {
        recolorWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.recolorLater() }
        recolorWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    @objc private func scrolled() {
        guard highlighter != nil, Highlighter.needsWindow(textView.codeLength) else { return }
        scheduleRecolor()
    }

    func detachAddons() { addons.detachAll() }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
        guard let text else { return true }
        return addons.shouldChange(range, text: text)
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool { addons.doCommand(selector) }

    func textViewDidChangeSelection(_ notification: Notification) { addons.each { $0.selectionChanged() } }

    func textDidChange(_ notification: Notification) {
        addons.each { $0.textChanged() }
        if highlighter != nil { scheduleRecolor() }
        guard let current, current.editable else { return }
        if let ext, (ext as? ScriptExtension)?.needsText != false { ext.update(text: textView.string) }
        if Settings.autosaveImmediate {
            current.scheduleSave(prepare: { [weak self, weak current] in
                if let self, let current, self.current === current { self.storeCurrent() }
            }) { [weak self] in self?.onChange?() }
        } else {
            current.dirty = true
        }
        onChange?()
    }
}

extension SplitPane: TabClosing {
    func closeTabs(keeping kept: Set<URL>) {
        guard !kept.isEmpty else { return closeAll() }
        storeCurrent()
        let closing = urls.filter { !kept.contains($0) }
        for url in closing {
            guard let buffer = buffers[url], buffer.dirty, buffer.editable else { continue }
            do {
                try buffer.save()
            } catch {
                if let window { NSAlert(error: error).beginSheetModal(for: window) }
                return
            }
        }
        closing.forEach(remove)
        onChange?()
    }
}

extension SplitPane: CodeEditing {
    var scrollView: NSScrollView { scroll }
    var fileURL: URL? { current?.editable == true ? current?.url : nil }
    var tabStrip: TabStrip? { strip }
    var projectDirectory: URL? { baseDirectory?() }

    var openTexts: [(url: URL, text: String)] {
        storeCurrent()
        return buffers.values.filter { $0.editable }.map { ($0.url, $0.text) }
    }

    func closeAllTabs() { closeAll() }
}

extension SplitPane: OverlayHosting {
    func addOverlay(_ view: NSView) {
        guard !overlays.contains(view) else { return }
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        overlays.append(view)
        let trailing = view.trailingAnchor.constraint(equalTo: bodyHost.trailingAnchor, constant: -4 - overlayInset - codeInset)
        overlayTrailing.append(trailing)
        NSLayoutConstraint.activate([view.topAnchor.constraint(equalTo: bodyHost.topAnchor, constant: 4), trailing])
        if ext?.floating == true { layoutExtensionBar() }
    }

    func removeOverlay(_ view: NSView) {
        guard let index = overlays.firstIndex(of: view) else { return }
        overlays.remove(at: index)
        overlayTrailing.remove(at: index)
        view.removeFromSuperview()
        if ext?.floating == true { layoutExtensionBar() }
    }

    func setOverlayInset(_ inset: CGFloat) {
        overlayInset = inset
        overlayTrailing.forEach { $0.constant = -4 - inset - codeInset }
        if ext?.floating == true { layoutExtensionBar() }
    }
}
