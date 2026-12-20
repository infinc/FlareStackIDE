import AppKit
import JavaScriptCore
import UniformTypeIdentifiers
import WebKit

final class PluginRow: NSView {
    var onOpen: (() -> Void)?
    var onAction: (() -> Void)?

    init(info: PluginInfo) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let icon = PluginStore.iconView(info.symbol)
        let name = NSTextField(labelWithString: info.name)
        name.font = .systemFont(ofSize: 12, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let version = NSTextField(labelWithString: "v\(PluginStore.installed(info.id)?.version ?? info.version)")
        version.font = .systemFont(ofSize: 10)
        version.textColor = .tertiaryLabelColor
        var titleViews: [NSView] = [name, version]
        if let icons = PluginPermission.icons(info) { titleViews.append(icons) }
        let current = PluginStore.installed(info.id)
        var problem = current.map { PluginStore.compatibility($0) } ?? PluginStore.remoteCompatibility(info)
        if let text = problem, PluginStore.reinstallNeeded(info.id) { problem = text + " → " + "「再インストール」で直せます" }
        let failed = PluginStore.lastFailure(info.id)
        if let note = failed ?? problem ?? PluginStore.requirementNames(current ?? info) {
            let label = NSTextField(labelWithString: note)
            label.font = .systemFont(ofSize: 10)
            label.toolTip = failed
            label.textColor = problem == nil && failed == nil ? .tertiaryLabelColor : .systemOrange
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            titleViews.append(label)
        }
        let title = NSStackView(views: titleViews)
        title.spacing = 4
        let summary = NSTextField(labelWithString: info.summary)
        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.maximumNumberOfLines = 1
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let texts = NSStackView(views: [title, summary])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let action = PluginStore.actionTitle(info.id)
        let button = NSButton(title: action, target: self, action: #selector(actionClicked))
        button.controlSize = .small
        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: 11)
        button.isEnabled = !PluginStore.isBusy(info.id) && action != "非対応"
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let stack = NSStackView(views: [icon, texts, spacer, button])
        stack.distribution = .fill
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }

    @objc private func actionClicked() { onAction?() }
}

final class PluginList: NSView {
    var onOpen: ((String) -> Void)?
    var onError: ((Error) -> Void)?
    private let search = NSSearchField()
    private let categoryPopup = NSPopUpButton()
    private let list = NSStackView()
    private static let categoryKey = "Plugins.Category"

