import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

struct MapFrame: Equatable {
    var folder: String
    var rect: CGRect
    var depth: Int
    var title = ""
    var round = false

    func contains(_ point: CGPoint) -> Bool { round ? hypot(point.x - rect.midX, point.y - rect.midY) <= rect.width / 2 : rect.contains(point) }

    var head: CGRect {
        round ? CGRect(x: rect.midX - min(rect.width * 0.4, 80), y: rect.minY - 10, width: min(rect.width * 0.8, 160), height: 20) : CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: MapLayout.head)
    }
}

struct MapArc: Equatable {
    var radius: CGFloat
    var side: CGFloat
    var turn: CGFloat
}

struct MapCurve {
    var from: CGPoint
    var a: CGPoint
    var b: CGPoint
    var to: CGPoint

    var box: CGRect {
        let xs = [from.x, a.x, b.x, to.x], ys = [from.y, a.y, b.y, to.y]
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!).insetBy(dx: -8, dy: -8)
    }

    var middle: CGPoint { CGPoint(x: (from.x + 3 * a.x + 3 * b.x + to.x) / 8, y: (from.y + 3 * a.y + 3 * b.y + to.y) / 8) }
}

struct MapLayout: Equatable {
    static let node = CGSize(width: 156, height: 28)
    static let gap = CGSize(width: 14, height: 10)
    static let pad: CGFloat = 14
    static let head: CGFloat = 24
    static let spread: CGFloat = .pi * 0.36

    var style = MapStyle.blocks
    var rects: [CGRect] = []
    var frames: [MapFrame] = []
    var arcs: [MapArc] = []
    var bounds = CGRect.zero
    private var homes: [String?] = []

    init() {}

    init(_ scene: MapScene, _ style: MapStyle = .blocks) {
        self.style = style
        rects = Array(repeating: .zero, count: scene.nodes.count)
        homes = scene.nodes.map { $0.kind == .external ? nil : $0.group }
        switch (style, scene.layered) {
        case (.blocks, true): layers(scene)
        case (.blocks, false): folders(scene)
        case (.orbit, true): radial(scene)
        case (.orbit, false): orbit(scene)
        }
        bounds = (rects + frames.map(\.rect)).reduce(CGRect.null) { $0.union($1) }
        if bounds.isNull { bounds = .zero } else if style == .orbit { bounds = bounds.insetBy(dx: -24, dy: -22) }
    }

    static func radius(_ node: MapNode) -> CGFloat {
        switch node.kind {
        case .external: return 13
        case .folder: return min(20 + 2.4 * CGFloat(node.files).squareRoot(), 46)
        case .file: return min(12 + 5 * CGFloat(node.weight).squareRoot(), 44)
        }
    }

