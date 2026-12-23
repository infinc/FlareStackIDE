import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class MapLabels {
    private struct Label: Hashable { var text: String; var size: CGFloat; var weight: CGFloat; var color: NSColor; var dark: Bool }
    private var labels: [Label: NSAttributedString] = [:]
    private static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        return style
    }()

    func draw(_ value: String, _ rect: CGRect, _ color: NSColor, _ size: CGFloat, _ weight: NSFont.Weight, _ dark: Bool) {
        let key = Label(text: value, size: size, weight: weight.rawValue, color: color, dark: dark)
        let label = labels[key] ?? {
            if labels.count > 6000 { labels = [:] }
            let made = NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: Self.paragraph])
            labels[key] = made
            return made
        }()
        label.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

struct MapRenderer {
    static let busy = 1200
    var scene: MapScene
    var layout: MapLayout
    var curves: [CGRect]
    var facts: MapFacts?
    var issues: Set<String>
    var changed: [String: NSColor]
    var matches: Set<String>?
    var focus: String?
    var selection: Set<String>
    var hovered: Int?
    var tint: NSColor
    var base: NSColor
    var dark: Bool
    var scale: CGFloat
    var world: CGRect
    var labels: MapLabels

    func image(_ backing: CGFloat, opaque: Bool = false) -> CGImage? {
        let width = Int((world.width * scale * backing).rounded(.up)), height = Int((world.height * scale * backing).rounded(.up))
        guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: backing * scale, y: -backing * scale)
        context.translateBy(x: -world.minX, y: -world.minY)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            if opaque {
                for color in [NSColor.windowBackgroundColor, base] {
                    context.setFillColor(color.cgColor)
                    context.fill(world)
                }
            }
            let active = activeNodes()
            drawFrames(context, world)
            drawLinks(context, world, active)
            drawNodes(context, world, active)
        }
        return context.makeImage()
    }

    static func color(_ kind: DependencyKind) -> NSColor {
        switch kind {
        case .module: return .systemBlue
        case .resource: return .systemGreen
        case .style: return .systemPurple
        case .link: return .systemOrange
        case .symbol: return .systemTeal
        }
    }

    private struct Style: Hashable { var kind: DependencyKind; var solid: Bool; var cyclic: Bool; var strong: Bool }

    private func activeNodes() -> Set<Int>? {
        if let hovered { return [hovered] }
        guard !selection.isEmpty else { return nil }
        return Set(scene.nodes.indices.filter { selection.contains(scene.nodes[$0].id) })
    }

    private func drawFrames(_ context: CGContext, _ visible: CGRect) {
        for frame in layout.frames where frame.rect.intersects(visible) {
            let small = frame.rect.width * scale < 6
            let path = CGPath(roundedRect: frame.rect, cornerWidth: 8, cornerHeight: 8, transform: nil)
            context.setFillColor(tint.withAlphaComponent(0.035).cgColor)
            context.addPath(path)
            context.fillPath()
            guard !small else { continue }
            context.setStrokeColor(tint.withAlphaComponent(0.16).cgColor)
            context.setLineWidth(1 / scale)
            context.addPath(path)
            context.strokePath()
            let title = frame.folder == "external:" ? L10n.translate("外部ライブラリ") : frame.folder.isEmpty ? "/" : scene.layered ? frame.folder : ProjectPath.name(frame.folder)
            if scale > 0.3 {
                text(title, CGRect(x: frame.rect.minX + 10, y: frame.rect.minY + 4, width: frame.rect.width - 20, height: 16), .secondaryLabelColor, 11, .medium)
            } else if frame.depth <= 1, frame.rect.width * scale > 50 {
                text(title, CGRect(x: frame.rect.minX + 6 / scale, y: frame.rect.minY + 3 / scale, width: frame.rect.width - 12 / scale, height: 14 / scale), .secondaryLabelColor, 10 / scale, .medium)
            }
        }
    }

    private func drawLinks(_ context: CGContext, _ visible: CGRect, _ active: Set<Int>?) {
        var groups: [Style: [Int]] = [:]
        let faint = active != nil || matches != nil
        for (k, link) in scene.links.enumerated() {
            let box = curves[k]
            guard box.intersects(visible), max(box.width, box.height) * scale > 5 else { continue }
            let strong = active.map { $0.contains(link.from) || $0.contains(link.to) } ?? false
            groups[Style(kind: link.kind, solid: link.solid, cyclic: link.cyclic, strong: strong), default: []].append(k)
        }
        let total = groups.values.reduce(0) { $0 + $1.count }
        let detailed = scale > 0.35 && total <= Self.busy
        context.setShouldAntialias(total <= Self.busy)
        for (style, items) in groups.sorted(by: { !$0.key.strong && $1.key.strong }) {
            let color = style.cyclic ? NSColor.systemRed : Self.color(style.kind)
            context.setStrokeColor(color.withAlphaComponent(style.strong ? 0.95 : faint ? 0.08 : (detailed ? 0.45 : 0.3) * (style.solid || detailed ? 1 : 0.6)).cgColor)
            context.setFillColor(color.withAlphaComponent(style.strong ? 0.95 : faint ? 0.08 : 0.6).cgColor)
            context.setLineWidth((style.strong ? 1.8 : 1) / max(scale, 0.35) * (detailed || scale > 0.35 ? 1 : 0.35 / scale))
            context.setLineDash(phase: 0, lengths: style.solid ? [] : [5 / max(scale, 0.35), 4 / max(scale, 0.35)])
            if !detailed, !style.strong {
                var points: [CGPoint] = []
                points.reserveCapacity(items.count * 2)
                for k in items {
                    let (a, b, _) = MapLayout.ends(layout.rects[scene.links[k].from], layout.rects[scene.links[k].to])
                    points.append(a)
                    points.append(b)
                }
                context.strokeLineSegments(between: points)
                continue
            }
            var used = 0
            for k in items {
                let link = scene.links[k]
                let (a, b, side) = MapLayout.ends(layout.rects[link.from], layout.rects[link.to])
                context.move(to: a)
                    let reach = side == 0 ? max(abs(b.y - a.y) * 0.4, 12) * (b.y >= a.y ? 1 : -1) : max(abs(b.x - a.x) * 0.4, 20) * side
                    context.addCurve(to: b, control1: side == 0 ? CGPoint(x: a.x, y: a.y + reach) : CGPoint(x: a.x + reach, y: a.y),
                                     control2: side == 0 ? CGPoint(x: b.x, y: b.y - reach) : CGPoint(x: b.x - reach, y: b.y))
                used += 1
                if used % 16 == 0 { context.strokePath() }
            }
            context.strokePath()
            let size = min(6, 6 * max(1, 0.7 / scale))
            for k in items {
                let link = scene.links[k]
                let (_, b, side) = MapLayout.ends(layout.rects[link.from], layout.rects[link.to])
                let down: CGFloat = side == 0 ? (b.y <= layout.rects[link.to].midY ? 1 : -1) : 0
                context.move(to: b)
                context.addLine(to: CGPoint(x: b.x - side * size - (side == 0 ? size * 0.6 : 0), y: b.y - down * size - (side == 0 ? 0 : size * 0.6)))
                context.addLine(to: CGPoint(x: b.x - side * size + (side == 0 ? size * 0.6 : 0), y: b.y - down * size + (side == 0 ? 0 : size * 0.6)))
                context.closePath()
            }
            context.fillPath()
            guard scale > 0.5 else { continue }
            for k in items where scene.links[k].count > 1 && (scene.nodes[scene.links[k].from].kind == .folder || scene.nodes[scene.links[k].to].kind == .folder) {
                let (a, b, _) = MapLayout.ends(layout.rects[scene.links[k].from], layout.rects[scene.links[k].to])
                text("\(scene.links[k].count)", CGRect(x: (a.x + b.x) / 2 - 12, y: (a.y + b.y) / 2 - 7, width: 28, height: 14), color, 10, .semibold)
            }
        }
        context.setLineDash(phase: 0, lengths: [])
        context.setShouldAntialias(true)
    }

    private func drawNodes(_ context: CGContext, _ visible: CGRect, _ active: Set<Int>?) {
        var near = active ?? []
        if let active { for link in scene.links { if active.contains(link.from) { near.insert(link.to) }; if active.contains(link.to) { near.insert(link.from) } } }
        let detailed = scale > 0.35
        for (k, node) in scene.nodes.enumerated() where layout.rects[k].intersects(visible) {
            let rect = layout.rects[k], chosen = selection.contains(node.id)
            let dim = matches.map { !$0.contains(node.id) } ?? (active != nil && !near.contains(k))
            context.setAlpha(dim ? 0.3 : 1)
            let cyclic = facts?.cyclic[node.id] != nil, mark = changed[node.id]
            let fill = chosen ? NSColor.controlAccentColor.blended(withFraction: 0.65, of: base) ?? base : node.id == focus ? NSColor.controlAccentColor.blended(withFraction: 0.82, of: base) ?? base
                : node.kind == .file ? base : tint.blended(withFraction: 0.9, of: base) ?? base
            context.setFillColor((detailed ? fill : mark ?? (cyclic ? .systemRed : tint.withAlphaComponent(node.kind == .file ? 0.35 : 0.55))).cgColor)
            guard detailed else {
                context.fill(rect)
                if chosen { context.setStrokeColor(NSColor.controlAccentColor.cgColor); context.stroke(rect, width: 2 / scale) }
                continue
            }
            let path = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            context.addPath(path)
            context.fillPath()
            context.setStrokeColor((chosen || node.id == focus ? .controlAccentColor : cyclic ? .systemRed : mark ?? tint.withAlphaComponent(0.28)).cgColor)
            context.setLineWidth(chosen || cyclic || mark != nil ? 1.6 : 1)
            context.addPath(path)
            context.strokePath()
            var right = rect.maxX - 8
            func badge(_ value: String, _ color: NSColor) {
                let width = CGFloat(value.count) * 7 + 4
                right -= width
                text(value, CGRect(x: right, y: rect.minY + 7, width: width + 4, height: 15), color, 10.5, .bold)
                right -= 2
            }
            if node.kind == .folder { badge("\(node.files)", .secondaryLabelColor) }
            if issues.contains(node.id) { badge("?", .systemOrange) }
            if facts?.unused.contains(node.id) == true { badge("○", .systemYellow) }
            if cyclic { badge("↻", .systemRed) }
            let prefix = node.kind == .folder ? "▸ " : node.kind == .external ? "◇ " : ""
            text(prefix + node.title, CGRect(x: rect.minX + 9, y: rect.minY + 6, width: right - rect.minX - 12, height: 17), mark ?? .labelColor, 12, node.kind == .folder ? .medium : .regular)
        }
        context.setAlpha(1)
    }

    private func text(_ value: String, _ rect: CGRect, _ color: NSColor, _ size: CGFloat, _ weight: NSFont.Weight) { labels.draw(value, rect, color, size, weight, dark) }
}

