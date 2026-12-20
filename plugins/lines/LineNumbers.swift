import AppKit
@testable import FlareStackIDE

final class LineNumberRuler: NSRulerView {
    static let pluginID = "lines"
    private weak var textView: NSTextView?
    private var bookmarks: Set<Int> = []
    private var breakpoints: Set<Int> = []
    private var breakpointKinds: [Int: String] = [:]
    private var debugLine: Int?
    private var foldActive = false
    private var foldOpen: Set<Int> = []
    private var foldClosed: Set<Int> = []
    private var drawn: [(line: Int, top: CGFloat)] = []
    var keepVisible = true

    private static let bookmarksChanged = PluginEvent.bookmarks
    private static let bookmarksRequest = PluginEvent.bookmarksRequest
    private static let foldMarks = PluginEvent.foldMarks
    private static let foldMarksRequest = PluginEvent.foldMarksRequest
    private static let rulerClicked = PluginEvent.rulerClicked
    private static let breakpointsChanged = PluginEvent.breakpoints
    private static let breakpointsRequest = PluginEvent.breakpointsRequest
    private static let debugLineChanged = PluginEvent.debugLine

    private var trailing: CGFloat { foldActive ? 18 : 8 }

    init(textView: NSTextView, scroll: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scroll, orientation: .verticalRuler)
        clientView = textView
        clipsToBounds = true
        ruleThickness = 40
        NotificationCenter.default.addObserver(self, selector: #selector(textChanged), name: NSText.didChangeNotification, object: textView)
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: .settingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(bookmarksUpdated(_:)), name: Self.bookmarksChanged, object: textView)
        NotificationCenter.default.addObserver(self, selector: #selector(foldsUpdated(_:)), name: Self.foldMarks, object: textView)
        NotificationCenter.default.addObserver(self, selector: #selector(breakpointsUpdated(_:)), name: Self.breakpointsChanged, object: textView)
        NotificationCenter.default.addObserver(self, selector: #selector(debugLineUpdated(_:)), name: Self.debugLineChanged, object: textView)
        NotificationCenter.default.post(name: Self.bookmarksRequest, object: textView)
        NotificationCenter.default.post(name: Self.breakpointsRequest, object: textView)
        NotificationCenter.default.post(name: Self.foldMarksRequest, object: textView)
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func bookmarksUpdated(_ note: Notification) {
        bookmarks = note.userInfo?["lines"] as? Set<Int> ?? []
        needsDisplay = true
    }

    @objc private func breakpointsUpdated(_ note: Notification) {
        breakpoints = note.userInfo?["lines"] as? Set<Int> ?? []
        breakpointKinds = note.userInfo?["kinds"] as? [Int: String] ?? [:]
        needsDisplay = true
    }

    @objc private func debugLineUpdated(_ note: Notification) {
        debugLine = note.userInfo?["line"] as? Int
        needsDisplay = true
    }

    @objc private func foldsUpdated(_ note: Notification) {
        foldActive = note.userInfo != nil
        foldOpen = note.userInfo?["open"] as? Set<Int> ?? []
        foldClosed = note.userInfo?["closed"] as? Set<Int> ?? []
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let line = drawn.last(where: { $0.top <= point.y })?.line else { return }
        let zone = foldActive && point.x >= ruleThickness - trailing ? "fold" : "line"
        NotificationCenter.default.post(name: Self.rulerClicked, object: textView,
                                        userInfo: ["line": line, "zone": zone, "option": event.modifierFlags.contains(.option)])
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let row = drawn.last(where: { $0.top <= point.y }) else { return super.rightMouseDown(with: event) }
        let rect = NSRect(x: 0, y: row.top, width: ruleThickness, height: Settings.lineHeight)
        NotificationCenter.default.post(name: Self.rulerClicked, object: textView,
                                        userInfo: ["line": row.line, "zone": "menu", "option": false, "view": self, "rect": NSValue(rect: rect)])
    }

    private func drawBookmark(top: CGFloat) {
        NSColor.systemBlue.setFill()
        NSBezierPath(ovalIn: NSRect(x: 3, y: top + (Settings.lineHeight - 6) / 2, width: 6, height: 6)).fill()
    }

    private func drawBreakpoint(top: CGFloat, line: Int) {
        let height = Settings.lineHeight
        if debugLine == line {
            NSColor.systemYellow.withAlphaComponent(0.35).setFill()
            NSRect(x: 0, y: top, width: ruleThickness, height: height).fill()
        }
        guard breakpoints.contains(line) else { return }
        let box = NSRect(x: 2, y: top + (height - 9) / 2, width: 9, height: 9)
        NSColor.systemRed.setFill()
        switch breakpointKinds[line] {
        case "log":
            let diamond = NSBezierPath()
            diamond.move(to: NSPoint(x: box.midX, y: box.minY - 0.5))
            diamond.line(to: NSPoint(x: box.maxX + 0.5, y: box.midY))
            diamond.line(to: NSPoint(x: box.midX, y: box.maxY + 0.5))
            diamond.line(to: NSPoint(x: box.minX - 0.5, y: box.midY))
            diamond.close()
            diamond.fill()
        case "condition":
            NSBezierPath(ovalIn: box).fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: box.insetBy(dx: 3, dy: 3)).fill()
        default:
            NSBezierPath(ovalIn: box).fill()
        }
    }

    private func drawFoldMark(top: CGFloat, closed: Bool) {
        let center = NSPoint(x: ruleThickness - 10, y: top + Settings.lineHeight / 2)
        let path = NSBezierPath()
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        if closed {
            path.move(to: NSPoint(x: center.x - 2, y: center.y - 4))
            path.line(to: NSPoint(x: center.x + 2, y: center.y))
            path.line(to: NSPoint(x: center.x - 2, y: center.y + 4))
        } else {
            path.move(to: NSPoint(x: center.x - 4, y: center.y - 2))
            path.line(to: NSPoint(x: center.x, y: center.y + 2))
            path.line(to: NSPoint(x: center.x + 4, y: center.y - 2))
        }
        Self.textColor.withAlphaComponent(closed ? 1 : 0.55).setStroke()
        path.stroke()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard superview == nil, keepVisible else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.keepVisible, let scroll = self.scrollView, scroll.verticalRulerView === self, !scroll.rulersVisible else { return }
            scroll.rulersVisible = true
            scroll.tile()
        }
    }

    static var textColor: NSColor { PluginStore.color(pluginID, "textColor") ?? Settings.foreground.withAlphaComponent(0.5) }

    static var backgroundColor: NSColor {
        let custom = PluginStore.color(pluginID, "background")
        guard PluginStore.setting(pluginID, "backgroundTransparent") == "true" else { return custom ?? Settings.background }
        let percent = PluginStore.setting(pluginID, "backgroundTransparency").flatMap(Double.init) ?? 50
        let base = custom ?? Settings.surfaceColor(.editor) ?? .textBackgroundColor
        return base.withAlphaComponent(1 - CGFloat(min(max(percent, 0), 100)) / 100)
    }

    static var numberFont: NSFont { .monospacedDigitSystemFont(ofSize: max(Settings.fontSize - 2, 9), weight: .regular) }

    static var attributes: [NSAttributedString.Key: Any] { [.font: numberFont, .foregroundColor: textColor] }

    static func width(lines: Int) -> CGFloat {
        if let fixed = PluginStore.setting(pluginID, "width").flatMap(Double.init) { return CGFloat(fixed) }
        let digits = max(String(lines).count, 4)
        return ceil(("8" as NSString).size(withAttributes: attributes).width * CGFloat(digits)) + 16
    }

    static func drawSeparator(in rect: NSRect) {
        Settings.foreground.withAlphaComponent(0.12).setFill()
        NSRect(x: rect.maxX - 1, y: rect.minY, width: 1, height: rect.height).fill()
    }

    @objc func textChanged() { needsDisplay = true }

    @objc private func redraw() { needsDisplay = true }

    private func lineStarts() -> [Int] { textView.map(LineIndex.starts(of:)) ?? [0] }

    override var isOpaque: Bool { Self.backgroundColor.alphaComponent >= 1 }

    override func draw(_ dirtyRect: NSRect) {
        Self.backgroundColor.setFill()
        bounds.fill(using: .copy)
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        Self.backgroundColor.setFill()
        bounds.fill(using: .copy)
        Self.drawSeparator(in: bounds)

        let starts = lineStarts()
        let attrs = Self.attributes
        let width = Self.width(lines: starts.count) + trailing - 8
        if abs(ruleThickness - width) > 0.5 {
            ruleThickness = width
            return
        }

        let visible = textView.visibleRect
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let length = textView.codeLength
        let offset = convert(NSPoint.zero, from: textView).y + textView.textContainerOrigin.y
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= chars.location { lo = mid } else { hi = mid - 1 }
        }
        let lineHeight = Settings.lineHeight
        var line = lo
        drawn = []
        while line < starts.count, starts[line] <= NSMaxRange(chars) {
            let start = starts[line]
            let fragment: NSRect
            if start < length {
                let glyph = layout.glyphIndexForCharacter(at: start)
                if layout.propertyForGlyph(at: glyph) == .null {
                    line += 1
                    continue
                }
                fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            } else if layout.extraLineFragmentTextContainer != nil {
                fragment = layout.extraLineFragmentRect
            } else {
                break
            }
            let label = "\(line + 1)" as NSString
            let size = label.size(withAttributes: attrs)
            let top = offset + fragment.minY
            let y = top + (lineHeight - size.height) / 2
            label.draw(at: NSPoint(x: ruleThickness - size.width - trailing, y: y), withAttributes: attrs)
            drawn.append((line + 1, top))
            drawBreakpoint(top: top, line: line + 1)
            if bookmarks.contains(line + 1) { drawBookmark(top: top) }
            if foldClosed.contains(line + 1) { drawFoldMark(top: top, closed: true) }
            else if foldOpen.contains(line + 1) { drawFoldMark(top: top, closed: false) }
            line += 1
        }
    }
}

