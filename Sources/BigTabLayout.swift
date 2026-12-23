import AppKit

enum BigTabPlacement: String, CaseIterable {
    case upper = "BigTab.Order.Upper"
    case lower = "BigTab.Order.Lower"
    case top = "BigTab.Order.Top"

    var isLeft: Bool { self != .top }
    var orientation: NSUserInterfaceLayoutOrientation { isLeft ? .vertical : .horizontal }

    var buttonSide: CGFloat {
        isLeft ? max(Settings.bigTabWidth - 10, 22) : min(max(Settings.bigTabHeight - 10, 14), 30)
    }

    var iconSize: CGFloat { isLeft ? Settings.bigTabIconSize : min(15, buttonSide * 0.7) }
}

struct BigTabLayout: Equatable {
    static let leftFeedKey = "BigTab.FeedsLeft"
    static let changed = Notification.Name("FlareStackIDE.bigTabsChanged")

    private(set) var order: [BigTabPlacement: [String]]
    private(set) var leftFeeds: Set<String>

    init(_ defaults: UserDefaults = .standard) {
        var seen = Set<String>()
        order = [:]
        for place in [BigTabPlacement.top, .upper, .lower] {
            let saved = defaults.array(forKey: place.rawValue)?.compactMap { $0 as? String } ?? []
            order[place] = saved.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && seen.insert($0).inserted }
        }
        leftFeeds = Set(defaults.array(forKey: Self.leftFeedKey)?.compactMap { $0 as? String } ?? [])
    }

    func placement(_ id: String) -> BigTabPlacement? { BigTabPlacement.allCases.first { order[$0]?.contains(id) == true } }

    func index(of id: String, among current: [String], in place: BigTabPlacement) -> Int {
        let saved = order[place] ?? []
        guard let mine = saved.firstIndex(of: id) else {
            if place == .top, !Self.builtinTop.contains(id) { return current.firstIndex { Self.builtinTop.contains($0) } ?? current.count }
            return place == .lower && !Self.builtinLeft.contains(id) ? 0 : current.count
        }
        return current.firstIndex { saved.firstIndex(of: $0).map { $0 > mine } ?? (place != .top || $0 == "top.gear") } ?? current.count
    }

    mutating func record(_ current: [BigTabPlacement: [String]]) {
        let present = Set(current.values.joined())
        for place in BigTabPlacement.allCases {
            var list = current[place] ?? []
            var previous: String?
            for id in order[place] ?? [] {
                if !present.contains(id) { list.insert(id, at: previous.flatMap(list.firstIndex).map { $0 + 1 } ?? 0) }
                if list.contains(id) { previous = id }
            }
            order[place] = list
        }
    }

    mutating func rememberFeed(_ id: String, left: Bool) {
        if left { leftFeeds.insert(id) } else { leftFeeds.remove(id) }
    }

    func save(_ defaults: UserDefaults = .standard) {
        order.forEach { defaults.set($0.value, forKey: $0.key.rawValue) }
        defaults.set(leftFeeds.sorted(), forKey: Self.leftFeedKey)
    }

    static func reset(_ defaults: UserDefaults = .standard) {
        (BigTabPlacement.allCases.map(\.rawValue) + [leftFeedKey]).forEach { defaults.removeObject(forKey: $0) }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    private static let builtinTop: Set<String> = ["top.cloud", "top.search", "top.gear"]
    private static let builtinLeft: Set<String> = ["folder", "plugin", "terminal", "git"]

    static func overflow(_ items: [(id: String, length: CGFloat)], spacing: CGFloat, available: CGFloat, more: CGFloat, keep: Set<String>) -> Set<String> {
        var total = items.reduce(0) { $0 + $1.length } + spacing * CGFloat(max(items.count - 1, 0))
        guard total > available else { return [] }
        total += more + spacing
        var hidden = Set<String>()
        for item in items where total > available && !keep.contains(item.id) {
            hidden.insert(item.id)
            total -= item.length + spacing
        }
        return hidden
    }
}

