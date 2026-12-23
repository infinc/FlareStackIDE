import AppKit
import QuartzCore

private final class DragOverlay: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class DragLift {
    enum Axis { case horizontal, vertical, free }

    private let axis: Axis
    private let overlay = DragOverlay()
    private let lifted = CALayer()
    private let start: NSPoint
    private let origin: CGPoint
    private var last: NSPoint

    init?(view: NSView, rect: NSRect? = nil, event: NSEvent, axis: Axis, background: NSColor? = nil) {
        let rect = rect ?? view.bounds
        guard let content = view.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        view.cacheDisplay(in: rect, to: rep)
        let image = NSImage(size: rect.size)
        image.addRepresentation(rep)
        self.axis = axis
        overlay.frame = content.bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.wantsLayer = true
        content.addSubview(overlay, positioned: .above, relativeTo: nil)
        lifted.frame = view.convert(rect, to: overlay)
        lifted.contents = image
        lifted.contentsScale = view.window?.backingScaleFactor ?? 2
        lifted.backgroundColor = background?.cgColor
        lifted.cornerRadius = 5
        lifted.shadowColor = NSColor.black.cgColor
        lifted.shadowRadius = 10
        lifted.shadowOffset = CGSize(width: 0, height: -6)
        lifted.shadowOpacity = 0
        overlay.layer?.addSublayer(lifted)
        origin = lifted.position
        start = overlay.convert(event.locationInWindow, from: nil)
        last = start
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.16)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        lifted.transform = Self.lift(tiltX: 0, tiltY: 0)
        lifted.shadowOpacity = 0.35
        CATransaction.commit()
    }

    private static func lift(tiltX: CGFloat, tiltY: CGFloat) -> CATransform3D {
        var t = CATransform3DIdentity
        t.m34 = -1 / 400
        t = CATransform3DTranslate(t, 0, 0, 30)
        t = CATransform3DScale(t, 1.08, 1.08, 1)
        t = CATransform3DRotate(t, tiltX, 0, 1, 0)
        return CATransform3DRotate(t, tiltY, 1, 0, 0)
    }

    func move(_ event: NSEvent) {
        let p = overlay.convert(event.locationInWindow, from: nil)
        let dx = axis == .vertical ? 0 : p.x - last.x
        let dy = axis == .horizontal ? 0 : p.y - last.y
        last = p
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lifted.position = CGPoint(x: origin.x + (axis == .vertical ? 0 : p.x - start.x),
                                  y: origin.y + (axis == .horizontal ? 0 : p.y - start.y))
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        lifted.transform = Self.lift(tiltX: max(-0.4, min(0.4, dx * 0.04)), tiltY: max(-0.4, min(0.4, dy * -0.04)))
        CATransaction.commit()
    }

    func cancel() { overlay.removeFromSuperview() }

    func land(on view: NSView, rect: NSRect? = nil, absorb: Bool = false, done: @escaping () -> Void) {
        let frame = view.convert(rect ?? view.bounds, to: overlay)
        let target = CGPoint(x: frame.midX, y: frame.midY)
        let spring = CASpringAnimation(keyPath: "position")
        spring.fromValue = NSValue(point: lifted.presentation()?.position ?? lifted.position)
        spring.toValue = NSValue(point: target)
        spring.damping = 18
        spring.stiffness = 260
        spring.duration = spring.settlingDuration
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.22)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1))
        CATransaction.setCompletionBlock { [overlay] in
            overlay.removeFromSuperview()
            done()
        }
        if !absorb { lifted.add(spring, forKey: "drop") }
        lifted.position = target
        lifted.transform = absorb ? CATransform3DMakeScale(0.6, 0.6, 1) : CATransform3DIdentity
        if absorb { lifted.opacity = 0 }
        lifted.shadowOpacity = 0
        CATransaction.commit()
    }
}