final class MapView: NSView {
    private(set) var scene = MapScene()
    private(set) var layout = MapLayout()
    private var facts: MapFacts?
    private var issues: [String: [DependencyIssue]] = [:]
    var changed: [String: NSColor] = [:] { didSet { needsDisplay = true } }
    var matches: Set<String>? { didSet { needsDisplay = true } }
    var focus: String?
    private(set) var selection: Set<String> = []
    private(set) var scale: CGFloat = 1
    private(set) var offset = CGPoint.zero
    private var fitted = false
    private var hovered: Int? { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var dropFolder: String?
    private var dragPoint: CGPoint?
    private var curves: [CGRect] = []

    var onOpen: ((MapNode) -> Void)?
    var onMove: (([String], String) -> Void)?
    var onRename: ((String) -> Void)?
    var onToggle: ((String) -> Void)?
    var onMenu: ((MapNode, [String]) -> NSMenu?)?
    var onEmptyMenu: (() -> NSMenu?)?
    var onSelect: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setUpLayers()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("ファイルの依存関係の図")
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ scene: MapScene, _ layout: MapLayout, facts: MapFacts, issues: [String: [DependencyIssue]], refit: Bool) {
        self.scene = scene
        self.layout = layout
        self.facts = facts
        self.issues = issues
        selection.formIntersection(scene.nodes.map(\.id))
        hovered = nil
        curves = scene.links.map { link in
            let (a, b, _) = MapLayout.ends(layout.rects[link.from], layout.rects[link.to])
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -8, dy: -8)
        }
        if refit || !fitted { fit() }
        setAccessibilityValue("\(scene.nodes.count) 個・\(scene.links.count) 本")
        needsDisplay = true
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if !fitted { fit() }
        needsDisplay = true
    }

    func fit() {
        guard bounds.width > 40, bounds.height > 40, layout.bounds.width > 0 else { fitted = false; return }
        fitted = true
        scale = min(1, (bounds.width - 32) / layout.bounds.width, (bounds.height - 32) / layout.bounds.height)
        scale = max(scale, 0.03)
        if let focus, scale < 0.6, let k = scene.nodes.firstIndex(where: { $0.id == focus }), scene.layered {
            scale = 0.6
            return center(layout.rects[k])
        }
        center(layout.bounds)
    }

    private func center(_ rect: CGRect) {
        offset = CGPoint(x: bounds.midX - rect.midX * scale, y: bounds.midY - rect.midY * scale)
        needsDisplay = true
    }

    func reveal(_ id: String) {
        guard let k = scene.nodes.firstIndex(where: { $0.id == id }) else { return }
        selection = [id]
        if scale < 0.5 { scale = 0.8 }
        center(layout.rects[k])
        onSelect?()
    }

    func zoom(_ factor: CGFloat, at point: CGPoint? = nil) {
        let point = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let next = min(max(scale * factor, 0.03), 3)
        offset = CGPoint(x: point.x - (point.x - offset.x) * next / scale, y: point.y - (point.y - offset.y) * next / scale)
        scale = next
        needsDisplay = true
    }

    private func world(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x - offset.x) / scale, y: (point.y - offset.y) / scale) }

    private let picture = CALayer()
    private let target = CAShapeLayer()
    private let badge = CATextLayer()
    private let labels = MapLabels()
    private var drawn: CGRect?
    private var rendering = false, again = false
    private static let queue = DispatchQueue(label: "\(appName).project-mapping.draw", qos: .userInteractive)

    private func renderer(_ area: CGRect) -> MapRenderer {
        MapRenderer(scene: scene, layout: layout, curves: curves, facts: facts, issues: Set(issues.keys), changed: changed, matches: matches, focus: focus, selection: selection, hovered: hovered,
                    tint: ButtonHover.tint(for: self), base: Settings.surfaceColor(.feed) ?? .textBackgroundColor, dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
                    scale: scale, world: area, labels: labels)
    }

    func render(margin: CGFloat = 0.2) -> CGImage? {
        renderer(area(margin)).image(window?.backingScaleFactor ?? 2)
    }

    static let exportLimit: CGFloat = 8192

    func exporter() -> () -> NSBitmapImageRep? {
        let area = layout.bounds.insetBy(dx: -24, dy: -24)
        var renderer = renderer(area)
        renderer.scale = 1
        renderer.selection = []
        renderer.hovered = nil
        renderer.matches = nil
        renderer.labels = MapLabels()
        let backing = min(2, (Self.exportLimit - 0.5) / max(area.width, area.height))
        return { [renderer] in
            guard !renderer.scene.nodes.isEmpty, let image = renderer.image(backing, opaque: true) else { return nil }
            let bitmap = NSBitmapImageRep(cgImage: image)
            bitmap.size = area.size
            return bitmap
        }
    }

    private func area(_ margin: CGFloat) -> CGRect {
        let rect = bounds.insetBy(dx: -bounds.width * margin, dy: -bounds.height * margin)
        return CGRect(origin: world(rect.origin), size: CGSize(width: rect.width / scale, height: rect.height / scale))
    }

    func invalidate() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        guard !rendering else { again = true; return }
        rendering = true
        let area = area(0.2), renderer = renderer(area), backing = window?.backingScaleFactor ?? 2
        Self.queue.async { [weak self] in
            let image = renderer.scene.nodes.isEmpty ? nil : renderer.image(backing)
            DispatchQueue.main.async {
                guard let self else { return }
                self.rendering = false
                self.drawn = image == nil ? nil : area
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.picture.contents = image
                CATransaction.commit()
                self.place()
                if self.again { self.again = false; self.invalidate() }
            }
        }
    }

    func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let drawn {
            picture.frame = CGRect(x: drawn.minX * scale + offset.x, y: drawn.minY * scale + offset.y, width: drawn.width * scale, height: drawn.height * scale)
        }
        let frame = dropFolder.flatMap { folder in layout.frames.first { $0.folder == folder } }
        target.path = frame.map { CGPath(roundedRect: CGRect(x: $0.rect.minX * scale + offset.x, y: $0.rect.minY * scale + offset.y, width: $0.rect.width * scale, height: $0.rect.height * scale), cornerWidth: 6, cornerHeight: 6, transform: nil) }
        badge.isHidden = dragPoint == nil
        if let dragPoint {
            badge.string = " " + L10n.translate("\(movable().count) 件を移動") + " "
            badge.frame = CGRect(x: dragPoint.x + 12, y: dragPoint.y + 8, width: badge.preferredFrameSize().width, height: 17)
        }
        CATransaction.commit()
        empty.isHidden = !scene.nodes.isEmpty
    }

    private func moved() {
        place()
        invalidate()
    }

    private let empty = NSTextField(labelWithString: "表示するファイルがありません")

    private func setUpLayers() {
        wantsLayer = true
        layer?.masksToBounds = true
        [picture, target, badge].forEach { layer?.addSublayer($0) }
        picture.contentsGravity = .resize
        target.lineWidth = 2
        badge.fontSize = 11
        badge.cornerRadius = 5
        badge.foregroundColor = .white
        empty.textColor = .secondaryLabelColor
        empty.translatesAutoresizingMaskIntoConstraints = false
        addSubview(empty)
        NSLayoutConstraint.activate([empty.centerXAnchor.constraint(equalTo: centerXAnchor), empty.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            target.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
            target.strokeColor = NSColor.controlAccentColor.cgColor
            badge.backgroundColor = NSColor.controlAccentColor.cgColor
        }
        badge.contentsScale = window?.backingScaleFactor ?? 2
        moved()
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        hovered = layout.node(at: world(convert(event.locationInWindow, from: nil)))
        toolTip = hovered.map(describe)
    }

    override func mouseExited(with event: NSEvent) { hovered = nil }

    private func describe(_ k: Int) -> String {
        let node = scene.nodes[k]
        guard node.kind != .external else { return node.title }
        var lines = [node.id]
        lines.append("使っている: \(scene.links.filter { $0.from == k }.count)・使われている: \(scene.links.filter { $0.to == k }.count)")
        if facts?.cyclic[node.id] != nil { lines.append("↻ 循環しています") }
        if facts?.unused.contains(node.id) == true { lines.append("○ 未使用の候補") }
        for issue in (issues[node.id] ?? []).prefix(4) { lines.append("? " + (issue.text.isEmpty ? "" : issue.text + ": ") + issue.reason) }
        return lines.joined(separator: "\n")
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            return zoom(1 + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.008 : 0.08), at: convert(event.locationInWindow, from: nil))
        }
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        offset.x += event.scrollingDeltaX * step
        offset.y += event.scrollingDeltaY * step
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) { zoom(1 + event.magnification, at: convert(event.locationInWindow, from: nil)) }

    private func movable() -> [String] { scene.nodes.filter { selection.contains($0.id) && $0.kind != .external }.map(\.id) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let start = convert(event.locationInWindow, from: nil)
        let hit = layout.node(at: world(start)).map { scene.nodes[$0] }
        if event.clickCount == 2 {
            if let hit { return hit.kind == .folder ? onToggle?(hit.id) ?? () : onOpen?(hit) ?? () }
            if !scene.layered, let frame = layout.frames.filter({ CGRect(x: $0.rect.minX, y: $0.rect.minY, width: $0.rect.width, height: MapLayout.head).contains(world(start)) }).max(by: { $0.depth < $1.depth }), !frame.folder.isEmpty, frame.folder != "external:" {
                onToggle?(frame.folder)
            }
            return
        }
        let extend = !event.modifierFlags.intersection([.command, .shift]).isEmpty
        if let hit {
            if extend { selection.formSymmetricDifference([hit.id]) } else if !selection.contains(hit.id) { selection = [hit.id] }
        } else if !extend {
            selection = []
        }
        onSelect?()
        needsDisplay = true
        let origin = offset
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let point = convert(next.locationInWindow, from: nil)
            if next.type == .leftMouseUp {
                let folder = dropFolder, moved = dragPoint != nil
                dropFolder = nil
                dragPoint = nil
                needsDisplay = true
                if let folder { onMove?(movable(), folder) } else if !moved, !extend, let hit, offset == origin { selection = [hit.id]; onSelect?() }
                return
            }
            guard dragPoint != nil || hypot(point.x - start.x, point.y - start.y) > 4 || offset != origin else { continue }
            if hit != nil, !movable().isEmpty {
                dragPoint = point
                let folder = layout.folder(at: world(point))
                dropFolder = folder.flatMap { Self.accepts($0, movable()) ? $0 : nil }
            } else {
                offset = CGPoint(x: origin.x + point.x - start.x, y: origin.y + point.y - start.y)
            }
            needsDisplay = true
        }
    }

    static func accepts(_ folder: String, _ items: [String]) -> Bool {
        items.contains { ProjectPath.parent($0) != folder } && !items.contains { ProjectPath.within(folder, $0) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let hit = layout.node(at: world(convert(event.locationInWindow, from: nil))).map({ scene.nodes[$0] }) else { return onEmptyMenu?() }
        if !selection.contains(hit.id) { selection = [hit.id] }
        needsDisplay = true
        return onMenu?(hit, movable())
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 120: if movable().count == 1 { onRename?(movable()[0]) }
        case 36, 76: scene.nodes.first { selection.contains($0.id) }.map { $0.kind == .folder ? onToggle?($0.id) ?? () : onOpen?($0) ?? () }
        case 53: selection = []; onSelect?(); needsDisplay = true
        default:
            switch event.charactersIgnoringModifiers {
            case "+", "=": zoom(1.25)
            case "-": zoom(0.8)
            case "0": fit()
            default: super.keyDown(with: event)
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
