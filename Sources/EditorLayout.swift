import AppKit

enum PaneEdge: CaseIterable {
    case left, right, up, down

    var vertical: Bool { self == .left || self == .right }
    var before: Bool { self == .left || self == .up }
}

indirect enum PaneNode: Equatable {
    case pane(Int)
    case split(vertical: Bool, children: [PaneNode], ratios: [Double])
}

extension PaneNode: Codable {
    private enum Key: String, CodingKey { case pane, vertical, children, ratios }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        if let id = try box.decodeIfPresent(Int.self, forKey: .pane) {
            self = .pane(id)
        } else {
            self = .split(vertical: try box.decode(Bool.self, forKey: .vertical), children: try box.decode([PaneNode].self, forKey: .children),
                          ratios: try box.decode([Double].self, forKey: .ratios))
        }
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        switch self {
        case .pane(let id): try box.encode(id, forKey: .pane)
        case .split(let vertical, let children, let ratios):
            try box.encode(vertical, forKey: .vertical)
            try box.encode(children, forKey: .children)
            try box.encode(ratios, forKey: .ratios)
        }
    }
}

struct EditorLayout: Equatable {
    static let main = 0
    static let maxDepth = 4
    static let maxPanes = 8
    static let minimum = NSSize(width: 240, height: 120)
    static let divider: CGFloat = 1

    enum Problem: Error, Equatable { case duplicatePane, noMain, fewChildren, tooDeep, tooMany, badRatios }

    private(set) var root: PaneNode = .pane(main)

    init() {}

    init(_ root: PaneNode) throws {
        guard Self.depth(root) <= Self.maxDepth else { throw Problem.tooDeep }
        try Self.check(root)
        let ids = Self.ids(root)
        guard ids.count <= Self.maxPanes else { throw Problem.tooMany }
        guard Set(ids).count == ids.count else { throw Problem.duplicatePane }
        guard ids.contains(Self.main) else { throw Problem.noMain }
        self.root = Self.tidy(root)
    }

    var ids: [Int] { Self.ids(root) }

    static func ids(_ node: PaneNode) -> [Int] {
        switch node {
        case .pane(let id): return [id]
        case .split(_, let children, _): return children.flatMap(ids)
        }
    }

    static func depth(_ node: PaneNode) -> Int {
        guard case .split(_, let children, _) = node else { return 0 }
        return 1 + (children.map(depth).max() ?? 0)
    }

    private static func check(_ node: PaneNode) throws {
        guard case .split(_, let children, let ratios) = node else { return }
        guard children.count >= 2 else { throw Problem.fewChildren }
        guard ratios.count == children.count, ratios.allSatisfy({ $0.isFinite && $0 > 0 }), ratios.reduce(0, +).isFinite else { throw Problem.badRatios }
        try children.forEach(check)
    }

    private static func normalized(_ ratios: [Double]) -> [Double] {
        let total = ratios.reduce(0, +)
        return ratios.map { $0 / total }
    }

    private static func tidy(_ node: PaneNode) -> PaneNode {
        guard case .split(let vertical, let children, let ratios) = node else { return node }
        var kept: [PaneNode] = [], sizes: [Double] = []
        for (child, ratio) in zip(children.map(tidy), normalized(ratios)) {
            if case .split(vertical, let inner, let parts) = child {
                kept += inner
                sizes += parts.map { $0 * ratio }
            } else {
                kept.append(child)
                sizes.append(ratio)
            }
        }
        return kept.count == 1 ? kept[0] : .split(vertical: vertical, children: kept, ratios: normalized(sizes))
    }

    func inserting(_ id: Int, beside target: Int, edge: PaneEdge) throws -> EditorLayout {
        func walk(_ node: PaneNode) -> PaneNode {
            switch node {
            case .pane(target):
                return .split(vertical: edge.vertical, children: edge.before ? [.pane(id), node] : [node, .pane(id)], ratios: [0.5, 0.5])
            case .pane: return node
            case .split(let vertical, var children, let ratios):
                if vertical == edge.vertical, let index = children.firstIndex(of: .pane(target)) {
                    children.insert(.pane(id), at: edge.before ? index : index + 1)
                    return .split(vertical: vertical, children: children, ratios: children.map { _ in 1 })
                }
                return .split(vertical: vertical, children: children.map(walk), ratios: ratios)
            }
        }
        return try EditorLayout(walk(root))
    }

    func removing(_ id: Int) -> EditorLayout {
        guard id != Self.main else { return self }
        func walk(_ node: PaneNode) -> PaneNode? {
            guard case .split(let vertical, let children, let ratios) = node else { return node == .pane(id) ? nil : node }
            let kept = zip(children, ratios).compactMap { child, ratio in walk(child).map { ($0, ratio) } }
            return kept.isEmpty ? nil : .split(vertical: vertical, children: kept.map(\.0), ratios: kept.map(\.1))
        }
        var result = self
        result.root = Self.tidy(walk(root) ?? .pane(Self.main))
        return result
    }

    func neighbor(of id: Int) -> Int? {
        func walk(_ node: PaneNode) -> Int? {
            guard case .split(_, let children, _) = node, let index = children.firstIndex(where: { Self.ids($0).contains(id) }) else { return nil }
            if let inner = walk(children[index]) { return inner }
            return Self.ids(children[index > 0 ? index - 1 : index + 1]).last
        }
        return walk(root)
    }

    func turning(_ id: Int) -> EditorLayout {
        func walk(_ node: PaneNode) -> PaneNode {
            guard case .split(let vertical, let children, let ratios) = node else { return node }
            return .split(vertical: children.contains(.pane(id)) ? !vertical : vertical, children: children.map(walk), ratios: ratios)
        }
        var result = self
        result.root = Self.tidy(walk(root))
        return result
    }

