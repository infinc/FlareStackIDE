import AppKit
@testable import FlareStackIDE

final class ToolchainView: NSView {
    private struct Row {
        let title: String
        var spec: ToolSpec?
        var language: LSPServerSpec?
        var candidates: [String] = []
        var key: String { language.map { "server.\($0.id)" } ?? "runtime.\(title)" }
    }

    private let summary = NSTextField(labelWithString: "")
    private let updateAll = NSButton(title: "すべて更新", target: nil, action: nil)
    private let list = NSStackView()
    private var external: [String: String] = [:]
    private var manager: ToolManager { LSPTools.manager }

    private var languageRows: [Row] {
        ["python", "typescript", "swift", "rust", "go", "clang", "ruby", "php", "shell", "lua"].compactMap { id in
            LSPLanguage.servers[id].map { Row(title: $0.name, spec: manager.registry.tool(server: id), language: $0) }
        }
    }

    private var runtimeRows: [Row] {
        manager.registry.tools.filter { $0.kind == "runtime" }.map { tool in
            Row(title: tool.name, spec: tool, candidates: [tool.id == "python" ? "python3" : tool.id])
        }
    }

    init() {
        super.init(frame: .zero)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 6
        list.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 12, right: 12)
        list.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedToolView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(list)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = document
        let header = NSStackView(views: [summary, NSView(), updateAll])
        header.translatesAutoresizingMaskIntoConstraints = false
        header.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 0, right: 12)
        updateAll.target = self
        updateAll.action = #selector(updateAllClicked)
        updateAll.bezelStyle = .rounded
        updateAll.controlSize = .small
        summary.textColor = .secondaryLabelColor
        addSubview(header)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            list.topAnchor.constraint(equalTo: document.topAnchor),
            list.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: ToolManager.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    func refresh() {
        reload()
        detect()
    }

    private func detect() {
        let rows = languageRows + runtimeRows
        let root = manager.root
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found: [String: String] = [:]
            for row in rows {
                let commands = row.language?.candidates.map { $0 } ?? row.candidates.map { [$0] }
                for command in commands {
                    let path = command[0] == "xcrun"
                        ? LoginShell.run("/usr/bin/xcrun", ["-f", command[1]])
                        : ToolDetector.external([command[0]], excluding: root, find: LoginShell.which)
                    if let path {
                        found[row.key] = path
                        break
                    }
                }
            }
            DispatchQueue.main.async {
                self?.external = found
                self?.reload()
            }
        }
    }

    @objc private func reload() {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        addSection("LANGUAGE SERVERS", languageRows)
        let runtimes = runtimeRows
        addSection("RUNTIMES", runtimes)
        let installed = manager.records()
        let count = runtimes.filter { $0.spec.map { installed[$0.id] != nil } ?? false }.count
        summary.stringValue = "導入済み \(count) / \(runtimes.count)"
        updateAll.isHidden = !manager.registry.tools.contains { if case .outdated = manager.state($0.id) { return true } else { return false } }
    }

    private func addSection(_ title: String, _ rows: [Row]) {
        let header = NSTextField(labelWithString: title)
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        list.addArrangedSubview(header)
        rows.forEach { list.addArrangedSubview(view(for: $0)) }
    }

    private func view(for row: Row) -> NSView {
        let name = NSTextField(labelWithString: row.title)
        name.widthAnchor.constraint(equalToConstant: 190).isActive = true
        let version = NSTextField(labelWithString: "")
        version.textColor = .secondaryLabelColor
        version.widthAnchor.constraint(equalToConstant: 90).isActive = true
        let status = NSTextField(labelWithString: "")
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.widthAnchor.constraint(equalToConstant: 260).isActive = true
        var buttons: [NSView] = []
        let found = external[row.key]
        guard let spec = row.spec else {
            status.stringValue = found.map { "外部導入 \($0)" } ?? "未導入"
            status.toolTip = found
            if found == nil, let language = row.language {
                buttons.append(button("インストール") { LSPHub.installServer(language, id: "") })
            }
            return stack([name, version, status] + buttons)
        }
        version.stringValue = spec.version
        let managed = manager.records()[spec.id] != nil
        switch manager.state(spec.id) {
        case .notInstalled:
            status.stringValue = found.map { "外部導入 \($0)" } ?? "未導入"
            status.toolTip = found
            buttons.append(button("インストール") { LSPTools.install(spec.id) })
        case .installing(let fraction):
            status.stringValue = "インストール中 \(fraction.map { "\(Int($0 * 100))%" } ?? "")"
            buttons.append(button("キャンセル") { LSPTools.manager.cancel(spec.id) })
        case .updating(let fraction):
            status.stringValue = "更新中 \(fraction.map { "\(Int($0 * 100))%" } ?? "")"
            buttons.append(button("キャンセル") { LSPTools.manager.cancel(spec.id) })
        case .installed(let current):
            version.stringValue = current
            status.stringValue = "IDE 管理"
        case .outdated(let current):
            version.stringValue = current
            status.stringValue = "更新可能（\(spec.version)）"
            buttons.append(button("更新") { LSPTools.install(spec.id) })
        case .uninstalling:
            status.stringValue = "削除中"
        case .failed(let message):
            status.stringValue = "失敗"
            status.toolTip = message
            buttons.append(button("再試行") { LSPTools.install(spec.id) })
        }
        let menu = button("管理") {}
        menu.handler = { [weak self, weak menu] in
            guard let self, let menu else { return }
            self.showMenu(spec, managed: managed, below: menu)
        }
        buttons.append(menu)
        return stack([name, version, status] + buttons)
    }

    private func stack(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.spacing = 8
        return stack
    }

    private func button(_ title: String, _ handler: @escaping () -> Void) -> ToolButton {
        let button = ToolButton(title: title, target: nil, action: nil)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.handler = handler
        button.target = button
        button.action = #selector(ToolButton.run)
        return button
    }

    private func showMenu(_ spec: ToolSpec, managed: Bool, below view: NSView) {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "詳細") { [weak self] in self?.showDetail(spec) })
        if managed { menu.addItem(ClosureMenuItem(title: "アンインストール…") { LSPTools.uninstall(spec) }) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + 4), in: view)
    }

    private func showDetail(_ spec: ToolSpec) {
        let record = manager.records()[spec.id]
        let path = record.map { manager.folder($0).path } ?? manager.root.appendingPathComponent(spec.id).path
        var lines = ["インストール先: \(path)", "版: \(record?.version ?? spec.version)", "配布元: \(spec.source)",
                     "依存: \((spec.requires ?? []).joined(separator: ", "))"]
        if let log = manager.log(spec.id), !log.isEmpty {
            lines.append("ログ:\n\(log.split(separator: "\n").suffix(8).joined(separator: "\n"))")
        }
        let alert = NSAlert()
        alert.messageText = spec.name
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: "閉じる")
        alert.addButton(withTitle: "パスをコピー")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    @objc private func updateAllClicked() {
        manager.updateAll { error in LSPTools.finished(error) }
    }
}

final class ToolButton: NSButton {
    var handler: (() -> Void)?
    @objc func run() { handler?() }
}

private final class FlippedToolView: NSView {
    override var isFlipped: Bool { true }
}