struct BigTabItem {
    let view: NSView
    let id: String
    let home: BigTabPlacement
}

extension EditorWindowController {
    func bigTabStack(_ place: BigTabPlacement) -> NSStackView {
        switch place {
        case .upper: return upperColumn
        case .lower: return lowerColumn
        case .top: return topButtons
        }
    }

    func bigTabPlacement(of view: NSView) -> BigTabPlacement? {
        BigTabPlacement.allCases.first { place in
            let items = bigTabStack(place).arrangedSubviews
            return sequence(first: view, next: { $0.superview }).contains { items.contains($0) }
        }
    }

    private func bigTabIDs(_ place: BigTabPlacement) -> [String] { bigTabStack(place).arrangedSubviews.compactMap { $0.identifier?.rawValue } }

    func placeBigTab(_ view: NSView, id: String, home: BigTabPlacement) {
        view.identifier = NSUserInterfaceItemIdentifier(id)
        if let tip = view.toolTip { view.setAccessibilityLabel(tip) }
        bigTabItems.removeAll { $0.view === view }
        bigTabItems.append(BigTabItem(view: view, id: id, home: home))
        insertBigTab(bigTabItems[bigTabItems.count - 1], BigTabLayout())
        AccentTint.apply(to: view, previous: nil)
        layoutBigTabs()
    }

    private func insertBigTab(_ item: BigTabItem, _ layout: BigTabLayout) {
        let place = layout.placement(item.id) ?? item.home
        bigTabStack(place).insertArrangedSubview(item.view, at: layout.index(of: item.id, among: bigTabIDs(place), in: place))
        fitBigTab(item.view, place)
    }

    @objc func arrangeBigTabs() {
        pruneBigTabs()
        let layout = BigTabLayout()
        for item in bigTabItems {
            (item.view.superview as? NSStackView)?.removeArrangedSubview(item.view)
            item.view.removeFromSuperview()
        }
        bigTabItems.forEach { insertBigTab($0, layout) }
        layoutBigTabs()
        settleFeeds()
    }

    private func pruneBigTabs() { bigTabItems.removeAll { item in !BigTabPlacement.allCases.contains { bigTabStack($0).arrangedSubviews.contains(item.view) } } }

    func fitBigTab(_ view: NSView, _ place: BigTabPlacement) {
        if let stack = view as? NSStackView, stack.orientation != place.orientation {
            stack.orientation = place.orientation
        }
        if let button = view as? ToolStripButton {
            button.placement = place
        } else if let button = view as? NSButton {
            let side = "bigTab.side"
            button.removeConstraints(button.constraints.filter { $0.identifier == side })
            button.image = button.image?.withSymbolConfiguration(.init(pointSize: place.iconSize, weight: .regular))
            guard place.isLeft else { return }
            button.translatesAutoresizingMaskIntoConstraints = false
            for constraint in [button.widthAnchor.constraint(equalToConstant: place.buttonSide), button.heightAnchor.constraint(equalToConstant: place.buttonSide)] {
                constraint.identifier = side
                constraint.isActive = true
            }
        }
    }

    func resizeBigTabs() {
        for place in BigTabPlacement.allCases { bigTabStack(place).arrangedSubviews.forEach { fitBigTab($0, place) } }
        layoutBigTabs()
    }

