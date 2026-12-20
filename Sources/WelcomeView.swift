import AppKit

protocol WelcomeDelegate: AnyObject {
    func welcomeOpenFile()
    func welcomeClone()
    func welcomeOpen(_ project: Project)
}

extension NSTextField {
    static func singleLine(_ text: String, font: NSFont, color: NSColor = .labelColor, truncation: NSLineBreakMode = .byTruncatingTail) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = truncation
        label.maximumNumberOfLines = 1
        label.cell?.wraps = false
        label.cell?.usesSingleLineMode = true
        label.cell?.truncatesLastVisibleLine = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        return label
    }
}

class HoverCard: NSView, HoverRefreshing {
    private(set) var hovered = false

    var pointerInside: Bool {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor,
              window.frame.contains(NSEvent.mouseLocation) else { return false }
        let point = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        return bounds.contains(point) && visibleRect.contains(point)
    }

    func hoverChanged() { needsDisplay = true }

    func setHovered(_ inside: Bool) {
        guard inside != hovered else { return }
        hovered = inside
        hoverChanged()
    }

    func refreshHover() { setHovered(pointerInside) }
}

final class ProjectRow: HoverCard {
    static let height: CGFloat = 84
    let project: Project
    var onOpen: (() -> Void)?
    var onRemove: (() -> Void)?
    var onRename: (() -> Void)?
    var onTogglePin: (() -> Void)?
    var onMove: ((Int) -> Void)?
    private let badge = NSTextField(labelWithString: "")
    private var buttons: [NSButton] = []
    private let missing: Bool

