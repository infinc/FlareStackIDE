import AppKit

private final class HoverShade: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

protocol HoverRefreshing: AnyObject {
    func refreshHover()
}

enum ButtonHover {
    private static let shade = HoverShade()
    private static weak var hovered: NSView?
    private static var restingTint: NSColor?
    private static var refreshQueued = false

    static func tint(for view: NSView) -> NSColor {
        view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black
    }

    static func activeFill(for view: NSView) -> NSColor { tint(for: view).withAlphaComponent(0.14) }

    static func install() {
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            (note.object as? NSWindow)?.acceptsMouseMovedEvents = true
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { note in
            set(nil)
            refreshTree((note.object as? NSWindow)?.contentView)
        }
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseUp, .scrollWheel]) { event in
            if event.type == .scrollWheel { queueRefresh(event.window) } else { update(event.window, event.locationInWindow) }
            return event
        }
    }

    static func isUnderMouse(_ view: NSView) -> Bool {
        guard let window = view.window, window.isKeyWindow, !view.isHiddenOrHasHiddenAncestor else { return false }
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return view.bounds.contains(point) && view.visibleRect.contains(point)
    }

    private static func queueRefresh(_ window: NSWindow?) {
        guard let window, !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.async {
            refreshQueued = false
            if window.isKeyWindow { update(window, window.mouseLocationOutsideOfEventStream) }
            refreshTree(window.contentView)
        }
    }

    private static func refreshTree(_ view: NSView?) {
        guard let view else { return }
        (view as? HoverRefreshing)?.refreshHover()
        view.subviews.forEach(refreshTree)
    }

    private static func update(_ window: NSWindow?, _ location: NSPoint) {
        guard let content = window?.contentView, let frame = content.superview else { return set(nil) }
        let hit = content.hitTest(frame.convert(location, from: nil))
        set(hit.flatMap { sequence(first: $0, next: \.superview).first(where: isTarget) })
    }

    private static func isTarget(_ view: NSView) -> Bool {
        if let button = view as? NSButton { return button.isEnabled }
        return view is TabItemView
    }

    private static func isIcon(_ button: NSButton) -> Bool { !button.isBordered && button.image?.isTemplate == true }

    private static func set(_ view: NSView?) {
        guard view !== hovered else { return }
        if let button = hovered as? NSButton, isIcon(button) { button.contentTintColor = restingTint }
        restingTint = nil
        hovered = view
        shade.removeFromSuperview()
        if let button = view as? NSButton {
            guard isIcon(button) else { return }
            restingTint = button.contentTintColor
            button.contentTintColor = tint(for: button)
            return
        }
        guard let view else { return }
        let insets = view.alignmentRectInsets
        shade.frame = NSRect(x: insets.left, y: insets.bottom, width: view.bounds.width - insets.left - insets.right,
                             height: view.bounds.height - insets.top - insets.bottom)
        shade.autoresizingMask = [.width, .height]
        shade.wantsLayer = true
        shade.layer?.cornerRadius = 5
        shade.layer?.backgroundColor = activeFill(for: view).cgColor
        view.addSubview(shade)
    }
}

enum AccentTint {
    final class Box {
        let color: NSColor?
        init(_ color: NSColor?) { self.color = color }
    }

    private static let applied = NSMapTable<NSView, Box>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    static func refresh(_ root: NSView) {
        let accent = Settings.accent
        let previous = applied.object(forKey: root)?.color
        applied.setObject(Box(accent), forKey: root)
        apply(to: root, previous: previous)
    }

    static func apply(to root: NSView, previous: NSColor?) {
        let accent = Settings.accent
        var stack = [root]
        while let view = stack.popLast() {
            stack.append(contentsOf: view.subviews)
            if let button = view as? NSButton, !button.isBordered, button.image?.isTemplate == true {
                if button.contentTintColor == nil || button.contentTintColor == previous { button.contentTintColor = accent }
                button.needsDisplay = true
            } else if let image = view as? NSImageView, image.image?.isTemplate == true {
                if image.contentTintColor == .secondaryLabelColor || (previous != nil && image.contentTintColor == previous) {
                    image.contentTintColor = accent ?? .secondaryLabelColor
                }
            }
        }
    }
}