extension NSScrollView {
    func setLineNumbers(_ on: Bool, textView: NSTextView) {
        if on {
            if (verticalRulerView as? LineNumberRuler)?.clientView !== textView {
                verticalRulerView = LineNumberRuler(textView: textView, scroll: self)
            }
            (verticalRulerView as? LineNumberRuler)?.keepVisible = true
            textView.clipsToBounds = true
            clipsToBounds = true
            hasVerticalRuler = true
            rulersVisible = true
            tile()
            verticalRulerView?.needsDisplay = true
        } else {
            (verticalRulerView as? LineNumberRuler)?.keepVisible = false
            rulersVisible = false
            hasVerticalRuler = false
        }
    }
}

final class LinesPreview: NSView {
    private let sample = ["import AppKit", "", "func greet(_ name: String) {", "    print(\"Hello, \\(name)\")", "}"]

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 110))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 320).isActive = true
        heightAnchor.constraint(equalToConstant: 110).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.masksToBounds = true
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: .settingsChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    @objc private func redraw() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        Settings.background.setFill()
        bounds.fill()
        let width = min(LineNumberRuler.width(lines: sample.count), bounds.width)
        let ruler = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        LineNumberRuler.backgroundColor.setFill()
        ruler.fill()
        LineNumberRuler.drawSeparator(in: ruler)
        let numbers = LineNumberRuler.attributes
        let code: [NSAttributedString.Key: Any] = [.font: Settings.font, .foregroundColor: Settings.foreground]
        let height = max(Settings.lineHeight, 14)
        for (i, text) in sample.enumerated() {
            let y = 8 + CGFloat(i) * (height + Settings.lineSpacing)
            let label = "\(i + 1)" as NSString
            let size = label.size(withAttributes: numbers)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: ruler).addClip()
            label.draw(at: NSPoint(x: width - size.width - 8, y: y + (height - size.height) / 2), withAttributes: numbers)
            NSGraphicsContext.restoreGraphicsState()
            let line = text as NSString
            line.draw(at: NSPoint(x: width + 8, y: y + (height - line.size(withAttributes: code).height) / 2), withAttributes: code)
        }
    }
}