final class DragReorder {
    private let view: NSView
    private var stack: NSStackView
    private let peers: [NSStackView]
    private let zone: ((NSStackView) -> NSRect)?
    private let movable: (NSView) -> Bool
    private let lift: DragLift
    var onTransfer: ((NSStackView) -> Void)?
    private(set) var moved = false

    init?(view: NSView, event: NSEvent, peers: [NSStackView] = [], zone: ((NSStackView) -> NSRect)? = nil, movable: @escaping (NSView) -> Bool = { _ in true }) {
        guard let stack = view.superview as? NSStackView else { return nil }
        guard let lift = DragLift(view: view, event: event, axis: zone != nil ? .free : stack.orientation == .vertical ? .vertical : .horizontal) else { return nil }
        self.view = view
        self.stack = stack
        self.peers = peers
        self.zone = zone
        self.movable = movable
        self.lift = lift
        ([stack] + peers).forEach { $0.wantsLayer = true }
        view.alphaValue = 0
    }

    private func axis(_ p: NSPoint) -> CGFloat { stack.orientation == .vertical ? p.y : p.x }

    func drag(_ event: NSEvent) {
        moved = true
        lift.move(event)
        transfer(to: event.locationInWindow)
        reorder(at: stack.convert(event.locationInWindow, from: nil))
    }

    private func distance(_ other: NSStackView, _ point: NSPoint) -> CGFloat {
        let frame = zone?(other) ?? other.convert(other.bounds, to: nil)
        return hypot(max(frame.minX - point.x, point.x - frame.maxX, 0), max(frame.minY - point.y, point.y - frame.maxY, 0))
    }

    private func transfer(to point: NSPoint) {
        guard let target = peers.min(by: { distance($0, point) < distance($1, point) }), target !== stack,
              distance(target, point) < distance(stack, point) else { return }
        stack.removeArrangedSubview(view)
        view.removeFromSuperview()
        let vertical = target.orientation == .vertical
        let index = target.arrangedSubviews.firstIndex { other in
            guard !other.isHidden else { return false }
            let frame = other.convert(other.bounds, to: nil)
            return vertical ? frame.midY < point.y : frame.midX > point.x
        } ?? target.arrangedSubviews.count
        target.insertArrangedSubview(view, at: index)
        onTransfer?(target)
        stack.layoutSubtreeIfNeeded()
        stack = target
        view.window?.contentView?.layoutSubtreeIfNeeded()
    }

    func cancel() {
        lift.cancel()
        view.alphaValue = 1
    }

    private func reorder(at point: NSPoint) {
        let items = stack.arrangedSubviews.filter { !$0.isHidden && movable($0) }
        guard let mine = items.firstIndex(of: view) else { return }
        let here = axis(NSPoint(x: view.frame.midX, y: view.frame.midY))
        for neighbor in [mine - 1, mine + 1] where items.indices.contains(neighbor) {
            let other = items[neighbor]
            let there = axis(NSPoint(x: other.frame.midX, y: other.frame.midY))
            guard (axis(point) - there) * (there - here) > 0 else { continue }
            guard let index = stack.arrangedSubviews.firstIndex(of: other) else { return }
            stack.removeArrangedSubview(view)
            stack.insertArrangedSubview(view, at: index)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.allowsImplicitAnimation = true
                stack.layoutSubtreeIfNeeded()
            }
            return
        }
    }

    func end(_ done: (() -> Void)? = nil) {
        stack.layoutSubtreeIfNeeded()
        lift.land(on: view) { [view] in
            view.alphaValue = 1
            done?()
        }
    }
}

private final class DropCue: NSView {
    private let label = NSTextField(labelWithString: "")

