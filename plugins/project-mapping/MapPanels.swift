import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

enum MapText {
    static func number(_ value: Int) -> String { NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal) }

    static func rounded(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    }

    static func label(_ text: String, _ size: CGFloat = 11, _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        return label
    }
}

final class MapShape: NSView {
    private let paint: (MapShape, CGRect) -> Void
    private let size: NSSize

    init(width: CGFloat = NSView.noIntrinsicMetric, height: CGFloat = NSView.noIntrinsicMetric, _ paint: @escaping (MapShape, CGRect) -> Void) {
        self.paint = paint
        size = NSSize(width: width, height: height)
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .vertical)
        if width >= 0 { setContentHuggingPriority(.required, for: .horizontal); setContentCompressionResistancePriority(.required, for: .horizontal) }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { size }
    override func draw(_ dirtyRect: NSRect) { paint(self, bounds) }

    static func dot(_ color: NSColor) -> MapShape {
        MapShape(width: 8, height: 8) { _, rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
        }
    }

    static func bar(_ parts: [(Double, NSColor)], height: CGFloat = 7) -> MapShape {
        MapShape(height: height) { view, rect in
            ButtonHover.tint(for: view).withAlphaComponent(0.09).setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            var x = rect.minX
            for (share, color) in parts where share > 0 {
                let width = min(max(CGFloat(share) * rect.width, 3), rect.maxX - x)
                guard width > 0 else { break }
                color.setFill()
                NSBezierPath(roundedRect: CGRect(x: x, y: rect.minY, width: max(width - 1.5, 1.5), height: rect.height), xRadius: 2.5, yRadius: 2.5).fill()
                x += width
            }
        }
    }
}

final class MapRow: NSView {
    private let run: () -> Void
    private let share: Double
    private let color: NSColor
    private var hot = false { didSet { needsDisplay = true } }
    var on = false { didSet { needsDisplay = true } }

    init(_ title: String, detail: String = "", trailing: String = "", color: NSColor, share: Double = 0, tip: String = "", _ run: @escaping () -> Void) {
        self.run = run
        self.share = share
        self.color = color
        super.init(frame: .zero)
        let name = MapText.label(title, 11.5), place = MapText.label(detail, 10, .regular, .tertiaryLabelColor), value = MapText.label(trailing, 10.5, .medium, .secondaryLabelColor)
        name.setContentCompressionResistancePriority(.init(300), for: .horizontal)
        place.lineBreakMode = .byTruncatingHead
        value.font = MapText.rounded(10.5, .medium)
        value.setContentCompressionResistancePriority(.init(700), for: .horizontal)
        value.setContentHuggingPriority(.init(700), for: .horizontal)
        name.setContentHuggingPriority(.init(600), for: .horizontal)
        place.setContentHuggingPriority(.init(100), for: .horizontal)
        let line = NSStackView(views: [MapShape.dot(color), name, place, value])
        line.spacing = 7
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24), line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        if !tip.isEmpty { toolTip = tip }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel([title, detail, trailing].filter { !$0.isEmpty }.joined(separator: " "))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 6, yRadius: 6)
        if on || hot {
            (on ? color.withAlphaComponent(0.2) : ButtonHover.tint(for: self).withAlphaComponent(0.07)).setFill()
            path.fill()
        }
        guard share > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        color.withAlphaComponent(0.13).setFill()
        CGRect(x: 0, y: 1, width: bounds.width * CGFloat(min(share, 1)), height: bounds.height - 2).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseEntered(with event: NSEvent) { hot = true }
    override func mouseExited(with event: NSEvent) { hot = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { run() } }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func accessibilityPerformPress() -> Bool { run(); return true }
}

final class MapColumn: NSView {
    private final class Stack: NSStackView { override var isFlipped: Bool { true } }
    private let stack = Stack()
    private let scroll = NSScrollView()
    private let line: NSView
    private var subject: String?