    init(project: Project) {
        self.project = project
        missing = !FileManager.default.fileExists(atPath: project.path)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = project.path

        badge.stringValue = String(project.name.trimmingCharacters(in: .whitespaces).first ?? "?").uppercased()
        badge.font = .systemFont(ofSize: 15, weight: .bold)
        badge.alignment = .center
        badge.textColor = .white
        badge.translatesAutoresizingMaskIntoConstraints = false
        let badgeBack = NSView()
        badgeBack.wantsLayer = true
        badgeBack.layer?.cornerRadius = 8
        badgeBack.translatesAutoresizingMaskIntoConstraints = false
        badgeBack.addSubview(badge)

        let name = NSTextField.singleLine(project.name, font: .systemFont(ofSize: 13, weight: .semibold))
        let path = NSTextField.singleLine((project.path as NSString).abbreviatingWithTildeInPath, font: .systemFont(ofSize: 11),
                                          color: missing ? .systemRed : .secondaryLabelColor, truncation: .byTruncatingMiddle)

        let gear = Self.button("gearshape", "設定", self, #selector(gearClicked(_:)))
        let reveal = Self.button("folder", "Finderで表示", self, #selector(revealItem))
        let rename = Self.button("pencil", "名称変更", self, #selector(renameItem))
        reveal.isEnabled = !missing
        let isPinned = ProjectStore.isPinned(project)
        let pin = Self.button(isPinned ? "pin.fill" : "pin", isPinned ? "ピン留めを外す" : "ピン留め", self, #selector(togglePinItem))
        buttons = [pin, reveal, rename, gear]
        let actions = NSStackView(views: buttons)
        actions.orientation = .horizontal
        actions.spacing = 4
        actions.translatesAutoresizingMaskIntoConstraints = false

        [badgeBack, name, path, actions].forEach(addSubview)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            badgeBack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            badgeBack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            badgeBack.widthAnchor.constraint(equalToConstant: 32),
            badgeBack.heightAnchor.constraint(equalToConstant: 32),
            badge.centerXAnchor.constraint(equalTo: badgeBack.centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: badgeBack.centerYAnchor),
            name.leadingAnchor.constraint(equalTo: badgeBack.trailingAnchor, constant: 10),
            name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 15),
            path.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            path.trailingAnchor.constraint(equalTo: name.trailingAnchor),
            path.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2),
            actions.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            actions.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        badgeBack.layer?.backgroundColor = Self.badgeColor(for: project.name).cgColor
        applyAccent()
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func button(_ symbol: String, _ title: String, _ target: AnyObject, _ action: Selector) -> NSButton {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)!
            .withSymbolConfiguration(config)!, target: target, action: action)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return button
    }

    private static func badgeColor(for name: String) -> NSColor {
        let hues: [CGFloat] = [0.02, 0.08, 0.13, 0.33, 0.47, 0.55, 0.62, 0.72, 0.83, 0.92]
        let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return NSColor(calibratedHue: hues[sum % hues.count], saturation: 0.55, brightness: 0.78, alpha: 1)
    }

    func applyAccent() {
        let tint = Settings.accent ?? .secondaryLabelColor
        for button in buttons { button.contentTintColor = button.isEnabled ? tint : .tertiaryLabelColor }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 4), xRadius: 10, yRadius: 10)
        let base = ButtonHover.tint(for: self)
        (hovered ? (Settings.accent?.withAlphaComponent(0.16) ?? base.withAlphaComponent(0.09)) : base.withAlphaComponent(0.04)).setFill()
        card.fill()
        (hovered ? (Settings.accent?.withAlphaComponent(0.55) ?? base.withAlphaComponent(0.18)) : base.withAlphaComponent(0.08)).setStroke()
        card.lineWidth = 1
        card.stroke()
    }

    @objc private func gearClicked(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: "開く", action: #selector(openItem), keyEquivalent: "").target = self
        menu.addItem(withTitle: "名前を変更…", action: #selector(renameItem), keyEquivalent: "").target = self
        menu.addItem(withTitle: ProjectStore.isPinned(project) ? "ピン留めを外す" : "ピン留め", action: #selector(togglePinItem), keyEquivalent: "").target = self
        menu.addItem(withTitle: "上へ移動", action: #selector(moveProjectUp), keyEquivalent: "").target = self
        menu.addItem(withTitle: "下へ移動", action: #selector(moveProjectDown), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Finderで表示", action: missing ? nil : #selector(revealItem), keyEquivalent: "").target = self
        menu.addItem(withTitle: "パスをコピー", action: #selector(copyPath), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "一覧から削除", action: #selector(removeItem), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func openItem() { onOpen?() }
    @objc private func renameItem() { onRename?() }
    @objc private func removeItem() { onRemove?() }
    @objc private func togglePinItem() { onTogglePin?() }
    @objc private func moveProjectUp() { onMove?(-1) }
    @objc private func moveProjectDown() { onMove?(1) }
    @objc private func revealItem() { NSWorkspace.shared.activateFileViewerSelecting([project.url]) }

    @objc private func copyPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(project.path, forType: .string)
    }
}

final class WelcomeAction: HoverCard {
    private let icon = NSImageView()
    private let label: NSTextField
    private let symbol: String
    private let handler: () -> Void

    init(symbol: String, title: String, handler: @escaping () -> Void) {
        self.symbol = symbol
        self.handler = handler
        label = .singleLine(title, font: .systemFont(ofSize: 12, weight: .medium), color: .secondaryLabelColor)
        label.alignment = .center
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = title
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 30, weight: .regular))
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(label)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 132),
            heightAnchor.constraint(equalToConstant: 112),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -12),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])
        applyAccent()
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyAccent() {
        icon.contentTintColor = Settings.accent ?? .labelColor
        label.textColor = hovered ? .labelColor : .secondaryLabelColor
        needsDisplay = true
    }

    override func hoverChanged() {
        super.hoverChanged()
        label.textColor = hovered ? .labelColor : .secondaryLabelColor
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { handler() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14)
        let base = ButtonHover.tint(for: self)
        let accent = Settings.accent ?? Settings.themeAccent
        (hovered ? accent.withAlphaComponent(0.14) : base.withAlphaComponent(0.04)).setFill()
        card.fill()
        (hovered ? accent.withAlphaComponent(0.6) : base.withAlphaComponent(0.1)).setStroke()
        card.lineWidth = 1
        card.stroke()
    }
}

final class WelcomeBackdrop: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let accent = Settings.accent ?? Settings.themeAccent
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let center = NSPoint(x: bounds.midX, y: bounds.midY + 70)
        let glow = NSGradient(colors: [accent.withAlphaComponent(dark ? 0.22 : 0.14), accent.withAlphaComponent(0)])
        glow?.draw(fromCenter: center, radius: 0, toCenter: center, radius: max(bounds.width, bounds.height) * 0.55, options: [])
        let dot = ButtonHover.tint(for: self).withAlphaComponent(dark ? 0.07 : 0.06)
        dot.setFill()
        let step: CGFloat = 22
        var y = bounds.minY + step / 2
        while y < bounds.maxY {
            var x = bounds.minX + step / 2
            while x < bounds.maxX {
                NSRect(x: x, y: y, width: 1.5, height: 1.5).fill()
                x += step
            }
            y += step
        }
    }
}