    func evened() -> EditorLayout {
        func walk(_ node: PaneNode) -> PaneNode {
            guard case .split(let vertical, let children, _) = node else { return node }
            return .split(vertical: vertical, children: children.map(walk), ratios: children.map { _ in 1 / Double(children.count) })
        }
        var result = self
        result.root = walk(root)
        return result
    }

    mutating func setRatios(_ new: [Double], at path: [Int]) {
        func walk(_ node: PaneNode, _ path: ArraySlice<Int>) -> PaneNode {
            guard case .split(let vertical, var children, let ratios) = node else { return node }
            guard let index = path.first else {
                let valid = new.count == children.count && new.allSatisfy { $0.isFinite && $0 > 0 }
                return valid ? .split(vertical: vertical, children: children, ratios: Self.normalized(new)) : node
            }
            guard children.indices.contains(index) else { return node }
            children[index] = walk(children[index], path.dropFirst())
            return .split(vertical: vertical, children: children, ratios: ratios)
        }
        root = walk(root, path[...])
    }

    static func minimum(_ node: PaneNode) -> NSSize {
        guard case .split(let vertical, let children, _) = node else { return minimum }
        let sizes = children.map(minimum), gaps = divider * CGFloat(children.count - 1)
        let width = sizes.map(\.width), height = sizes.map(\.height)
        return vertical ? NSSize(width: width.reduce(gaps, +), height: height.max() ?? 0) : NSSize(width: width.max() ?? 0, height: height.reduce(gaps, +))
    }

    func fits(_ size: NSSize) -> Bool {
        let need = Self.minimum(root)
        return need.width <= size.width && need.height <= size.height
    }

    static func lengths(total: CGFloat, ratios: [Double], minimums: [CGFloat]) -> [CGFloat] {
        let count = ratios.count, total = max(total, 0)
        guard count > 0 else { return [] }
        guard minimums.reduce(0, +) <= total else { return ratios.map { _ in total / CGFloat(count) } }
        var fixed = Set<Int>()
        while true {
            let free = total - fixed.reduce(0) { $0 + minimums[$1] }
            let weight = ratios.indices.filter { !fixed.contains($0) }.reduce(0) { $0 + ratios[$1] }
            let sizes = ratios.indices.map { fixed.contains($0) ? minimums[$0] : free * CGFloat(ratios[$0] / weight) }
            let short = sizes.indices.filter { !fixed.contains($0) && sizes[$0] < minimums[$0] }
            if short.isEmpty || fixed.count + short.count >= count { return fixed.count + short.count >= count ? sizes.indices.map { max(sizes[$0], minimums[$0]) } : sizes }
            fixed.formUnion(short)
        }
    }
}

final class PaneSplitView: BorderSplitView, NSSplitViewDelegate {
    private var ratios: [Double] = []
    private var minimums: [CGFloat] = []
    private var dragging = false
    var onRatios: (([Double]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        dividerStyle = .thin
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    func arrange(_ views: [NSView], vertical: Bool, ratios: [Double], minimums: [NSSize]) {
        for view in arrangedSubviews where !views.contains(view) {
            removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, view) in views.enumerated() where arrangedSubviews.firstIndex(of: view) != index {
            if arrangedSubviews.contains(view) { removeArrangedSubview(view) }
            insertArrangedSubview(view, at: index)
        }
        views.forEach { $0.translatesAutoresizingMaskIntoConstraints = true }
        isVertical = vertical
        self.ratios = ratios
        self.minimums = minimums.map { vertical ? $0.width : $0.height }
        layoutPanes()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        super.mouseDown(with: event)
        dragging = false
    }

    private func layoutPanes() {
        let views = arrangedSubviews
        guard views.count == ratios.count, bounds.width > 0, bounds.height > 0 else { return }
        let whole = (isVertical ? bounds.width : bounds.height) - dividerThickness * CGFloat(views.count - 1)
        let sizes = EditorLayout.lengths(total: whole, ratios: ratios, minimums: minimums)
        var start: CGFloat = 0
        for (index, view) in views.enumerated() {
            let end = index == views.count - 1 ? (isVertical ? bounds.width : bounds.height) : (start + sizes[index]).rounded()
            view.frame = isVertical ? NSRect(x: start, y: 0, width: max(end - start, 0), height: bounds.height)
                : NSRect(x: 0, y: start, width: bounds.width, height: max(end - start, 0))
            start = end + dividerThickness
        }
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        guard bounds.width <= 0 || bounds.height <= 0 else { return layoutPanes() }
        for view in arrangedSubviews { view.frame = NSRect(origin: .zero, size: NSSize(width: max(bounds.width, 0), height: max(bounds.height, 0))) }
    }

    private func edges(_ index: Int) -> (start: CGFloat, end: CGFloat) {
        let frame = arrangedSubviews[index].frame
        return isVertical ? (frame.minX, frame.maxX) : (frame.minY, frame.maxY)
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        minimums.indices.contains(index) ? max(proposed, min(edges(index).start + minimums[index], edges(index).end)) : proposed
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        minimums.indices.contains(index + 1) ? min(proposed, max(edges(index + 1).end - minimums[index + 1] - dividerThickness, edges(index).end)) : proposed
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard dragging, arrangedSubviews.count == ratios.count else { return }
        let sizes = arrangedSubviews.map { Double(isVertical ? $0.frame.width : $0.frame.height) }
        guard sizes.allSatisfy({ $0 > 0 }) else { return }
        ratios = sizes
        onRatios?(sizes)
    }
}