    init(_ text: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
        label.stringValue = text
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .controlAccentColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class TabItemView: NSView, NSTextFieldDelegate {
    static var droppedOutside: ((TabItemView, NSPoint) -> Void)?

    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var onRename: ((String) -> Void)?
    var onMove: (() -> Void)?
    var draggable = false
    var contextMenu: (() -> NSMenu?)?
    var url: URL?
    var onPin: (() -> Void)?
    var pinned = false {
        didSet {
            pin.isHidden = !pinned
            labelLeading.constant = pinned ? 22 : 10
        }
    }
    private var dragStart: NSEvent?
    private var cue: DropCue?
    private var reorder: DragReorder?
    private var oldTitle = ""
    private var pressTimer: Timer?
    private var pressed = false
    private let pin = NSImageView()
    private var labelLeading: NSLayoutConstraint!
    var selected = false { didSet { updateColor() } }
    var tint: NSColor? { didSet { updateColor() } }
    var plain = false { didSet { needsDisplay = true } }
    var title: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            label.toolTip = newValue
        }
    }
    private let label = NSTextField(labelWithString: "")

    init(title: String, closable: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = title
        label.toolTip = title
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "固定")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .semibold))
        pin.contentTintColor = .secondaryLabelColor
        pin.isHidden = true
        pin.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pin)
        updateColor()
        labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        var constraints = [
            labelLeading!,
            pin.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            pin.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
            {
                let height = heightAnchor.constraint(equalToConstant: 24)
                height.priority = .defaultHigh
                return height
            }(),
        ]
        if closable {
            let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "閉じる")!
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))!,
                                 target: self, action: #selector(closeClicked))
            close.isBordered = false
            close.toolTip = "タブを閉じる"
            close.translatesAutoresizingMaskIntoConstraints = false
            addSubview(close)
            constraints += [
                close.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
                close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                close.centerYAnchor.constraint(equalTo: centerYAnchor),
                close.widthAnchor.constraint(equalToConstant: 16),
                close.heightAnchor.constraint(equalToConstant: 16),
            ]
        } else {
            constraints.append(label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10))
        }
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, onRename != nil {
            beginRename()
            return
        }
        dragStart = event
        pressed = false
        pressTimer?.invalidate()
        if onPin != nil {
            pressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
                guard let self, self.reorder == nil else { return }
                self.pressed = true
                self.onPin?()
            }
        }
        onSelect?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard draggable, !pressed, let start = dragStart else { return }
        if reorder == nil {
            guard abs(event.locationInWindow.x - start.locationInWindow.x) > 4 else { return }
            pressTimer?.invalidate()
            reorder = DragReorder(view: self, event: start, movable: { $0 is TabItemView })
        }
        reorder?.drag(event)
        updateCue(event)
    }

    private func updateCue(_ event: NSEvent) {
        guard let content = window?.contentView else { return }
        let frame = convert(bounds, to: nil)
        let split = event.locationInWindow.y < frame.minY - 80 && content.bounds.contains(content.convert(event.locationInWindow, from: nil))
        guard split else { return hideCue() }
        let area = content.convert(NSRect(x: 0, y: 0, width: content.bounds.width, height: max(frame.minY - 80, 0)), from: nil).insetBy(dx: 8, dy: 8)
        if cue == nil {
            let view = DropCue("ここで離すと分割で開く")
            content.addSubview(view, positioned: .above, relativeTo: nil)
            cue = view
        }
        cue?.frame = area
    }

    private func hideCue() {
        cue?.removeFromSuperview()
        cue = nil
    }

    override func mouseUp(with event: NSEvent) {
        pressTimer?.invalidate()
        pressTimer = nil
        pressed = false
        if let reorder {
            let point = event.locationInWindow
            let frame = convert(bounds, to: nil)
            let outside = point.y < frame.minY - 80 || window.map { !$0.contentLayoutRect.contains(point) } == true
            hideCue()
            reorder.end()
            onMove?()
            if outside, let window { TabItemView.droppedOutside?(self, window.convertPoint(toScreen: point)) }
        }
        reorder = nil
        dragStart = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() }

    private func beginRename() {
        oldTitle = label.stringValue
        label.isEditable = true
        label.isSelectable = true
        label.isBezeled = false
        label.drawsBackground = true
        label.backgroundColor = .textBackgroundColor
        label.delegate = self
        window?.makeFirstResponder(label)
        label.currentEditor()?.selectAll(nil)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        label.isEditable = false
        label.isSelectable = false
        label.drawsBackground = false
        let name = label.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            label.stringValue = oldTitle
        } else {
            onRename?(name)
        }
    }

    private func updateColor() {
        label.textColor = tint ?? (selected ? .labelColor : .secondaryLabelColor)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !plain else { return }
        let color = selected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25)
                             : NSColor.quaternaryLabelColor.withAlphaComponent(0.4)
        color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
    }

    @objc private func closeClicked() { onClose?() }

    static func pinItem(_ pinned: Bool, _ toggle: @escaping () -> Void) -> NSMenuItem {
        ClosureMenuItem(title: pinned ? "固定を解除" : "タブを固定", symbol: pinned ? "pin.slash" : "pin", handler: toggle)
    }
}

