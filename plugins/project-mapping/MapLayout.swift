import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

struct MapFrame: Equatable {
    var folder: String
    var rect: CGRect
    var depth: Int
}

struct MapLayout: Equatable {
    static let node = CGSize(width: 156, height: 28)
    static let gap = CGSize(width: 14, height: 10)
    static let pad: CGFloat = 14
    static let head: CGFloat = 24

    var rects: [CGRect] = []
    var frames: [MapFrame] = []
    var bounds = CGRect.zero

    init() {}

    init(_ scene: MapScene) {
        rects = Array(repeating: .zero, count: scene.nodes.count)
        if scene.layered { layers(scene) } else { folders(scene) }
        bounds = (rects + frames.map(\.rect)).reduce(CGRect.null) { $0.union($1) }
        if bounds.isNull { bounds = .zero }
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
        var columns = 1
        var body: CGFloat = 0
    }

    private mutating func folders(_ scene: MapScene) {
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
        frames.filter { $0.rect.contains(point) && $0.folder != "external:" }.max { $0.depth < $1.depth }?.folder
    }

    func node(at point: CGPoint) -> Int? { rects.firstIndex { $0.contains(point) } }

    static func ends(_ a: CGRect, _ b: CGRect) -> (CGPoint, CGPoint, CGFloat) {
        if b.minX >= a.maxX { return (CGPoint(x: a.maxX, y: a.midY), CGPoint(x: b.minX, y: b.midY), 1) }
        if b.maxX <= a.minX { return (CGPoint(x: a.minX, y: a.midY), CGPoint(x: b.maxX, y: b.midY), -1) }
        return b.midY >= a.midY ? (CGPoint(x: a.midX, y: a.maxY), CGPoint(x: b.midX, y: b.minY), 0) : (CGPoint(x: a.midX, y: a.minY), CGPoint(x: b.midX, y: b.maxY), 0)
    }
}