final class WelcomeViewController: NSViewController {
    weak var delegate: WelcomeDelegate?
    private let list = NSStackView()
    private let sidebar = NSView()
    private let sidebarEffect = NSVisualEffectView()
    private let titleBack = NSView()
    private let sidebarBack = NSView()
    private let backdrop = WelcomeBackdrop()
    private let countLabel = NSTextField(labelWithString: "")
    private var actions: [WelcomeAction] = []
    private var hoverMonitor: Any?
    private static let parentKey = "Welcome.NewProjectParent"

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 620))

        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebarEffect.material = .sidebar
        sidebarEffect.blendingMode = .behindWindow
        sidebarEffect.translatesAutoresizingMaskIntoConstraints = false
        titleBack.translatesAutoresizingMaskIntoConstraints = false

        let header = NSTextField(labelWithString: "プロジェクト")
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        header.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0
        list.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        list.translatesAutoresizingMaskIntoConstraints = false
        let clip = FlippedView()
        clip.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(list)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.documentView = clip
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(listScrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        sidebarBack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarEffect)
        sidebar.addSubview(sidebarBack)
        sidebar.addSubview(header)
        sidebar.addSubview(countLabel)
        sidebar.addSubview(scroll)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        backdrop.translatesAutoresizingMaskIntoConstraints = false

        let logo = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.widthAnchor.constraint(equalToConstant: 84).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 84).isActive = true

        let title = NSTextField(labelWithString: appName)
        title.font = .systemFont(ofSize: 34, weight: .bold)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let subtitle = NSTextField(labelWithString: version.map { "v\($0)" } ?? "")
        subtitle.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        subtitle.textColor = .tertiaryLabelColor
        let heading = NSStackView(views: [logo, title, subtitle])
        heading.orientation = .vertical
        heading.spacing = 8
        heading.setCustomSpacing(14, after: logo)

        actions = [
            WelcomeAction(symbol: "plus.square.on.square", title: "新規作成") { [weak self] in self?.newProject() },
            WelcomeAction(symbol: "folder", title: "ファイルを開く") { [weak self] in self?.delegate?.welcomeOpenFile() },
            WelcomeAction(symbol: "arrow.down.doc", title: "GitHubからクローン") { [weak self] in self?.delegate?.welcomeClone() },
        ]
        let row = NSStackView(views: actions)
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 18

        let hint = NSTextField(labelWithString: "左のプロジェクトをクリックで開く・⌘O でファイルやフォルダを開く")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let center = NSStackView(views: [heading, row, hint])
        center.orientation = .vertical
        center.spacing = 44
        center.setCustomSpacing(28, after: row)
        center.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(backdrop)
        root.addSubview(sidebar)
        root.addSubview(separator)
        root.addSubview(center)
        root.addSubview(titleBack)
        let top = root.safeAreaLayoutGuide.topAnchor

        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: top),
            sidebarEffect.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarEffect.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarEffect.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sidebarEffect.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            titleBack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            titleBack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            titleBack.topAnchor.constraint(equalTo: root.topAnchor),
            titleBack.bottomAnchor.constraint(equalTo: top),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 300),
            sidebarBack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarBack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarBack.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sidebarBack.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            separator.topAnchor.constraint(equalTo: top),
            separator.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 20),
            header.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 14),
            countLabel.firstBaselineAnchor.constraint(equalTo: header.firstBaselineAnchor),
            countLabel.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -20),
            scroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            clip.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            clip.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            clip.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            list.topAnchor.constraint(equalTo: clip.topAnchor),
            list.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: separator.trailingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: top),
            backdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            center.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
            center.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            center.leadingAnchor.constraint(greaterThanOrEqualTo: backdrop.leadingAnchor, constant: 24),
            center.trailingAnchor.constraint(lessThanOrEqualTo: backdrop.trailingAnchor, constant: -24),
            hint.widthAnchor.constraint(lessThanOrEqualTo: backdrop.widthAnchor, constant: -48),
        ])

        root.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                            owner: self))
        view = root
        reload()
        applyColors()
        NotificationCenter.default.addObserver(self, selector: #selector(applyColors), name: .settingsChanged, object: nil)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        applyColors()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.acceptsMouseMovedEvents = true
        if hoverMonitor == nil {
            hoverMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .scrollWheel, .leftMouseUp, .leftMouseDragged]) { [weak self] event in
                self?.updateHover()
                return event
            }
        }
        updateHover()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if let hoverMonitor { NSEvent.removeMonitor(hoverMonitor) }
        hoverMonitor = nil
        hoverCards.forEach { $0.setHovered(false) }
    }

    override func mouseMoved(with event: NSEvent) { updateHover() }
    override func mouseEntered(with event: NSEvent) { updateHover() }
    override func mouseExited(with event: NSEvent) { hoverCards.forEach { $0.setHovered(false) } }

    private var hoverCards: [HoverCard] { list.arrangedSubviews.compactMap { $0 as? HoverCard } + actions }

    private func updateHover() {
        let cards = hoverCards
        let target = cards.first { $0.pointerInside }
        cards.forEach { $0.setHovered($0 === target) }
    }

    @objc private func applyColors() {
        if let window = view.window {
            let clear = Settings.isTranslucent(.bigTab) || Settings.isTranslucent(.feed)
            window.isOpaque = !clear
            window.backgroundColor = clear ? .clear : (Settings.surfaceColor(.bigTab) ?? .windowBackgroundColor)
            window.appearance = Settings.surfaceColor(.bigTab).map { NSAppearance(named: $0.isDark ? .darkAqua : .aqua)! }
            window.invalidateShadow()
        }
        titleBack.paint(.bigTab)
        view.paintAppearance(.feed)
        backdrop.paint(.feed)
        sidebarBack.paint(.feed)
        sidebarEffect.isHidden = Settings.surfaceColor(.feed) != nil || Settings.isTranslucent(.feed)
        sidebar.appearance = sidebarBack.appearance ?? view.appearance
        backdrop.needsDisplay = true
        actions.forEach { $0.applyAccent() }
        list.arrangedSubviews.compactMap { $0 as? ProjectRow }.forEach { $0.applyAccent() }
    }

    @objc private func listScrolled() {
        updateHover()
        DispatchQueue.main.async { [weak self] in self?.updateHover() }
    }

    func reload() {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let projects = ProjectStore.ordered
        countLabel.stringValue = projects.isEmpty ? "" : "\(projects.count)"
        if projects.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: "プロジェクトなし\n右の「新規作成」か「ファイルを開く」から追加できます")
            empty.textColor = .tertiaryLabelColor
            empty.font = .systemFont(ofSize: 12)
            let wrap = NSStackView(views: [empty])
            wrap.edgeInsets = NSEdgeInsets(top: 8, left: 20, bottom: 8, right: 20)
            list.addArrangedSubview(wrap)
            wrap.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            return
        }
        for project in projects {
            let row = ProjectRow(project: project)
            row.onOpen = { [weak self] in self?.delegate?.welcomeOpen(project) }
            row.onRemove = { [weak self] in self?.confirmRemove(project) }
            row.onRename = { [weak self] in self?.rename(project) }
            row.onTogglePin = { [weak self] in
                ProjectStore.togglePin(project)
                self?.reload()
            }
            row.onMove = { [weak self] offset in
                ProjectStore.move(project, by: offset)
                self?.reload()
            }
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        DispatchQueue.main.async { [weak self] in self?.updateHover() }
    }

    private func confirmRemove(_ project: Project) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "「\(project.name)」を一覧から削除しますか？"
        alert.informativeText = "ファイル自体は削除されません。"
        alert.addButton(withTitle: "削除")
        alert.addButton(withTitle: "キャンセル")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            ProjectStore.remove(project)
            self?.reload()
        }
    }

    private func rename(_ project: Project) {
        guard let window = view.window else { return }
        let field = NSTextField(string: project.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        let alert = NSAlert()
        alert.messageText = "プロジェクト名を変更"
        alert.informativeText = "一覧に表示する名前を変えます。フォルダの名前は変わりません。"
        alert.accessoryView = field
        alert.addButton(withTitle: "変更")
        alert.addButton(withTitle: "キャンセル")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard response == .alertFirstButtonReturn, !name.isEmpty else { return }
            ProjectStore.rename(project, to: name)
            self?.reload()
        }
    }

    private var defaultParent: URL {
        if let saved = UserDefaults.standard.string(forKey: Self.parentKey), FileManager.default.fileExists(atPath: saved) {
            return URL(fileURLWithPath: saved)
        }
        if let recent = ProjectStore.all.first?.url.deletingLastPathComponent(), FileManager.default.fileExists(atPath: recent.path) {
            return recent
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    private func newProject() {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let form = NewProjectForm(parent: defaultParent)
        let alert = NSAlert()
        alert.messageText = "新規プロジェクト"
        alert.informativeText = "名前と保存先を決めて作成します。"
        alert.accessoryView = form
        alert.addButton(withTitle: "作成")
        alert.addButton(withTitle: "キャンセル")
        alert.window.initialFirstResponder = form.nameField
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            switch form.resolve() {
            case .failure(let message):
                let error = NSAlert()
                error.messageText = "プロジェクトを作成できません"
                error.informativeText = message
                error.beginSheetModal(for: window) { _ in self.newProject() }
            case .success(let project):
                UserDefaults.standard.set(form.parent.path, forKey: Self.parentKey)
                ProjectStore.touch(project)
                self.reload()
                self.delegate?.welcomeOpen(project)
            }
        }
    }
}