final class ClosureMenuItem: NSMenuItem {
    private var handler: (() -> Void)?

    convenience init(title: String, symbol: String? = nil, handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(run), keyEquivalent: "")
        self.handler = handler
        target = self
        image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: title) }
    }

    @objc private func run() { handler?() }
}

final class TabStrip: NSView {
    let stack = NSStackView()
    private let scroll = NSScrollView()

    init(trailing: NSView? = nil) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        let line = HairlineView()
        addSubview(line)

        var constraints = [
            heightAnchor.constraint(equalToConstant: 30),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: line.topAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.bottomAnchor.constraint(equalTo: scroll.contentView.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: document.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]
        if let trailing {
            trailing.translatesAutoresizingMaskIntoConstraints = false
            addSubview(trailing)
            constraints += [
                scroll.trailingAnchor.constraint(equalTo: trailing.leadingAnchor, constant: -4),
                trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                trailing.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            ]
        } else {
            constraints.append(scroll.trailingAnchor.constraint(equalTo: trailingAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        NotificationCenter.default.addObserver(self, selector: #selector(applyColors), name: .settingsChanged, object: nil)
        applyColors()
    }

    @objc private func applyColors() { paint(.midTab) }

    required init?(coder: NSCoder) { fatalError() }

    func reveal(_ view: NSView) {
        layoutSubtreeIfNeeded()
        view.scrollToVisible(view.bounds)
    }
}

final class FeedView: NSView {
    var onRemove: (() -> Void)?
    let content: NSView
    private let body = NSView()
    private var tab: TabItemView!
    var title: String {
        get { tab.title }
        set { tab.title = newValue }
    }

    static func barButton(symbol: String, tip: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .medium))!,
                              target: target, action: action)
        button.isBordered = false
        button.toolTip = tip
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        let height = button.heightAnchor.constraint(equalToConstant: 24)
        height.priority = .defaultHigh
        height.isActive = true
        return button
    }

    static func trailingStack(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.setHuggingPriority(.required, for: .horizontal)
        return stack
    }

    init(title: String, content: NSView, extras: [NSView] = []) {
        self.content = content
        super.init(frame: .zero)
        let minus = Self.barButton(symbol: "minus", tip: "フィードを閉じる", target: nil, action: nil)
        let bar = TabStrip(trailing: Self.trailingStack(extras + [minus]))
        tab = TabItemView(title: title, closable: false)
        tab.selected = true
        tab.plain = true
        bar.stack.addArrangedSubview(tab)
        minus.target = self
        minus.action = #selector(minusClicked)

        content.translatesAutoresizingMaskIntoConstraints = false
        body.translatesAutoresizingMaskIntoConstraints = false
        body.wantsLayer = true
        addSubview(bar)
        addSubview(body)
        addSubview(content)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: bar.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.bottomAnchor.constraint(equalTo: bottomAnchor),
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(applyColors), name: .settingsChanged, object: nil)
        applyColors()
    }

    @objc private func applyColors() {
        paintAppearance(.feed)
        body.layer?.backgroundColor = Settings.surfaceFill(.feed)?.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func minusClicked() { onRemove?() }
}