    @objc func layoutBigTabs() {
        guard let content = window?.contentView else { return }
        pruneBigTabs()
        let wanted = { [bigTabHidden] (view: NSView) in !view.isHidden || bigTabHidden.contains { $0 === view } }
        func measure(_ place: BigTabPlacement) -> [(id: String, length: CGFloat)] {
            bigTabStack(place).arrangedSubviews.filter(wanted).map { view in
                let size = view.fittingSize
                return (view.identifier?.rawValue ?? "", place.isLeft ? size.height : size.width)
            }
        }
        var keep: Set<String> = ["top.gear"]
        if let id = bigTabDrag?.view.identifier?.rawValue { keep.insert(id) }
        let height = content.bounds.height - Settings.bigTabHeight - 17
        let left = BigTabLayout.overflow(measure(.upper).reversed() + measure(.lower), spacing: upperColumn.spacing, available: height - 8, more: BigTabPlacement.lower.buttonSide, keep: keep)
        let top = BigTabLayout.overflow(measure(.top), spacing: topButtons.spacing, available: content.bounds.width - Self.trafficLightInset - 44 - Self.titleReserve, more: 20, keep: keep)
        let hidden = BigTabPlacement.allCases.flatMap { place in
            bigTabStack(place).arrangedSubviews.filter { wanted($0) && (place.isLeft ? left : top).contains($0.identifier?.rawValue ?? "") }
        }
        for view in bigTabHidden where !hidden.contains(where: { $0 === view }) { view.isHidden = false }
        for view in hidden where !view.isHidden { view.isHidden = true }
        bigTabHidden = hidden
        for (button, isEmpty, place) in [(leftMoreButton, left.isEmpty, BigTabPlacement.lower), (topMoreButton, top.isEmpty, .top)] {
            if button.isHidden != isEmpty { button.isHidden = isEmpty }
            fitBigTab(button, place)
        }
    }

    static let titleReserve: CGFloat = 220