    init() {
        super.init(frame: .zero)
        search.placeholderString = "プラグインを検索"
        categoryPopup.controlSize = .small
        categoryPopup.font = .systemFont(ofSize: 11)
        categoryPopup.target = self
        categoryPopup.action = #selector(categoryChanged)
        categoryPopup.translatesAutoresizingMaskIntoConstraints = false
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(reload)
        search.translatesAutoresizingMaskIntoConstraints = false
        let refresh = NSButton(image: PluginStore.symbol("arrow.clockwise", size: 12), target: self, action: #selector(refreshClicked))
        refresh.isBordered = false
        refresh.toolTip = "プラグイン一覧を再取得"
        refresh.translatesAutoresizingMaskIntoConstraints = false
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0
        list.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(list)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(search)
        addSubview(refresh)
        addSubview(categoryPopup)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            search.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            refresh.leadingAnchor.constraint(equalTo: search.trailingAnchor, constant: 6),
            refresh.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            refresh.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            categoryPopup.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6),
            categoryPopup.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            categoryPopup.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: categoryPopup.bottomAnchor, constant: 4),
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
        reload()
        PluginStore.refreshCatalog(maxAge: 300)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func header(_ text: String) -> NSView {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        let wrap = NSStackView(views: [label])
        wrap.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 2, right: 12)
        return wrap
    }

    private func offlineNotice(cached: Bool, error: Error) -> NSView {
        let label = NSTextField(wrappingLabelWithString: cached ? "オフライン（キャッシュを使用中）" : "プラグイン一覧を取得できませんでした")
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .systemOrange
        label.toolTip = error.localizedDescription
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let retry = NSButton(title: "再試行", target: self, action: #selector(refreshClicked))
        retry.bezelStyle = .rounded
        retry.controlSize = .small
        let wrap = NSStackView(views: [label, retry])
        wrap.spacing = 8
        wrap.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 2, right: 12)
        return wrap
    }

    @objc private func refreshClicked() { PluginStore.refreshCatalog() }

    @objc private func categoryChanged() {
        let index = categoryPopup.indexOfSelectedItem
        UserDefaults.standard.set(index > 0 ? PluginStore.categories[safe: index - 1] : nil, forKey: Self.categoryKey)
        reload()
    }

    private var selectedCategory: String? {
        guard let saved = UserDefaults.standard.string(forKey: Self.categoryKey), PluginStore.categories.contains(saved) else { return nil }
        return saved
    }

    private func fillCategories() {
        let categories = PluginStore.categories
        categoryPopup.removeAllItems()
        categoryPopup.addItem(withTitle: "すべてのカテゴリ")
        categoryPopup.addItems(withTitles: categories)
        categoryPopup.selectItem(at: selectedCategory.flatMap { categories.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
    }

    private static func confirm(_ title: String, _ message: String, _ button: String, in window: NSWindow?) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "キャンセル")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc func installAll() {
        let targets = PluginStore.catalog.filter { !PluginStore.isInstalled($0.id) && !PluginStore.isBusy($0.id) && PluginStore.remoteCompatibility($0) == nil }
        guard !targets.isEmpty else {
            Toasts.post("インストールできるプラグインはありません", in: window)
            return
        }
        let asked = Set(targets.flatMap { $0.permissions ?? [] })
        let note = asked.isEmpty ? "" : "\n\n次の権限を許可します:\n" + asked.sorted().map { "・" + PluginPermission.title($0) }.joined(separator: "\n")
        guard Self.confirm("全てのプラグインをインストールしますか？", "\(targets.count) 個のプラグインをインストールします" + note, "全てインストール", in: window) else { return }
        PluginStore.preapprove(targets.map(\.id))
        let group = DispatchGroup()
        var failed: [String] = []
        for info in targets {
            group.enter()
            PluginStore.install(info.id) { error in
                if error != nil { failed.append(info.name) }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            if failed.isEmpty {
                Toasts.post("\(targets.count) 個のプラグインをインストールしました", in: self?.window)
            } else {
                Toasts.post("\(failed.count) 個のプラグインのインストールに失敗しました", message: failed.joined(separator: "、"), in: self?.window)
            }
        }
    }

    @objc func uninstallAll() {
        let targets = PluginStore.installedIDs.filter { !PluginStore.isBusy($0) }
        guard !targets.isEmpty else {
            Toasts.post("インストール済みのプラグインはありません", in: window)
            return
        }
        guard Self.confirm("全てのプラグインをアンインストールしますか？", "\(targets.count) 個のプラグインをアンインストールします", "全てアンインストール", in: window) else { return }
        let names = Dictionary(uniqueKeysWithValues: targets.map { ($0, PluginStore.info($0)?.name ?? $0) })
        PluginStore.uninstall(targets) { [weak self] failed in
            if failed.isEmpty {
                Toasts.post("\(targets.count) 個のプラグインをアンインストールしました", in: self?.window)
            } else {
                Toasts.post("\(failed.count) 個のプラグインのアンインストールに失敗しました",
                            message: failed.map { names[$0] ?? $0 }.joined(separator: "、"), in: self?.window)
            }
        }
    }

    @objc func reload() {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if PluginStore.loading { list.addArrangedSubview(header("プラグイン一覧を取得中…")) }
        if let error = PluginStore.catalogError, !PluginStore.loading {
            list.addArrangedSubview(offlineNotice(cached: !PluginStore.remote.isEmpty, error: error))
        }
        fillCategories()
        let found = PluginStore.search(search.stringValue, category: selectedCategory)
        if found.isEmpty {
            if !PluginStore.loading { list.addArrangedSubview(header("一致するプラグインはありません")) }
            return
        }
        let installed = found.filter { PluginStore.isInstalled($0.id) }
        let available = found.filter { !PluginStore.isInstalled($0.id) }
        var sections = [("インストール済み", installed)]
        for category in PluginStore.categories {
            let plugins = available.filter { PluginStore.category($0.id) == category }
            sections.append((selectedCategory == nil ? "利用可能 — \(category)" : "利用可能", plugins))
        }
        for (title, plugins) in sections where !plugins.isEmpty {
            list.addArrangedSubview(header(title))
            for info in plugins {
                let row = PluginRow(info: info)
                row.onOpen = { [weak self] in self?.onOpen?(info.id) }
                row.onAction = { [weak self] in
                    let installing = !PluginStore.isInstalled(info.id) || PluginStore.hasUpdate(info.id)
                    let updating = PluginStore.hasUpdate(info.id)
                    PluginStore.perform(info.id) { error in
                        if let error {
                            self?.onError?(error)
                            return
                        }
                        guard installing else { return }
                        let version = PluginStore.installed(info.id)?.version ?? info.version
                        Toasts.post(updating ? "\(info.name) を v\(version) に更新しました" : "\(info.name) をインストールしました", in: self?.window)
                    }
                }
                list.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            }
        }
    }
}

final class PluginPage: NSView {
    var onError: ((Error) -> Void)?
    private(set) var pluginID: String?
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let meta = NSTextField(labelWithString: "")
    private let access = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private let remove = NSButton(title: "アンインストール", target: nil, action: nil)
    private let text = NSTextView()

    init() {
        super.init(frame: .zero)
        icon.contentTintColor = .controlAccentColor
        name.font = .systemFont(ofSize: 22, weight: .bold)
        meta.textColor = .secondaryLabelColor
        for b in [button, remove] {
            b.bezelStyle = .rounded
            b.controlSize = .large
            b.target = self
        }
        button.action = #selector(actionClicked)
        remove.action = #selector(removeClicked)
        let buttons = NSStackView(views: [button, remove])
        buttons.spacing = 8
        access.font = .systemFont(ofSize: 11)
        access.textColor = .secondaryLabelColor
        access.preferredMaxLayoutWidth = 460
        let titles = NSStackView(views: [name, meta, access, buttons])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 6
        let header = NSStackView(views: [icon, titles])
        header.alignment = .top
        header.spacing = 16
        header.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 0, height: 4)
        text.autoresizingMask = [.width]
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        [header, line, scroll].forEach(addSubview)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            header.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -28),
            line.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 18),
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ id: String) {
        pluginID = id
        refresh()
    }

    func refresh() {
        guard let id = pluginID, let info = PluginStore.info(id) else { return }
        let installed = PluginStore.isInstalled(id)
        let state = NativePlugins.needsRestart(id) ? "再起動後に反映" : PluginStore.hasUpdate(id) ? "更新あり" : installed ? "インストール済み" : "未インストール"
        icon.image = PluginStore.symbol(info.symbol, size: 40)
        name.stringValue = info.name
        let problem = installed ? PluginStore.compatibility(info) : PluginStore.remoteCompatibility(info)
        let hint = PluginStore.reinstallNeeded(id) ? "再インストールで直せます" : nil
        let notes = [PluginStore.requirementNames(info), problem, hint].compactMap { $0 }
        meta.stringValue = (["v\(info.version)", info.author, PluginStore.category(id), state] + notes).joined(separator: "　·　")
        access.stringValue = "権限: " + PluginPermission.summary(info)
        let action = PluginStore.actionTitle(id, long: true)
        button.title = action
        button.isEnabled = !PluginStore.isBusy(id) && action != "非対応"
        remove.isHidden = !PluginStore.hasUpdate(id)
        remove.isEnabled = button.isEnabled
        PluginStore.details(id) { [weak self] markdown in
            guard let self, self.pluginID == id else { return }
            self.text.textStorage?.setAttributedString(renderMarkdown(markdown))
        }
    }

    @objc private func actionClicked() {
        guard let id = pluginID else { return }
        PluginStore.perform(id) { [weak self] error in if let error { self?.onError?(error) } }
    }

    @objc private func removeClicked() {
        guard let id = pluginID, PluginStore.confirmUninstall(id) else { return }
        do { try PluginStore.uninstall(id) } catch { onError?(error) }
    }
}

