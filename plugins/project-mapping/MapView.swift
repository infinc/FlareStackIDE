import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class MapLabels {
    private struct Label: Hashable { var text: String; var size: CGFloat; var weight: CGFloat; var color: NSColor; var dark: Bool; var centered: Bool }
    private var widths: [String: CGFloat] = [:]
    private var labels: [Label: NSAttributedString] = [:]
    private static func paragraph(_ alignment: NSTextAlignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        style.alignment = alignment
        return style
    }
    private static let left = paragraph(.natural), middle = paragraph(.center)

    func width(_ value: String, _ size: CGFloat, _ weight: NSFont.Weight) -> CGFloat {
        let key = "\(weight.rawValue) \(value)"
        let unit = widths[key] ?? {
            if widths.count > 6000 { widths = [:] }
            let made = (value as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: weight)]).width / 12
            widths[key] = made
            return made
        }()
        return unit * size * 1.04
    }

    func draw(_ value: String, _ rect: CGRect, _ color: NSColor, _ size: CGFloat, _ weight: NSFont.Weight, _ dark: Bool, centered: Bool = false) {
        let key = Label(text: value, size: size, weight: weight.rawValue, color: color, dark: dark, centered: centered)
        let label = labels[key] ?? {
            if labels.count > 6000 { labels = [:] }
            let made = NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: centered ? Self.middle : Self.left])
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
    var ink: [NSColor]
    var reach: [String: Int]
    var facts: MapFacts?
    var tones: [String: NSColor]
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
            if layout.style == .orbit {
                if !opaque { drawGrid(context, world) }
                drawOrbits(context, world)
                drawLinks(context, world, active)
                drawDiscs(context, world, active)
                drawTitles(context, world)
            } else {
                drawFrames(context, world)
                drawLinks(context, world, active)
                drawNodes(context, world, active)
            }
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

    private struct Style: Hashable { var kind: DependencyKind; var solid: Bool; var cyclic: Bool; var strong: Bool; var spread: Bool }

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

    private func drawGrid(_ context: CGContext, _ visible: CGRect) {
        guard scale > 0.05 else { return }
        var step: CGFloat = 32
        while step * scale < 22 { step *= 2 }
        let size = 1.4 / scale
        var dots: [CGRect] = [], y = (visible.minY / step).rounded(.down) * step
        while y < visible.maxY {
            var x = (visible.minX / step).rounded(.down) * step
            while x < visible.maxX { dots.append(CGRect(x: x, y: y, width: size, height: size)); x += step }
            y += step
        }
        context.setFillColor(tint.withAlphaComponent(dark ? 0.1 : 0.13).cgColor)
        context.fill(dots)
    }

    private func drawOrbits(_ context: CGContext, _ visible: CGRect) {
        for arc in layout.arcs {
            let turn = arc.turn, middle: CGFloat = arc.side > 0 ? 0 : .pi
            context.addArc(center: .zero, radius: arc.radius, startAngle: middle - turn, endAngle: middle + turn, clockwise: false)
            context.setStrokeColor(tint.withAlphaComponent(0.1).cgColor)
            context.setLineWidth(1 / scale)
            context.setLineDash(phase: 0, lengths: [2 / scale, 5 / scale])
            context.strokePath()
        }
        context.setLineDash(phase: 0, lengths: [])
        for frame in layout.frames where frame.rect.intersects(visible) {
            let color = frameColor(frame)
            context.setFillColor(color.withAlphaComponent(frame.depth == 0 ? 0.02 : dark ? 0.07 : 0.06).cgColor)
            context.fillEllipse(in: frame.rect)
            context.setStrokeColor(color.withAlphaComponent(frame.depth == 0 ? 0.14 : 0.42).cgColor)
            context.setLineWidth((frame.depth == 0 ? 1 : 1.3) / max(scale, 0.3))
            context.strokeEllipse(in: frame.rect)
        }
    }

    private func frameColor(_ frame: MapFrame) -> NSColor { frame.depth == 0 ? tint : tones[frame.folder] ?? MapInk.quiet }

    private func drawTitles(_ context: CGContext, _ visible: CGRect) {
        for frame in layout.frames where frame.depth > 0 && frame.rect.width * scale > 40 && frame.rect.insetBy(dx: -40, dy: -20).intersects(visible) {
            let size = frame.rect.width * scale > 90 ? max(11, 10 / scale) : max(9, 8 / scale), title = frame.folder == "external:" ? L10n.translate("外部ライブラリ") : frame.title
            let width = min(labels.width(title, size, .semibold) + size * 1.5, max(frame.rect.width * 0.9, 60 / scale)), height = size * 1.7
            let rect = CGRect(x: frame.rect.midX - width / 2, y: frame.rect.minY - height / 2, width: width, height: height), color = frameColor(frame)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil))
            context.setFillColor((color.blended(withFraction: dark ? 0.72 : 0.82, of: base) ?? base).cgColor)
            context.fillPath()
            labels.draw(title, CGRect(x: rect.minX + size * 0.5, y: rect.minY + size * 0.22, width: width - size, height: size * 1.4), color.blended(withFraction: 0.45, of: tint) ?? tint, size, .semibold, dark, centered: true)
        }
    }

    private func drawLinks(_ context: CGContext, _ visible: CGRect, _ active: Set<Int>?) {
        var groups: [Style: [Int]] = [:]
        let faint = active != nil || matches != nil, round = layout.style == .orbit
        for (k, link) in scene.links.enumerated() {
            let box = curves[k]
            guard box.intersects(visible), max(box.width, box.height) * scale > 5 else { continue }
            let strong = active.map { $0.contains(link.from) || $0.contains(link.to) } ?? false
            let spread = !strong && reach[scene.nodes[link.from].id] != nil && reach[scene.nodes[link.to].id] != nil
            groups[Style(kind: link.kind, solid: link.solid, cyclic: link.cyclic, strong: strong, spread: spread), default: []].append(k)
        }
        let total = groups.values.reduce(0) { $0 + $1.count }
        let detailed = scale > 0.35 && total <= Self.busy, curved = detailed || (round && total <= Self.busy)
        let rest: CGFloat = !round ? (detailed ? 0.45 : 0.3) : total < 120 ? 0.5 : total < 500 ? 0.28 : 0.16
        context.setShouldAntialias(round || total <= Self.busy)
        context.setLineCap(round ? .round : .butt)
        func order(_ style: Style) -> Int { style.strong ? 2 : style.spread ? 1 : 0 }
        for (style, items) in groups.sorted(by: { order($0.key) < order($1.key) }) {
            let color = style.cyclic ? NSColor.systemRed : Self.color(style.kind)
            let quiet: CGFloat = style.spread ? 0.3 : 0.06
            context.setStrokeColor(color.withAlphaComponent(style.strong ? 0.95 : faint ? quiet : rest * (style.solid || curved ? 1 : 0.6)).cgColor)
            context.setFillColor(color.withAlphaComponent(style.strong ? 0.95 : faint ? quiet : max(rest, 0.3) + 0.15).cgColor)
            context.setLineWidth((style.strong ? 1.8 : 1) / max(scale, 0.35) * (detailed || scale > 0.35 ? 1 : 0.35 / scale))
            let dashed = !style.solid && (!round || (curved && (style.strong || total < 120)))
            context.setLineDash(phase: 0, lengths: dashed ? [5 / max(scale, 0.35), 4 / max(scale, 0.35)] : [])
            if !curved, !style.strong {
                var points: [CGPoint] = []
                points.reserveCapacity(items.count * 2)
                for k in items {
                    let curve = layout.curve(scene.links[k])
                    points.append(curve.from)
                    points.append(curve.to)
                }
                context.strokeLineSegments(between: points)
                continue
            }
            let shapes = items.map { layout.curve(scene.links[$0]) }
            for (k, curve) in shapes.enumerated() {
                context.move(to: curve.from)
                context.addCurve(to: curve.to, control1: curve.a, control2: curve.b)
                if k % 16 == 15 { context.strokePath() }
            }
            context.strokePath()
            guard !round || style.strong || (detailed && total < 500) else { continue }
            let size = min(6, 6 * max(1, 0.7 / scale)) * (style.strong ? 1.2 : 1)
            for curve in shapes {
                let dx = curve.to.x - curve.b.x, dy = curve.to.y - curve.b.y, far = max(hypot(dx, dy), 0.001)
                let x = dx / far * size, y = dy / far * size
                context.move(to: curve.to)
                context.addLine(to: CGPoint(x: curve.to.x - x - y * 0.6, y: curve.to.y - y + x * 0.6))
                context.addLine(to: CGPoint(x: curve.to.x - x + y * 0.6, y: curve.to.y - y - x * 0.6))
                context.closePath()
            }
            context.fillPath()
            guard scale > 0.5 else { continue }
            for (k, curve) in zip(items, shapes) where scene.links[k].count > 1 && (style.strong || !faint) && (scene.nodes[scene.links[k].from].kind == .folder || scene.nodes[scene.links[k].to].kind == .folder) {
                text("\(scene.links[k].count)", CGRect(x: curve.middle.x - 12, y: curve.middle.y - 7, width: 28, height: 14), color, 10, .semibold)
            }
        }
        context.setLineDash(phase: 0, lengths: [])
        context.setLineCap(.butt)
        context.setShouldAntialias(true)
    }

    private func near(_ active: Set<Int>?) -> Set<Int> {
        var near = active ?? []
        if let active { for link in scene.links { if active.contains(link.from) { near.insert(link.to) }; if active.contains(link.to) { near.insert(link.from) } } }
        return near
    }

    private func drawDiscs(_ context: CGContext, _ visible: CGRect, _ active: Set<Int>?) {
        var names: [(main: Bool, alpha: CGFloat, title: String, rect: CGRect, color: NSColor, size: CGFloat)] = []
        let near = near(active), paper = base.withAlphaComponent(1)
        for (k, node) in scene.nodes.enumerated() where layout.rects[k].insetBy(dx: -40, dy: -24).intersects(visible) {
            let rect = layout.rects[k], radius = rect.width / 2, center = CGPoint(x: rect.midX, y: rect.midY), color = ink.indices.contains(k) ? ink[k] : MapInk.quiet
            let chosen = selection.contains(node.id), main = chosen || node.id == focus, hit = reach[node.id]
            let dim = matches.map { !$0.contains(node.id) } ?? (active != nil && !near.contains(k) && hit == nil)
            context.setAlpha(dim ? 0.18 : 1)
            let cyclic = facts?.cyclic[node.id] != nil, unused = facts?.unused.contains(node.id) == true, mark = changed[node.id]
            let shape = node.kind == .external ? diamond(rect) : node.kind == .folder ? CGPath(roundedRect: rect, cornerWidth: radius * 0.55, cornerHeight: radius * 0.55, transform: nil) : CGPath(ellipseIn: rect, transform: nil)
            guard radius * scale > 4.5 else {
                context.setFillColor((cyclic ? .systemRed : color).cgColor)
                context.addPath(shape)
                context.fillPath()
                continue
            }
            if main || hovered == k {
                context.setFillColor(color.withAlphaComponent(0.2).cgColor)
                context.fillEllipse(in: rect.insetBy(dx: -9, dy: -9))
            }
            context.setFillColor((main ? color : color.blended(withFraction: dark ? 0.74 : 0.8, of: paper) ?? paper).cgColor)
            context.addPath(shape)
            context.fillPath()
            let line = max(2, 1.4 / scale)
            context.setLineWidth(line)
            context.setStrokeColor(color.withAlphaComponent(node.kind == .file ? 0.3 : 0.9).cgColor)
            if unused { context.setLineDash(phase: 0, lengths: [4, 3]) }
            context.addPath(shape)
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
            if node.kind == .file, !unused {
                let users = facts?.users[node.id]?.count ?? 0, uses = facts?.uses[node.id]?.count ?? 0
                if users > 0 {
                    context.setLineCap(.round)
                    context.setStrokeColor(color.cgColor)
                    context.setLineWidth(line * 1.35)
                    context.addArc(center: center, radius: radius, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi * CGFloat(users) / CGFloat(users + uses), clockwise: false)
                    context.strokePath()
                    context.setLineCap(.butt)
                }
            }
            if cyclic || hit != nil {
                context.setStrokeColor((cyclic ? NSColor.systemRed : .systemOrange).withAlphaComponent(cyclic ? 0.95 : hit == 1 ? 0.9 : 0.45).cgColor)
                context.setLineWidth(max(1.5, 1.1 / scale))
                context.strokeEllipse(in: rect.insetBy(dx: -4.5, dy: -4.5))
            }
            if radius * scale > 11 {
                let value = node.kind == .folder ? "\(node.files)" : node.kind == .external ? "" : String(ProjectPath.ext(node.title).lowercased().prefix(5))
                let size = min(radius * 0.52, 15) * (value.count > 3 ? 0.82 : 1)
                labels.draw(value, CGRect(x: rect.minX, y: center.y - size * 0.62, width: rect.width, height: size * 1.4), main ? .white : color.blended(withFraction: 0.35, of: tint) ?? color, size, .bold, dark, centered: true)
            }
            func dot(_ angle: CGFloat, _ color: NSColor, _ value: String = "") {
                let size = value.isEmpty ? max(4, 2.6 / scale) : 7, at = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
                context.setFillColor(paper.cgColor)
                context.fillEllipse(in: CGRect(x: at.x - size - 1.5, y: at.y - size - 1.5, width: size * 2 + 3, height: size * 2 + 3))
                context.setFillColor(color.cgColor)
                context.fillEllipse(in: CGRect(x: at.x - size, y: at.y - size, width: size * 2, height: size * 2))
                if !value.isEmpty { labels.draw(value, CGRect(x: at.x - size, y: at.y - 6.5, width: size * 2, height: 13), .white, 10, .bold, dark, centered: true) }
            }
            if let mark { dot(-.pi / 4, mark) }
            if issues.contains(node.id), scale > 0.4 { dot(-.pi * 3 / 4, .systemOrange, "?") }
            let named = scale > 0.52 || main || hovered == k || (active != nil && near.contains(k)) || (matches != nil && !dim) || radius * scale > 14 || (node.kind == .folder && radius * scale > 7)
            if named, !dim || scale > 0.52 {
                let size = main ? max(11.5, 11 / scale) : max(10, min(9.5 / scale, 34)), wide = main ? max(160, 150 / scale) : scale > 0.52 ? (layout.arcs.isEmpty ? 70 : 86) : 74 / scale
                let title = node.kind == .file && labels.width(node.title, size, .medium) > wide ? ProjectPath.stem(node.title) : node.title
                names.append((main, dim ? 0.18 : 1, title, CGRect(x: center.x - wide / 2, y: rect.maxY + 4, width: wide, height: size * 1.4), mark ?? .labelColor, size))
            }
        }
        for name in names.filter({ !$0.main }) + names.filter(\.main) {
            context.setAlpha(name.alpha)
            if name.main {
                let width = min(labels.width(name.title, name.size, .semibold) + 8, name.rect.width)
                context.setFillColor(paper.withAlphaComponent(0.8).cgColor)
                context.addPath(CGPath(roundedRect: CGRect(x: name.rect.midX - width / 2, y: name.rect.minY, width: width, height: name.rect.height), cornerWidth: 4, cornerHeight: 4, transform: nil))
                context.fillPath()
            }
            labels.draw(name.title, name.rect, name.color, name.size, name.main ? .semibold : .medium, dark, centered: true)
        }
        context.setAlpha(1)
    }

    private func diamond(_ rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: rect.midX, y: rect.minY - 1), CGPoint(x: rect.maxX + 1, y: rect.midY), CGPoint(x: rect.midX, y: rect.maxY + 1), CGPoint(x: rect.minX - 1, y: rect.midY)])
        path.closeSubpath()
        return path
    }

    private func drawNodes(_ context: CGContext, _ visible: CGRect, _ active: Set<Int>?) {
        let near = near(active), detailed = scale > 0.35
        for (k, node) in scene.nodes.enumerated() where layout.rects[k].intersects(visible) {
            let rect = layout.rects[k], chosen = selection.contains(node.id)
            let dim = matches.map { !$0.contains(node.id) } ?? (active != nil && !near.contains(k) && reach[node.id] == nil)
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
            if ink.indices.contains(k) {
                context.setFillColor(ink[k].cgColor)
                context.addPath(CGPath(roundedRect: CGRect(x: rect.minX + 4, y: rect.minY + 7, width: 3, height: rect.height - 14), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
                context.fillPath()
            }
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
            text(prefix + node.title, CGRect(x: rect.minX + 12, y: rect.minY + 6, width: right - rect.minX - 15, height: 17), mark ?? .labelColor, 12, node.kind == .folder ? .medium : .regular)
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
    var ink: [NSColor] = [] { didSet { needsDisplay = true } }
    var tones: [String: NSColor] = [:]
    private var reach: [String: Int] = [:]
    private(set) var selection: Set<String> = [] { didSet { if oldValue != selection { measureReach() } } }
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
        curves = scene.links.map { layout.curve($0).box }
        measureReach()
        if refit || !fitted { fit() }
        setAccessibilityValue("\(scene.nodes.count) 個・\(scene.links.count) 本")
        needsDisplay = true
    }

    private func measureReach() {
        reach = [:]
        guard let facts, selection.count == 1, let path = selection.first, !path.hasPrefix("external:") else { return }
        for (k, level) in MapImpact(path, facts.users, files: facts.files).levels.enumerated() { level.forEach { reach[$0] = k + 1 } }
        for node in scene.nodes where node.kind == .folder && node.id != path {
            reach[node.id] = reach.filter { ProjectPath.within($0.key, node.id) }.values.min()
        }
    }

    private var whole = false

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if !fitted || whole { fit() }
        needsDisplay = true
    }

    private var stage: CGRect { CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height > 220 ? bounds.height - 44 : bounds.height) }

    func fit() {
        guard bounds.width > 40, bounds.height > 40, layout.bounds.width > 0 else { fitted = false; return }
        fitted = true
        defer { whole = true }
        scale = min(layout.style == .orbit ? 1.25 : 1, (stage.width - 32) / layout.bounds.width, (stage.height - 24) / layout.bounds.height)
        scale = max(scale, 0.03)
        let least: CGFloat = layout.style == .orbit ? 0.54 : 0.6
        if let focus, scale < least, let k = scene.nodes.firstIndex(where: { $0.id == focus }), scene.layered {
            scale = least
            return center(layout.rects[k])
        }
        center(layout.bounds)
    }

    private func center(_ rect: CGRect) {
        whole = false
        offset = CGPoint(x: stage.midX - rect.midX * scale, y: stage.midY - rect.midY * scale)
        needsDisplay = true
    }

    func clearSelection() {
        selection = []
        needsDisplay = true
        onSelect?()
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
        whole = false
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
        MapRenderer(scene: scene, layout: layout, curves: curves, ink: ink, reach: reach, facts: facts, tones: tones, issues: Set(issues.keys), changed: changed, matches: matches, focus: focus, selection: selection, hovered: hovered,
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
        renderer.reach = [:]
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
        let drop = dropFolder.flatMap { folder in dragPoint.flatMap { layout.target(folder, at: world($0)) } }
        target.path = drop.map {
            let rect = CGRect(x: $0.rect.minX * scale + offset.x, y: $0.rect.minY * scale + offset.y, width: $0.rect.width * scale, height: $0.rect.height * scale)
            return $0.round ? CGPath(ellipseIn: rect, transform: nil) : CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        }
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
        whole = false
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
            if !scene.layered, let frame = layout.frames.filter({ $0.head.contains(world(start)) }).max(by: { $0.depth < $1.depth }), !frame.folder.isEmpty, frame.folder != "external:" {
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
                whole = false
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