    func setUpBigTabs() {
        for button in [leftMoreButton, topMoreButton] {
            button.image = Self.cloudImage("ellipsis")
            button.isBordered = false
            button.toolTip = "隠れているボタン"
            button.setAccessibilityLabel("隠れているボタン")
            button.target = self
            button.action = #selector(moreClicked(_:))
            button.isHidden = true
        }
        NotificationCenter.default.addObserver(self, selector: #selector(arrangeBigTabs), name: BigTabLayout.changed, object: nil)
    }

    func watchBigTabs(_ content: NSView) {
        content.postsFrameChangedNotifications = true
        topButtons.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(contentResized), name: NSView.frameDidChangeNotification, object: content)
        NotificationCenter.default.addObserver(self, selector: #selector(topResized), name: NSView.frameDidChangeNotification, object: topButtons)
    }

    @objc private func contentResized() {
        bigTabDrag?.cancel()
        layoutBigTabs()
    }

    @objc private func topResized() { DispatchQueue.main.async { [weak self] in self?.layoutBigTabs() } }

    func hiddenBigTabButtons(left: Bool) -> [NSButton] {
        func find(_ view: NSView) -> [NSButton] {
            if let button = view as? NSButton { return [button] }
            return view.subviews.filter { !$0.isHidden }.flatMap(find)
        }
        return bigTabHidden.filter { bigTabPlacement(of: $0)?.isLeft == left }.flatMap(find)
    }

    @objc private func moreClicked(_ sender: NSButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for button in hiddenBigTabButtons(left: sender === leftMoreButton) {
            let item = NSMenuItem(title: button.toolTip ?? "", action: #selector(moreChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = button
            item.image = button.image
            item.isEnabled = button.isEnabled
            item.state = (button as? ToolStripButton)?.active == true ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func moreChosen(_ sender: NSMenuItem) { (sender.representedObject as? NSButton).map(Self.press) }

    static func press(_ button: NSButton) {
        if button.isHiddenOrHasHiddenAncestor {
            if button.isEnabled { button.sendAction(button.action, to: button.target) }
        } else {
            button.performClick(nil)
        }
    }

    var stripButtons: [ToolStripButton] { BigTabPlacement.allCases.flatMap { bigTabStack($0).arrangedSubviews }.compactMap { $0 as? ToolStripButton } }

    var bigTabCommands: [PaletteCommand] {
        BigTabPlacement.allCases.flatMap { place in
            bigTabStack(place).arrangedSubviews.compactMap { view -> PaletteCommand? in
                func find(_ view: NSView) -> NSButton? { (view as? NSButton) ?? view.subviews.lazy.compactMap(find).first }
                guard let button = find(view), let tip = button.toolTip ?? view.toolTip, !tip.isEmpty else { return nil }
                return PaletteCommand(id: (button is ToolStripButton ? "strip." : "top.") + tip, title: tip, detail: place.isLeft ? "アイコン列" : "上のバー") { [weak button] in button.map(Self.press) }
            }
        }
    }

    func dragBigTab(_ event: NSEvent) -> Bool {
        guard event.window === window, event.modifierFlags.contains(.command), let window,
              let frame = window.contentView?.superview,
              let hit = window.contentView?.hitTest(frame.convert(event.locationInWindow, from: nil)),
              let item = sequence(first: hit, next: { $0.superview }).first(where: { view in
                  BigTabPlacement.allCases.contains { view.superview === bigTabStack($0) }
              }) else { return false }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            if bigTabDrag == nil {
                guard hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) > 3 else { continue }
                bigTabDrag = BigTabDrag(item, event: event, editor: self)
            }
            bigTabDrag?.drag(next)
        }
        bigTabDrag?.end()
        bigTabDrag = nil
        return true
    }

    func bigTabZone(_ stack: NSStackView) -> NSRect {
        let own = stack.convert(stack.bounds, to: nil)
        guard let bar = (stack === topButtons ? topButtons.superview?.superview : strip) else { return own }
        let frame = bar.convert(bar.bounds, to: nil)
        return stack === topButtons ? frame : NSRect(x: frame.minX, y: own.minY, width: frame.width, height: own.height)
    }

    func saveBigTabs() {
        var layout = BigTabLayout()
        let before = layout
        layout.record(Dictionary(uniqueKeysWithValues: BigTabPlacement.allCases.map { ($0, bigTabIDs($0)) }))
        for item in bigTabItems {
            guard let place = bigTabPlacement(of: item.view) else { continue }
            let last = before.placement(item.id) ?? item.home
            if place == .top, last != .top { layout.rememberFeed(item.id, left: last == .upper) }
        }
        layout.save()
        NotificationCenter.default.post(name: BigTabLayout.changed, object: nil)
    }

    func feedOnLeft(_ button: NSView) -> Bool {
        guard let place = bigTabPlacement(of: button) else { return false }
        if place != .top { return place == .upper }
        let layout = BigTabLayout()
        guard let item = bigTabItems.first(where: { button.isDescendant(of: $0.view) }) else { return false }
        return layout.leftFeeds.contains(item.id)
    }
}

final class BigTabDrag {
    let view: NSView
    private weak var editor: EditorWindowController?
    private let origin: (stack: NSStackView, index: Int)
    private let reorder: DragReorder
    private var over = false

    init?(_ view: NSView, event: NSEvent, editor: EditorWindowController) {
        guard let stack = view.superview as? NSStackView, let index = stack.arrangedSubviews.firstIndex(of: view),
              let reorder = DragReorder(view: view, event: event, peers: BigTabPlacement.allCases.map(editor.bigTabStack), zone: { [weak editor] in editor?.bigTabZone($0) ?? .zero }) else { return nil }
        self.view = view
        self.editor = editor
        self.reorder = reorder
        origin = (stack, index)
        reorder.onTransfer = { [weak editor, weak view] stack in
            guard let editor, let view, let place = BigTabPlacement.allCases.first(where: { editor.bigTabStack($0) === stack }) else { return }
            editor.fitBigTab(view, place)
        }
    }

    func drag(_ event: NSEvent) { if !over { reorder.drag(event) } }

    func end() {
        guard !over else { return }
        over = true
        reorder.end()
        editor?.saveBigTabs()
    }

    func cancel() {
        guard !over else { return }
        over = true
        (view.superview as? NSStackView)?.removeArrangedSubview(view)
        view.removeFromSuperview()
        origin.stack.insertArrangedSubview(view, at: min(origin.index, origin.stack.arrangedSubviews.count))
        if let editor, let place = editor.bigTabPlacement(of: view) { editor.fitBigTab(view, place) }
        reorder.cancel()
    }
}