final class PluginManagerView: NSView {
    private let auto = NSButton(checkboxWithTitle: "プラグインを自動でアップデートする", target: nil, action: nil)
    private let unsigned = NSButton(checkboxWithTitle: "署名のないプラグインを許可（開発用。改ざんを検出できません）", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let updateAll = NSButton(title: "すべてアップデート", target: nil, action: nil)
    private let rollbackAll = NSButton(title: "すべて前の版に戻す", target: nil, action: nil)
    private let list = NSStackView()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 380))
        auto.target = self
        auto.action = #selector(autoChanged)
        unsigned.target = self
        unsigned.action = #selector(unsignedChanged)
        unsigned.font = .systemFont(ofSize: 11)
        unsigned.translatesAutoresizingMaskIntoConstraints = false
        let check = NSButton(title: "更新を確認", target: self, action: #selector(checkClicked))
        check.bezelStyle = .rounded
        updateAll.bezelStyle = .rounded
        updateAll.target = self
        updateAll.action = #selector(updateAllClicked)
        rollbackAll.bezelStyle = .rounded
        rollbackAll.target = self
        rollbackAll.action = #selector(rollbackAllClicked)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        let top = NSStackView(views: [auto, NSView(), status, rollbackAll, updateAll, check])
        top.translatesAutoresizingMaskIntoConstraints = false
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0
        list.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(list)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(top)
        addSubview(unsigned)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 520),
            heightAnchor.constraint(equalToConstant: 380),
            top.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            unsigned.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 6),
            unsigned.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scroll.topAnchor.constraint(equalTo: unsigned.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            list.topAnchor.constraint(equalTo: document.topAnchor),
            list.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .pluginsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .settingsChanged, object: nil)
        reload()
        PluginStore.refreshCatalog(maxAge: 300)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func row(_ info: PluginInfo) -> NSView {
        let icon = PluginStore.iconView(info.symbol, box: 32, size: 18)
        let name = NSTextField(labelWithString: info.name)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        var detail = "v\(info.version)　·　\(info.author)"
        if PluginStore.hasUpdate(info.id), let latest = PluginStore.latestVersion(info.id) { detail += "　·　v\(latest) があります" }
        let stopped = PluginGuard.isDisabled(info.id)
        if stopped { detail += PluginGuard.safeMode ? "　·　セーフモードで停止中" : "　·　続けて終了したため停止中" }
        let pending = NativePlugins.needsRestart(info.id)
        if pending { detail += "　·　再起動後に反映" }
        let meta = NSTextField(labelWithString: detail)
        meta.font = .systemFont(ofSize: 11)
        meta.textColor = PluginStore.hasUpdate(info.id) || stopped || pending ? .systemOrange : .secondaryLabelColor
        meta.toolTip = "権限: " + PluginPermission.summary(info)
        let texts = NSStackView(views: [name, meta])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var views: [NSView] = [icon, texts, NSView()]
        if let icons = PluginPermission.icons(info) { views.insert(icons, at: 2) }
        let busy = PluginStore.isBusy(info.id)
        if PluginStore.reinstallNeeded(info.id), !busy {
            views.append(PluginActionButton(title: "再インストール") { [weak self] in
                PluginStore.reinstall(info.id) { error in
                    if let error, let window = self?.window { NSAlert(error: error).beginSheetModal(for: window) }
                }
            })
        }
        if PluginStore.hasUpdate(info.id) || busy {
            let update = PluginActionButton(title: busy ? "取得中…" : "アップデート") { PluginStore.update(info.id) }
            update.isEnabled = !busy
            update.keyEquivalent = ""
            views.append(update)
        }
        if stopped { views.append(PluginActionButton(title: "有効にする") { PluginGuard.enable(info.id) }) }
        if pending { views.append(PluginActionButton(title: "今すぐ再起動") { Updater.relaunch() }) }
        if let previous = PluginStore.previousVersion(info.id), !busy {
            views.append(PluginActionButton(title: "v\(previous.version) に戻す") { [weak self] in
                do {
                    try PluginStore.rollback(info.id)
                    Toasts.post("\(info.name) を v\(previous.version) に戻しました", in: self?.window)
                } catch {
                    if let window = self?.window { NSAlert(error: error).beginSheetModal(for: window) }
                }
            })
        }
        if !(PluginStore.installed(info.id)?.settings ?? []).isEmpty || NativePlugins.plugin(info.id) is PluginSettingsProviding {
            views.append(PluginActionButton(title: "設定") { [weak self] in
                Popups.show("plugin-settings-\(info.id)", title: "\(info.name) の設定", over: self?.window) { PluginSettingsView(id: info.id) }
            })
        }
        let remove = PluginActionButton(title: "削除") { [weak self] in
            guard PluginStore.confirmUninstall(info.id) else { return }
            do { try PluginStore.uninstall(info.id) } catch { if let window = self?.window { NSAlert(error: error).beginSheetModal(for: window) } }
        }
        remove.isEnabled = !busy
        views.append(remove)
        let stack = NSStackView(views: views)
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        return stack
    }

    @objc private func reload() {
        auto.state = Settings.pluginAutoUpdate ? .on : .off
        unsigned.state = PluginTrust.allowUnsigned ? .on : .off
        status.stringValue = PluginStore.loading ? "確認中…" : PluginStore.catalogError == nil ? "" : PluginStore.remote.isEmpty ? "確認できませんでした" : "オフライン（キャッシュを使用中）"
        updateAll.isHidden = PluginStore.updatableIDs.isEmpty
        rollbackAll.isHidden = PluginStore.rollbackableIDs.isEmpty
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let installed = PluginStore.installedIDs.compactMap(PluginStore.installed)
        if installed.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: "インストール済みのプラグインはありません。左のプラグインフィードから追加できます。")
            empty.textColor = .secondaryLabelColor
            let wrap = NSStackView(views: [empty])
            wrap.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
            list.addArrangedSubview(wrap)
            return
        }
        for info in installed {
            let view = row(info)
            list.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            let line = NSBox()
            line.boxType = .separator
            list.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
    }

    @objc private func autoChanged() { Settings.pluginAutoUpdate = auto.state == .on }

    @objc private func unsignedChanged() {
        PluginTrust.allowUnsigned = unsigned.state == .on
        PluginStore.refreshCatalog()
    }

    @objc private func checkClicked() { PluginStore.refreshCatalog() }

    @objc private func updateAllClicked() { PluginStore.updateAll() }

    @objc private func rollbackAllClicked() {
        let targets = PluginStore.rollbackableIDs
        guard !targets.isEmpty else { return }
        let lines = targets.compactMap { id in PluginStore.installed(id).flatMap { current in PluginStore.previousVersion(id).map { "\(current.name)　v\(current.version) → v\($0.version)" } } }
        let alert = NSAlert()
        alert.messageText = "\(targets.count) 個のプラグインを前の版に戻しますか？"
        alert.informativeText = lines.joined(separator: "\n") + "\n\n戻した版は、次の更新まで自動更新で入れ直しません。"
        alert.addButton(withTitle: "すべて戻す")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let result = PluginStore.rollbackAll(targets)
        if !result.done.isEmpty { Toasts.post("\(result.done.count) 個のプラグインを前の版に戻しました", message: result.done.sorted().joined(separator: "\n"), in: window) }
        if !result.failed.isEmpty {
            Toasts.post("\(result.failed.count) 個のプラグインを戻せませんでした",
                        message: result.failed.map { "\($0.0): \($0.1.localizedDescription)" }.joined(separator: "\n"), in: window)
        }
    }
}