    private static func square(_ center: CGPoint, _ radius: CGFloat) -> CGRect { CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2) }

    private mutating func radial(_ scene: MapScene) {
        guard let center = scene.nodes.firstIndex(where: { $0.level == 0 }) else { return }
        rects[center] = Self.square(.zero, 38)
        var near: [Int: [Int]] = [:]
        for link in scene.links {
            near[link.from, default: []].append(link.to)
            near[link.to, default: []].append(link.from)
        }
        for side in [CGFloat(1), -1] {
            var reach: CGFloat = 170, angles: [Int: CGFloat] = [:]
            let levels = Dictionary(grouping: scene.nodes.indices.filter { CGFloat(scene.nodes[$0].level) * side > 0 }) { abs(scene.nodes[$0].level) }
            for level in levels.keys.sorted() {
                func aim(_ k: Int) -> CGFloat {
                    let known = (near[k] ?? []).compactMap { angles[$0] }
                    return known.isEmpty ? 0 : known.reduce(0, +) / CGFloat(known.count)
                }
                let members = levels[level]!.map { (aim($0), scene.nodes[$0].group, $0) }.sorted { $0 < $1 }.map(\.2)
                func room(_ reach: CGFloat) -> Int { Int(2 * Self.spread * reach / 78) + 1 }
                var rows = 1
                while (members.count + rows - 1) / rows > room(reach) { rows += 1 }
                for row in 0..<rows {
                    let items = stride(from: row, to: members.count, by: rows).map { members[$0] }
                    let step = items.count > 1 ? min(2 * Self.spread / CGFloat(items.count - 1), 104 / reach) : 0
                    for (k, node) in items.enumerated() {
                        let angle = (CGFloat(k) - CGFloat(items.count - 1) / 2) * step
                        angles[node] = angle
                        rects[node] = Self.square(CGPoint(x: side * cos(angle) * reach, y: sin(angle) * reach), min(Self.radius(scene.nodes[node]), 25))
                    }
                    arcs.append(MapArc(radius: reach, side: side, turn: step * CGFloat(items.count - 1) / 2 + 0.16))
                    reach += 88
                }
                reach += 34
            }
        }
    }

    private mutating func orbit(_ scene: MapScene) {
        let boxes = Self.tree(scene)
        func radius(_ k: Int) -> CGFloat { max(Self.radius(scene.nodes[k]) + 13, 35) }
        func passes(_ folder: String) -> Bool { !folder.isEmpty && boxes[folder]!.nodes.isEmpty && boxes[folder]!.children.count == 1 }
        func measure(_ folder: String) -> CGFloat {
            let item = boxes[folder]!
            let inner = item.children.map { ($0, measure($0)) }
            if passes(folder) { item.size.width = inner[0].1; return inner[0].1 }
            let discs = (item.nodes.map { (node: $0, child: "", radius: radius($0)) } + inner.map { (node: -1, child: $0.0, radius: $0.1 + 13) })
                .sorted { ($1.radius, $0.node, $0.child) < ($0.radius, $1.node, $1.child) }
            let points = MapPack.siblings(discs.map(\.radius)), hull = MapPack.enclose(points, discs.map(\.radius))
            for (k, disc) in discs.enumerated() {
                let place = CGPoint(x: points[k].x - hull.center.x, y: points[k].y - hull.center.y)
                if disc.node >= 0 { item.spots[disc.node] = place } else { item.places[disc.child] = place }
            }
            item.size.width = hull.radius + 12
            return item.size.width
        }
        func place(_ folder: String, _ center: CGPoint, _ depth: Int, _ prefix: String) {
            let item = boxes[folder]!, title = prefix + ProjectPath.name(folder)
            if passes(folder) { return place(item.children[0], center, depth, title + "/") }
            frames.append(MapFrame(folder: folder, rect: Self.square(center, item.size.width), depth: depth, title: folder.isEmpty ? "/" : title, round: true))
            for (node, spot) in item.spots { rects[node] = Self.square(CGPoint(x: center.x + spot.x, y: center.y + spot.y - 6), Self.radius(scene.nodes[node])) }
            for child in item.children { place(child, CGPoint(x: center.x + item.places[child]!.x, y: center.y + item.places[child]!.y), depth + 1, "") }
        }
        guard !scene.nodes.isEmpty else { return }
        _ = measure("")
        place("", .zero, 0, "")
    }

    private mutating func layers(_ scene: MapScene) {
        let columns = Dictionary(grouping: scene.nodes.indices, by: { scene.nodes[$0].level })
        var x: CGFloat = 0
        for level in columns.keys.sorted() {
            let groups = Dictionary(grouping: columns[level]!, by: { scene.nodes[$0].group })
            let count = columns[level]!.count, across = max(1, Int((Double(count) / 24).rounded(.up)))
            let width = CGFloat(across) * (Self.node.width + Self.gap.width) - Self.gap.width + Self.pad * 2
            var y: CGFloat = 0, start = frames.count, members: [Int] = []
            for group in groups.keys.sorted() {
                let rows = (groups[group]!.count + across - 1) / across
                let height = Self.head + CGFloat(rows) * (Self.node.height + Self.gap.height) - Self.gap.height + Self.pad
                frames.append(MapFrame(folder: group, rect: CGRect(x: x, y: y, width: width, height: height), depth: 0))
                for (k, node) in groups[group]!.enumerated() {
                    rects[node] = CGRect(origin: CGPoint(x: x + Self.pad + CGFloat(k % across) * (Self.node.width + Self.gap.width),
                                                         y: y + Self.head + CGFloat(k / across) * (Self.node.height + Self.gap.height)), size: Self.node)
                    members.append(node)
                }
                y += height + 16
            }
            let shift = -(y - 16) / 2
            while start < frames.count { frames[start].rect.origin.y += shift; start += 1 }
            members.forEach { rects[$0].origin.y += shift }
            x += width + 90
        }
    }

    private final class Box {
        var nodes: [Int] = []
        var children: [String] = []
        var size = CGSize.zero
        var places: [String: CGPoint] = [:]
        var spots: [Int: CGPoint] = [:]
        var columns = 1
        var body: CGFloat = 0
    }

    private static func tree(_ scene: MapScene) -> [String: Box] {
        var boxes = ["": Box()]
        func box(_ folder: String) -> Box {
            if let found = boxes[folder] { return found }
            let made = Box()
            boxes[folder] = made
            guard folder != "external:" else { boxes[""]!.children.append(folder); return made }
            box(ProjectPath.parent(folder)).children.append(folder)
            return made
        }
        for (k, node) in scene.nodes.enumerated() { box(node.group).nodes.append(k) }
        return boxes
    }

    private mutating func folders(_ scene: MapScene) {
        let boxes = Self.tree(scene)

        func measure(_ folder: String) -> CGSize {
            let item = boxes[folder]!
            var sizes = item.children.map { ($0, measure($0)) }
            sizes.sort { ($0.1.height, $1.0) > ($1.1.height, $0.0) }
            let cell = CGSize(width: Self.node.width + Self.gap.width, height: Self.node.height + Self.gap.height)
            let count = CGFloat(item.nodes.count)
            let area = sizes.reduce(count * cell.width * cell.height) { $0 + ($1.1.width + 16) * ($1.1.height + 16) }
            let limit = max((area * 1.7).squareRoot(), sizes.map(\.1.width).max() ?? 0, cell.width)
            item.columns = max(1, min(item.nodes.count, Int((limit + Self.gap.width) / cell.width), sizes.isEmpty ? Int((Double(count * cell.height / cell.width) * 1.7).squareRoot().rounded(.up)) : .max))
            let rows = item.nodes.isEmpty ? 0 : (item.nodes.count + item.columns - 1) / item.columns
            item.body = rows == 0 ? 0 : CGFloat(rows) * cell.height - Self.gap.height
            var width = item.nodes.isEmpty ? 0 : CGFloat(item.columns) * cell.width - Self.gap.width
            var x: CGFloat = 0, y = item.body + (item.body > 0 && !sizes.isEmpty ? 16 : 0), shelf: CGFloat = 0
            for (name, size) in sizes {
                if x > 0, x + size.width > limit { x = 0; y += shelf + 16; shelf = 0 }
                item.places[name] = CGPoint(x: x, y: y)
                width = max(width, x + size.width)
                x += size.width + 16
                shelf = max(shelf, size.height)
            }
            item.size = CGSize(width: width + Self.pad * 2, height: y + shelf + Self.head + Self.pad)
            return item.size
        }
        func place(_ folder: String, _ origin: CGPoint, _ depth: Int) {
            let item = boxes[folder]!
            frames.append(MapFrame(folder: folder, rect: CGRect(origin: origin, size: item.size), depth: depth))
            let start = CGPoint(x: origin.x + Self.pad, y: origin.y + Self.head)
            for (k, node) in item.nodes.enumerated() {
                rects[node] = CGRect(origin: CGPoint(x: start.x + CGFloat(k % item.columns) * (Self.node.width + Self.gap.width),
                                                     y: start.y + CGFloat(k / item.columns) * (Self.node.height + Self.gap.height)), size: Self.node)
            }
            for child in item.children { place(child, CGPoint(x: start.x + item.places[child]!.x, y: start.y + item.places[child]!.y), depth + 1) }
        }
        _ = measure("")
        place("", .zero, 0)
    }

    func folder(at point: CGPoint) -> String? {
        if style == .orbit, frames.isEmpty { return node(at: point).flatMap { homes[$0] } }
        return frames.filter { $0.contains(point) && $0.folder != "external:" }.max { $0.depth < $1.depth }?.folder
    }

    func target(_ folder: String, at point: CGPoint) -> (rect: CGRect, round: Bool)? {
        if let frame = frames.first(where: { $0.folder == folder }) { return (frame.rect, frame.round) }
        return node(at: point).map { (rects[$0].insetBy(dx: -8, dy: -8), true) }
    }

    func node(at point: CGPoint) -> Int? { rects.firstIndex { $0.contains(point) } }

    func curve(_ link: MapLink) -> MapCurve {
        let start = rects[link.from], end = rects[link.to]
        guard style == .orbit else {
            let (a, b, side) = Self.ends(start, end)
            let reach = side == 0 ? max(abs(b.y - a.y) * 0.4, 12) * (b.y >= a.y ? 1 : -1) : max(abs(b.x - a.x) * 0.4, 20) * side
            return side == 0 ? MapCurve(from: a, a: CGPoint(x: a.x, y: a.y + reach), b: CGPoint(x: b.x, y: b.y - reach), to: b)
                : MapCurve(from: a, a: CGPoint(x: a.x + reach, y: a.y), b: CGPoint(x: b.x - reach, y: b.y), to: b)
        }
        let p = CGPoint(x: start.midX, y: start.midY), q = CGPoint(x: end.midX, y: end.midY), bend: CGFloat = arcs.isEmpty ? 0.17 : 0.09
        let bow = CGPoint(x: (p.x + q.x) / 2 - (q.y - p.y) * bend, y: (p.y + q.y) / 2 + (q.x - p.x) * bend)
        func edge(_ center: CGPoint, _ radius: CGFloat) -> CGPoint {
            let far = max(hypot(bow.x - center.x, bow.y - center.y), 0.001)
            return CGPoint(x: center.x + (bow.x - center.x) / far * radius, y: center.y + (bow.y - center.y) / far * radius)
        }
        let a = edge(p, start.width / 2 + 3), b = edge(q, end.width / 2 + 5)
        return MapCurve(from: a, a: CGPoint(x: a.x + (bow.x - a.x) * 2 / 3, y: a.y + (bow.y - a.y) * 2 / 3), b: CGPoint(x: b.x + (bow.x - b.x) * 2 / 3, y: b.y + (bow.y - b.y) * 2 / 3), to: b)
    }

    static func ends(_ a: CGRect, _ b: CGRect) -> (CGPoint, CGPoint, CGFloat) {
        if b.minX >= a.maxX { return (CGPoint(x: a.maxX, y: a.midY), CGPoint(x: b.minX, y: b.midY), 1) }
        if b.maxX <= a.minX { return (CGPoint(x: a.minX, y: a.midY), CGPoint(x: b.maxX, y: b.midY), -1) }
        return b.midY >= a.midY ? (CGPoint(x: a.midX, y: a.maxY), CGPoint(x: b.midX, y: b.minY), 0) : (CGPoint(x: a.midX, y: a.minY), CGPoint(x: b.midX, y: b.maxY), 0)
    }
}