final class NewProjectForm: NSView, NSTextFieldDelegate {
    enum Outcome {
        case success(Project)
        case failure(String)
    }

    let nameField = NSTextField()
    private(set) var parent: URL
    private let parentLabel = NSTextField.singleLine("", font: .systemFont(ofSize: 12), truncation: .byTruncatingMiddle)
    private let createFolder = NSButton(checkboxWithTitle: "新しいフォルダを作る", target: nil, action: nil)
    private let gitInit = NSButton(checkboxWithTitle: "Git リポジトリを初期化", target: nil, action: nil)
    private let preview = NSTextField.singleLine("", font: .monospacedSystemFont(ofSize: 11, weight: .regular),
                                                 color: .secondaryLabelColor, truncation: .byTruncatingMiddle)

    init(parent: URL) {
        self.parent = parent
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: 150))
        nameField.placeholderString = "my-project"
        nameField.delegate = self
        nameField.translatesAutoresizingMaskIntoConstraints = false
        let choose = NSButton(title: "選択…", target: self, action: #selector(chooseClicked))
        choose.bezelStyle = .rounded
        choose.setContentCompressionResistancePriority(.required, for: .horizontal)
        createFolder.state = .on
        createFolder.target = self
        createFolder.action = #selector(optionChanged)
        gitInit.state = .off
        gitInit.isEnabled = Settings.gitEnabled && FileManager.default.isExecutableFile(atPath: "/usr/bin/git")
        let nameLabel = NSTextField(labelWithString: "名前")
        let placeLabel = NSTextField(labelWithString: "保存先")
        let placeRow = NSStackView(views: [parentLabel, choose])
        placeRow.orientation = .horizontal
        placeRow.spacing = 6
        let grid = NSGridView(views: [
            [nameLabel, nameField],
            [placeLabel, placeRow],
            [NSGridCell.emptyContentView, createFolder],
            [NSGridCell.emptyContentView, gitInit],
            [NSGridCell.emptyContentView, preview],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: topAnchor),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor),
            nameField.widthAnchor.constraint(equalToConstant: 290),
            placeRow.widthAnchor.constraint(equalTo: nameField.widthAnchor),
            preview.widthAnchor.constraint(equalTo: nameField.widthAnchor),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var name: String { nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var destination: URL {
        createFolder.state == .on && !name.isEmpty ? parent.appendingPathComponent(name, isDirectory: true) : parent
    }

    private func refresh() {
        parentLabel.stringValue = (parent.path as NSString).abbreviatingWithTildeInPath
        parentLabel.toolTip = parent.path
        preview.stringValue = "→ " + (destination.path as NSString).abbreviatingWithTildeInPath
        preview.toolTip = destination.path
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    @objc private func optionChanged() { refresh() }

    @objc private func chooseClicked() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = parent
        panel.message = "プロジェクトを置く場所を選択してください"
        panel.prompt = "選択"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        parent = url
        if name.isEmpty { nameField.stringValue = createFolder.state == .on ? "" : url.lastPathComponent }
        refresh()
    }

    func resolve() -> Outcome {
        let folderMode = createFolder.state == .on
        let display = name.isEmpty && !folderMode ? parent.lastPathComponent : name
        guard !display.isEmpty else { return .failure("名前を入力してください。") }
        if folderMode {
            guard !name.hasPrefix("."), name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:")) == nil else {
                return .failure("フォルダ名に「/」「:」や先頭の「.」は使えません。")
            }
        }
        let url = destination
        let manager = FileManager.default
        if folderMode {
            if manager.fileExists(atPath: url.path) { return .failure("「\(url.path)」は既にあります。") }
            do {
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                return .failure(error.localizedDescription)
            }
        } else if !manager.fileExists(atPath: url.path) {
            return .failure("「\(url.path)」が見つかりません。")
        }
        if gitInit.state == .on, gitInit.isEnabled { _ = Git.run(["init"], in: url) }
        return .success(Project(name: display, path: url.path))
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