private final class PluginActionButton: NSButton {
    private var handler: (() -> Void)?

    convenience init(title: String, handler: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.handler = handler
        bezelStyle = .rounded
        controlSize = .small
        target = self
        action = #selector(clicked)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @objc private func clicked() { handler?() }
}

final class PluginSettingsView: NSView {
    private let id: String
    private var wells: [(PluginSetting, NSColorWell, NSTextField)] = []
    private var fields: [(PluginSetting, NSTextField)] = []
    private var checks: [(PluginSetting, NSButton)] = []
    private var popups: [(PluginSetting, NSPopUpButton)] = []
    private var sliders: [(PluginSetting, NSSlider, NSTextField)] = []

    init(id: String) {
        self.id = id
        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 160))
        let items = PluginStore.installed(id)?.settings ?? []
        var rows: [[NSView]] = []
        for setting in items {
            let label = NSTextField(labelWithString: setting.title)
            label.alignment = .right
            label.identifier = SettingsIndex.identifier("plugin.\(id).\(setting.key)")
            switch setting.type {
            case "color":
                let well = NSColorWell()
                well.isContinuous = true
                well.target = self
                well.action = #selector(wellChanged(_:))
                well.widthAnchor.constraint(equalToConstant: 44).isActive = true
                let hex = NSTextField()
                hex.placeholderString = "#RRGGBB"
                hex.target = self
                hex.action = #selector(hexChanged(_:))
                hex.widthAnchor.constraint(equalToConstant: 80).isActive = true
                let reset = PluginActionButton(title: "初期値") { [weak self] in
                    Settings.setPluginValue(id, setting.key, nil)
                    self?.load()
                }
                wells.append((setting, well, hex))
                rows.append([label, NSStackView(views: [well, hex, reset])])
            case "choice":
                let popup = NSPopUpButton()
                popup.addItems(withTitles: setting.options ?? [])
                popup.target = self
                popup.action = #selector(changed)
                popups.append((setting, popup))
                rows.append([label, popup])
            case "number":
                let slider = NSSlider(value: setting.min ?? 0, minValue: setting.min ?? 0, maxValue: setting.max ?? 100,
                                      target: self, action: #selector(sliderChanged(_:)))
                slider.isContinuous = true
                slider.widthAnchor.constraint(equalToConstant: 160).isActive = true
                let value = NSTextField(labelWithString: "")
                value.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                value.widthAnchor.constraint(equalToConstant: 40).isActive = true
                let reset = PluginActionButton(title: "初期値") { [weak self] in
                    Settings.setPluginValue(id, setting.key, nil)
                    self?.load()
                }
                sliders.append((setting, slider, value))
                rows.append([label, NSStackView(views: [slider, value, reset])])
            case "bool":
                let check = NSButton(checkboxWithTitle: setting.title, target: self, action: #selector(changed))
                check.identifier = SettingsIndex.identifier("plugin.\(id).\(setting.key)")
                checks.append((setting, check))
                rows.append([NSGridCell.emptyContentView, check])
            default:
                let field = NSTextField()
                field.target = self
                field.action = #selector(changed)
                field.widthAnchor.constraint(equalToConstant: 200).isActive = true
                fields.append((setting, field))
                rows.append([label, field])
            }
        }
        let extra = (NativePlugins.plugin(id) as? PluginSettingsProviding)?.settingsView()
        var content: NSView
        if rows.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: "このプラグインには設定項目がありません。")
            empty.textColor = .secondaryLabelColor
            content = empty
        } else {
            let grid = NSGridView(views: rows)
            grid.rowSpacing = 12
            grid.columnSpacing = 10
            grid.column(at: 0).xPlacement = .trailing
            grid.rowAlignment = .firstBaseline
            content = grid
        }
        if let extra {
            let stack = NSStackView(views: rows.isEmpty ? [extra] : [content, extra])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 16
            content = stack
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 340),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),
        ])
        load()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func load() {
        for (setting, well, hex) in wells {
            let saved = PluginStore.color(id, setting.key)
            well.color = saved ?? .textColor
            hex.stringValue = saved?.hexString ?? ""
        }
        for (setting, field) in fields { field.stringValue = PluginStore.setting(id, setting.key) ?? "" }
        for (setting, slider, value) in sliders {
            let saved = PluginStore.setting(id, setting.key).flatMap(Double.init)
            slider.doubleValue = saved ?? slider.minValue
            value.stringValue = saved.map { "\(Int($0))" } ?? "自動"
        }
        for (setting, check) in checks { check.state = PluginStore.setting(id, setting.key) == "true" ? .on : .off }
        for (setting, popup) in popups {
            if let value = PluginStore.setting(id, setting.key), let index = setting.options?.firstIndex(of: value) { popup.selectItem(at: index) }
        }
    }

    @objc private func wellChanged(_ sender: NSColorWell) {
        guard let (setting, _, hex) = wells.first(where: { $0.1 === sender }) else { return }
        hex.stringValue = sender.color.hexString
        Settings.setPluginValue(id, setting.key, sender.color.hexString)
    }

    @objc private func hexChanged(_ sender: NSTextField) {
        guard let (setting, well, _) = wells.first(where: { $0.2 === sender }) else { return }
        let text = sender.stringValue.trimmingCharacters(in: .whitespaces)
        guard let color = NSColor(hex: text) else { return load() }
        well.color = color
        Settings.setPluginValue(id, setting.key, color.hexString)
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        guard let (setting, _, value) = sliders.first(where: { $0.1 === sender }) else { return }
        let number = Int(sender.doubleValue.rounded())
        value.stringValue = "\(number)"
        Settings.setPluginValue(id, setting.key, "\(number)")
    }

    @objc private func changed() {
        for (setting, field) in fields { Settings.setPluginValue(id, setting.key, field.stringValue) }
        for (setting, check) in checks { Settings.setPluginValue(id, setting.key, check.state == .on ? "true" : "false") }
        for (setting, popup) in popups { Settings.setPluginValue(id, setting.key, setting.options?[safe: popup.indexOfSelectedItem]) }
    }
}