enum MapPack {
    static func siblings(_ radii: [CGFloat]) -> [CGPoint] {
        let count = radii.count
        var points = Array(repeating: CGPoint.zero, count: count)
        guard count > 1 else { return points }
        points[0].x = -radii[1]
        points[1].x = radii[0]
        guard count > 2 else { return points }

        func fit(_ b: Int, _ a: Int, _ c: Int) {
            let dx = points[b].x - points[a].x, dy = points[b].y - points[a].y, far = dx * dx + dy * dy
            guard far > 0 else { points[c] = CGPoint(x: points[a].x + radii[c], y: points[a].y); return }
            let a2 = (radii[a] + radii[c]) * (radii[a] + radii[c]), b2 = (radii[b] + radii[c]) * (radii[b] + radii[c])
            if a2 > b2 {
                let x = (far + b2 - a2) / (2 * far), y = max(0, b2 / far - x * x).squareRoot()
                points[c] = CGPoint(x: points[b].x - x * dx - y * dy, y: points[b].y - x * dy + y * dx)
            } else {
                let x = (far + a2 - b2) / (2 * far), y = max(0, a2 / far - x * x).squareRoot()
                points[c] = CGPoint(x: points[a].x + x * dx - y * dy, y: points[a].y + x * dy + y * dx)
            }
        }
        func hits(_ a: Int, _ b: Int) -> Bool {
            let reach = radii[a] + radii[b] - 1e-6, dx = points[b].x - points[a].x, dy = points[b].y - points[a].y
            return reach > 0 && reach * reach > dx * dx + dy * dy
        }
        var next = Array(0..<count), last = next
        func score(_ a: Int) -> CGFloat {
            let b = next[a], sum = radii[a] + radii[b]
            let x = (points[a].x * radii[b] + points[b].x * radii[a]) / sum, y = (points[a].y * radii[b] + points[b].y * radii[a]) / sum
            return x * x + y * y
        }
        fit(1, 0, 2)
        var a = 0, b = 1
        next[0] = 1; next[1] = 2; next[2] = 0
        last[0] = 2; last[1] = 0; last[2] = 1
        var c = 3
        search: while c < count {
            fit(a, b, c)
            var j = next[b], k = last[a], ahead = radii[b], behind = radii[a]
            repeat {
                if ahead <= behind {
                    if hits(j, c) { b = j; next[a] = b; last[b] = a; continue search }
                    ahead += radii[j]
                    j = next[j]
                } else {
                    if hits(k, c) { a = k; next[a] = b; last[b] = a; continue search }
                    behind += radii[k]
                    k = last[k]
                }
            } while j != next[k]
            last[c] = a
            next[c] = b
            next[a] = c
            last[b] = c
            b = c
            var best = score(a), at = next[c]
            while at != b {
                let value = score(at)
                if value < best { a = at; best = value }
                at = next[at]
            }
            b = next[a]
            c += 1
        }
        return points
    }

    static func enclose(_ points: [CGPoint], _ radii: [CGFloat]) -> (center: CGPoint, radius: CGFloat) {
        guard !points.isEmpty else { return (.zero, 0) }
        var center = points[0]
        func far() -> (Int, CGFloat) {
            var best = (0, -CGFloat.infinity)
            for k in points.indices {
                let reach = hypot(points[k].x - center.x, points[k].y - center.y) + radii[k]
                if reach > best.1 { best = (k, reach) }
            }
            return best
        }
        for step in 1...160 {
            let (k, _) = far()
            center.x += (points[k].x - center.x) / CGFloat(step + 1)
            center.y += (points[k].y - center.y) / CGFloat(step + 1)
        }
        return (center, far().1)
    }
}