    init(width: CGFloat, lineOnRight: Bool) {
        line = MapShape(width: 1) { view, rect in
            ButtonHover.tint(for: view).withAlphaComponent(0.1).setFill()
            rect.fill()
        }
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 16, right: 12)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = stack
        for view in [scroll, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor), scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            line.topAnchor.constraint(equalTo: topAnchor), line.bottomAnchor.constraint(equalTo: bottomAnchor), line.widthAnchor.constraint(equalToConstant: 1),
            lineOnRight ? line.trailingAnchor.constraint(equalTo: trailingAnchor) : line.leadingAnchor.constraint(equalTo: leadingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    var rows: [MapRow] { stack.arrangedSubviews.compactMap { $0 as? MapRow } }

    func show(_ subject: String, _ views: [NSView]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for view in views {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        }
        if self.subject != subject { scroll.contentView.scroll(to: .zero) }
        self.subject = subject
    }

    func gap(after view: NSView, _ space: CGFloat) { stack.setCustomSpacing(space, after: view) }
}

final class MapTiles: NSView {
    init(_ items: [(String, String, NSColor)]) {
        super.init(frame: .zero)
        let cells = items.map { value, title, color -> NSView in
            let number = MapText.label(value, 18, .semibold, color), name = MapText.label(title, 10, .regular, .secondaryLabelColor)
            number.font = MapText.rounded(18, .semibold)
            let stack = NSStackView(views: [number, name])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 0
            stack.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 6)
            let back = MapShape { view, rect in
                ButtonHover.tint(for: view).withAlphaComponent(0.05).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
            }
            stack.translatesAutoresizingMaskIntoConstraints = false
            back.addSubview(stack)
            NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: back.topAnchor), stack.bottomAnchor.constraint(equalTo: back.bottomAnchor), stack.leadingAnchor.constraint(equalTo: back.leadingAnchor), stack.trailingAnchor.constraint(equalTo: back.trailingAnchor)])
            return back
        }
        let across = items.count == 4 ? 2 : items.count
        let rows = stride(from: 0, to: cells.count, by: max(across, 1)).map { start -> NSStackView in
            let row = NSStackView(views: Array(cells[start..<min(start + across, cells.count)]))
            row.distribution = .fillEqually
            row.spacing = 6
            return row
        }
        let grid = NSStackView(views: rows)
        grid.orientation = .vertical
        grid.spacing = 6
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([grid.topAnchor.constraint(equalTo: topAnchor), grid.bottomAnchor.constraint(equalTo: bottomAnchor), grid.leadingAnchor.constraint(equalTo: leadingAnchor), grid.trailingAnchor.constraint(equalTo: trailingAnchor)]
            + rows.map { $0.widthAnchor.constraint(equalTo: grid.widthAnchor) })
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class MapPlate: NSView {
    init(_ content: NSView, inset: CGFloat = 4) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo: topAnchor, constant: inset), content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
                                     content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset + 2), content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset - 2)])
        shadow = NSShadow()
        shadow?.shadowBlurRadius = 8
        shadow?.shadowColor = .black.withAlphaComponent(0.18)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        (Settings.surfaceColor(.feed) ?? .textBackgroundColor).withAlphaComponent(0.94).setFill()
        path.fill()
        ButtonHover.tint(for: self).withAlphaComponent(0.14).setStroke()
        path.stroke()
    }
}

final class MapHeader: NSView {
    private let run: (() -> Void)?

    init(_ title: String, count: Int? = nil, open: Bool = true, _ run: (() -> Void)? = nil) {
        self.run = run
        super.init(frame: .zero)
        let name = MapText.label(title, 11, .semibold, .secondaryLabelColor)
        var views: [NSView] = [name]
        if let count {
            let value = MapText.label(MapText.number(count), 10.5, .medium, .tertiaryLabelColor)
            value.font = MapText.rounded(10.5, .medium)
            views.append(value)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        views.append(spacer)
        if run != nil {
            let mark = NSImageView(image: NSImage(systemSymbolName: open ? "chevron.down" : "chevron.right", accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))!)
            mark.contentTintColor = .tertiaryLabelColor
            views.append(mark)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(title)
        }
        let line = NSStackView(views: views)
        line.spacing = 6
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: 34), line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5), line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)])
    }

    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) { if run == nil { super.mouseDown(with: event) } }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { run?() } }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func accessibilityPerformPress() -> Bool { run?(); return run != nil }
}
