import AppKit
import UniformTypeIdentifiers
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class DBQueryText: NSTextView {
    var onRun: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, [36, 76].contains(event.keyCode), event.modifierFlags.intersection([.shift, .command, .control, .option]) == .command {
            onRun?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class DBPanel: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSSplitViewDelegate {
    static let pluginID = "database-client"
    let grid = DBGrid()
    let query = DBQueryText()
    private let list = NSTableView()
    private let search = NSSearchField()
    private let connections = NSPopUpButton()
    private let state = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let banner = NSStackView()
    private let split = NSSplitView()
    private var linkButton, runButton, stopButton, previousButton, nextButton, reloadButton, applyButton, discardButton: NSButton!
    private var actions: [() -> Void] = []
    private var profiles: [DBProfile] = []
    private var chosen: UUID?
    private(set) var session: DBSession?
    private(set) var tables: [DBTable] = []
    private(set) var info: DBTableInfo?
    private var offset = 0
    private var truncated = false
    private(set) var edits: [[DBValue]: DBRowEdit] = [:]
    private var editsTable: DBTableInfo?
    private var form: DBConnectionForm?
    private var generation = 0
    var readSecret: (UUID) -> DBSecret = DBKeychain.password

    private var limit: Int { PluginStore.setting(Self.pluginID, "limit").flatMap { Double($0) }.map { Int($0) } ?? 500 }
    private var timeout: Double { PluginStore.setting(Self.pluginID, "timeout").flatMap { Double($0) } ?? 60 }
    private var profile: DBProfile? { profiles.first { $0.id == chosen } }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 420))
        build()
        reloadProfiles()
        NotificationCenter.default.addObserver(self, selector: #selector(applyColors), name: .settingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reloadProfiles), name: DBStore.changed, object: nil)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: 画面

    private func icon(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let made = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: L(tip)) ?? NSImage(), target: self, action: action)
        made.isBordered = false
        made.toolTip = tip
        return made
    }

    private func push(_ title: String, _ action: Selector) -> NSButton {
        let made = NSButton(title: title, target: self, action: action)
        made.controlSize = .small
        made.bezelStyle = .rounded
        made.font = .systemFont(ofSize: 11)
        return made
    }

    private func build() {
        connections.controlSize = .small
        connections.font = .systemFont(ofSize: 11)
        connections.target = self
        connections.action = #selector(pick)
        connections.widthAnchor.constraint(lessThanOrEqualToConstant: 240).isActive = true
        linkButton = push("接続", #selector(toggleLink))
        for label in [state, status] {
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let top = NSStackView(views: [connections, linkButton, icon("plus", "接続を追加", #selector(addProfile)), icon("pencil", "接続を編集", #selector(editProfile)),
                                      icon("ellipsis.circle", "接続の書き出しと削除", #selector(more(_:))), state])
        top.spacing = 8

        search.controlSize = .small
        search.font = .systemFont(ofSize: 11)
        search.placeholderString = "表を探す"
        search.delegate = self
        let column = NSTableColumn(identifier: .init("table"))
        list.addTableColumn(column)
        list.headerView = nil
        list.style = .plain
        list.rowHeight = 20
        list.backgroundColor = .clear
        list.dataSource = self
        list.delegate = self
        let listScroll = NSScrollView()
        listScroll.documentView = list
        listScroll.hasVerticalScroller = true
        listScroll.drawsBackground = false
        let left = NSStackView(views: [search, listScroll])
        left.orientation = .vertical
        left.spacing = 4

        query.isRichText = false
        query.allowsUndo = true
        query.isAutomaticQuoteSubstitutionEnabled = false
        query.isAutomaticDashSubstitutionEnabled = false
        query.isAutomaticTextReplacementEnabled = false
        query.isAutomaticSpellingCorrectionEnabled = false
        query.textContainerInset = NSSize(width: 4, height: 5)
        query.isVerticallyResizable = true
        query.autoresizingMask = [.width]
        query.onRun = { [weak self] in self?.runQuery() }
        let queryScroll = NSScrollView()
        queryScroll.documentView = query
        queryScroll.hasVerticalScroller = true
        queryScroll.borderType = .lineBorder
        runButton = push("実行", #selector(runQuery))
        runButton.toolTip = "SQL を実行（⌘Return）"
        stopButton = push("中止", #selector(stop))
        previousButton = icon("chevron.left", "前のページ", #selector(previousPage))
        nextButton = icon("chevron.right", "次のページ", #selector(nextPage))
        reloadButton = icon("arrow.clockwise", "読み直す", #selector(reload))
        applyButton = push("変更を反映…", #selector(applyEdits))
        discardButton = push("変更を破棄", #selector(discardEdits))
        let tools = NSStackView(views: [runButton, stopButton, previousButton, nextButton, reloadButton, status, NSView(), discardButton, applyButton])
        tools.spacing = 8
        banner.spacing = 8
        banner.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        banner.wantsLayer = true
        banner.layer?.cornerRadius = 5
        banner.isHidden = true
        let right = NSStackView(views: [queryScroll, tools, banner, grid])
        right.orientation = .vertical
        right.spacing = 5
        right.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 0)
        left.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 8)

        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        for view in [top, split] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for view in [queryScroll, tools, banner, grid] { view.widthAnchor.constraint(equalTo: right.widthAnchor, constant: -8).isActive = true }
        for view in [search, listScroll] { view.widthAnchor.constraint(equalTo: left.widthAnchor, constant: -8).isActive = true }
        grid.setContentHuggingPriority(.init(1), for: .vertical)
        grid.setContentCompressionResistancePriority(.init(1), for: .vertical)
        let height = queryScroll.heightAnchor.constraint(equalToConstant: 64)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor, constant: 6), top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            top.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            split.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 6), split.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            split.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10), split.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            left.widthAnchor.constraint(greaterThanOrEqualToConstant: 110), right.widthAnchor.constraint(greaterThanOrEqualToConstant: 260), height,
        ])
        let start = left.widthAnchor.constraint(equalToConstant: 190)
        start.priority = .init(260)
        start.isActive = true
        grid.changed = { [weak self] row, column in self?.edit(at: row)?.changes[column] }
        grid.canEdit = { [weak self] _, column in self?.canEdit(column) ?? false }
        grid.onEdit = { [weak self] row, column, value in self?.change(row, column, value) }
        refresh()
    }

    @objc private func applyColors() {
        paintAppearance(.feed)
        query.font = Settings.font
        query.textColor = Settings.foreground
        query.backgroundColor = Settings.background
        query.insertionPointColor = Settings.foreground
        banner.layer?.backgroundColor = (Settings.accent ?? .controlAccentColor).withAlphaComponent(0.16).cgColor
        grid.paint()
        list.reloadData()
    }

    private func refresh() {
        let current = session?.state ?? .disconnected
        let names: [DBSession.State: String] = [.disconnected: "未接続", .connecting: "接続中…", .authenticating: "認証中…", .running: "実行中…", .cancelling: "取り消し中…", .deciding: "反映待ち"]
        if current == .ready, let session {
            state.stringValue = L(session.profile.readOnly ? "接続済み · 読み取り専用" : "接続済み · 書き込み可") + "　" + session.profile.kind.title + " " + session.version
        } else {
            state.stringValue = L(names[current] ?? "")
        }
        linkButton.title = [.disconnected: "接続", .connecting: "中止", .authenticating: "中止"][current] ?? "切断"
        linkButton.isEnabled = profile != nil
        connections.isEnabled = !profiles.isEmpty
        runButton.isEnabled = current == .ready
        stopButton.isEnabled = current == .running
        let paging = current == .ready && info != nil
        previousButton.isEnabled = paging && offset > 0
        nextButton.isEnabled = paging && truncated
        reloadButton.isEnabled = paging
        applyButton.isHidden = edits.isEmpty
        discardButton.isHidden = edits.isEmpty
        applyButton.isEnabled = current == .ready
    }

    private func say(_ text: String, failed: Bool = false) {
        status.stringValue = text
        status.textColor = failed ? .systemRed : .secondaryLabelColor
        status.toolTip = text.count > 60 ? text : nil
    }

    private func notify(_ text: String?, _ buttons: [(String, () -> Void)] = []) {
        banner.arrangedSubviews.forEach { $0.removeFromSuperview() }
        banner.isHidden = text == nil
        guard let text else { return }
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = Settings.foreground
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        banner.addArrangedSubview(label)
        actions = buttons.map(\.1)
        for (index, item) in buttons.enumerated() {
            let made = push(item.0, #selector(bannerPressed(_:)))
            made.tag = index
            banner.addArrangedSubview(made)
        }
    }

    @objc private func bannerPressed(_ sender: NSButton) { actions[safe: sender.tag]?() }

    private func ask(_ title: String, _ message: String, _ buttons: [String], accessory: NSView? = nil, _ done: @escaping (Int) -> Void) {
        guard let window else { return done(buttons.count - 1) }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.accessoryView = accessory
        buttons.forEach { alert.addButton(withTitle: $0) }
        alert.buttons.last?.keyEquivalent = "\u{1B}"
        if let accessory { alert.window.initialFirstResponder = accessory.subviews.first ?? accessory }
        alert.beginSheetModal(for: window) { response in done(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue) }
    }

    // MARK: 接続

    @objc private func reloadProfiles() {
        do { profiles = try DBStore.load() } catch {
            profiles = []
            say(L("接続の設定を読めません") + ": " + error.localizedDescription, failed: true)
        }
        if profile == nil { chosen = profiles.first?.id }
        connections.removeAllItems()
        for item in profiles {
            connections.menu?.addItem(withTitle: item.title, action: nil, keyEquivalent: "")
        }
        if profiles.isEmpty { connections.addItem(withTitle: "接続がありません") }
        connections.selectItem(at: profiles.firstIndex { $0.id == chosen } ?? 0)
        refresh()
    }

    @objc private func pick() {
        guard let next = profiles[safe: connections.indexOfSelectedItem]?.id, next != chosen else { return }
        leave { [weak self] left in
            guard let self else { return }
            if left {
                self.chosen = next
                self.close()
            }
            self.reloadProfiles()
        }
    }

    private func leave(_ done: @escaping (Bool) -> Void) {
        guard !edits.isEmpty else { return done(true) }
        ask("反映していない変更があります", "続けると、\(edits.count) 行の変更を破棄します。", ["破棄して続ける", "キャンセル"]) { [weak self] answer in
            if answer == 0 { self?.edits = [:]; self?.editsTable = nil }
            done(answer == 0)
        }
    }

    func close() {
        session?.disconnect()
        session = nil
        blank()
        notify(nil)
        say("")
        refresh()
    }

    private func blank() {
        generation += 1
        tables = []
        info = nil
        offset = 0
        truncated = false
        list.reloadData()
        grid.show(DBResult())
    }

    @objc private func addProfile() { openForm(nil) }
    @objc private func editProfile() { if let profile { openForm(profile) } }

    private func openForm(_ profile: DBProfile?) {
        guard let window else { return }
        let form = DBConnectionForm(profile)
        self.form = form
        form.begin(in: window) { [weak self] saved in
            guard let self else { return }
            self.form = nil
            guard let saved else { return }
            if self.session != nil, saved.id == self.chosen { Toasts.post("次に接続したときから、新しい設定を使います", in: window) }
            if self.session == nil { self.chosen = saved.id }
            self.reloadProfiles()
        }
    }

    @objc private func more(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, action, enabled) in [("接続の設定を書き出す…", #selector(exportProfiles), !profiles.isEmpty), ("接続の設定を読み込む…", #selector(importProfiles), true), ("この接続を削除…", #selector(deleteProfile), profile != nil)] {
            let item = menu.addItem(withTitle: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func exportProfiles() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "database-connections.json"
        panel.message = L("パスワード・CA ファイルの場所・登録した証明書は含みません")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do { try DBStore.exported(self.profiles).write(to: url, options: .atomic) } catch { Toasts.notice("書き出せませんでした", message: error.localizedDescription, in: window) }
        }
    }

    @objc private func importProfiles() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do { try DBStore.save(try DBStore.load() + DBStore.imported(Data(contentsOf: url))) } catch { Toasts.notice("読み込めませんでした", message: error.localizedDescription, in: window) }
        }
    }

    @objc private func deleteProfile() {
        guard let profile else { return }
        ask("「\(profile.title)」を削除しますか？", "接続の設定と、キーチェーンのパスワードを削除します。データベースの中身は変わりません。", ["削除", "キャンセル"]) { [weak self] answer in
            guard let self, answer == 0 else { return }
            self.edits = [:]
            self.editsTable = nil
            self.close()
            do {
                try DBKeychain.delete(profile.id)
                try DBStore.save(self.profiles.filter { $0.id != profile.id })
            } catch { Toasts.notice("削除できませんでした", message: error.localizedDescription, in: self.window) }
        }
    }

    @objc func toggleLink() {
        switch session?.state ?? .disconnected {
        case .disconnected: connect()
        case .connecting, .authenticating: session?.cancel()
        default: leave { [weak self] left in if left { self?.close() } }
        }
    }

    func connect() {
        guard let profile, session?.state ?? .disconnected == .disconnected else { return }
        notify(nil)
        if let problem = profile.problem { return say(problem, failed: true) }
        let read = readSecret
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let secret = read(profile.id)
            DispatchQueue.main.async {
                guard let self, self.chosen == profile.id else { return }
                switch secret {
                case .found(let password): self.start(profile, password)
                case .missing: self.prompt(profile, L("パスワードがキーチェーンにありません。"), saving: true)
                case .denied(let reason): self.prompt(profile, L("キーチェーンを読めませんでした: \(reason)\nこの接続だけに使うパスワードを入力できます。"), saving: false)
                }
            }
        }
    }

    private func prompt(_ profile: DBProfile, _ message: String, saving: Bool) {
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 26, width: 260, height: 22)), keep = NSButton(checkboxWithTitle: "キーチェーンに保存する", target: nil, action: nil)
        keep.frame = NSRect(x: 0, y: 0, width: 260, height: 20)
        keep.isHidden = !saving
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 50))
        box.addSubview(field)
        box.addSubview(keep)
        ask("「\(profile.title)」のパスワード", message, ["接続", "キャンセル"], accessory: box) { [weak self] answer in
            guard let self, answer == 0 else { return }
            let password = field.stringValue
            field.stringValue = ""
            if saving, keep.state == .on, !password.isEmpty {
                do { try DBKeychain.save(password, for: profile.id) } catch { Toasts.notice("パスワードを保存できませんでした", message: error.localizedDescription, in: self.window) }
            }
            self.start(profile, password.isEmpty ? nil : password)
        }
    }

    private func start(_ profile: DBProfile, _ password: String?) {
        let session = DBSession(profile), read = readSecret
        session.limits.query = max(timeout, 1)
        session.secret = { if case .found(let password) = read(profile.id) { return password } else { return nil } }
        session.onChange = { [weak self, weak session] in
            guard let self, let session, self.session === session else { return }
            self.refresh()
            if session.state == .disconnected { self.lost(session) }
        }
        session.onExpire = { [weak self] in
            self?.notify(nil)
            self?.say(L("60 秒選ばれなかったため、取り消しました"))
        }
        self.session = session
        blank()
        say("")
        session.connect(password: password) { [weak self, weak session] failure in
            guard let self, let session, self.session === session, failure == nil else { return }
            self.loadTables()
            if !self.edits.isEmpty {
                self.notify(L("切断する前の変更が \(self.edits.count) 行残っています。反映する前に、今の値と比べます。"), [("変更を反映…", { [weak self] in self?.applyEdits() }), ("変更を破棄", { [weak self] in self?.discardEdits() })])
            }
        }
    }

    private func lost(_ session: DBSession) {
        blank()
        guard let failure = session.failure, failure != .cancelled else { return say(session.failure == .cancelled ? L("取り消しました") : "") }
        if case .untrusted(_, let mark) = failure {
            return notify(failure.localizedDescription, [("証明書を確かめる…", { [weak self] in self?.register(session.profile, mark) })])
        }
        notify(failure.localizedDescription, [("再接続", { [weak self] in self?.connect() })])
    }

    private func register(_ profile: DBProfile, _ mark: String) {
        ask("この証明書を登録しますか？", "サーバーの管理者から受け取った SHA-256 の指紋と、同じことを確かめてください。\n\n\(mark)\n\n登録すると、この証明書だけを信頼します。変わったら接続を止めます。", ["登録して接続", "キャンセル"]) { [weak self] answer in
            guard let self, answer == 0 else { return }
            var next = profile
            next.pin = mark
            do { try DBStore.put(next) } catch { return self.say(error.localizedDescription, failed: true) }
            self.connect()
        }
    }

    // MARK: 表

    private func perform<T>(_ work: @escaping (DBDriver) throws -> T, _ done: @escaping (T) -> Void) {
        guard let session else { return }
        generation += 1
        let current = generation, started = Date()
        session.perform(work) { [weak self] result in
            guard let self, self.session === session, current == self.generation else { return }
            switch result {
            case .success(let value):
                self.elapsed = Date().timeIntervalSince(started)
                done(value)
            case .failure(let error): if !error.fatal || session.state == .ready { self.say(error.localizedDescription, failed: true) }
            }
            self.refresh()
        }
    }

    private var elapsed = 0.0

    private func loadTables() {
        perform({ try $0.tables() }) { [weak self] found in
            guard let self else { return }
            self.tables = found
            self.list.reloadData()
            self.say(found.isEmpty ? L("表がありません") : L("\(found.count) 個の表"))
        }
    }

    private var shown: [DBTable] {
        let text = search.stringValue.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? tables : tables.filter { "\($0.schema).\($0.name)".localizedCaseInsensitiveContains(text) }
    }

    func controlTextDidChange(_ notification: Notification) { list.reloadData() }
    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let item = shown[safe: row] else { return nil }
        let several = Set(tables.map(\.schema)).count > 1
        let label = NSTextField(labelWithString: several ? "\(item.schema).\(item.name)" : item.name)
        label.font = .systemFont(ofSize: 11)
        label.textColor = Settings.foreground
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = "\(item.schema).\(item.name)"
        let image = NSImageView(image: NSImage(systemSymbolName: item.kind == .table ? "tablecells" : "eye", accessibilityDescription: nil) ?? NSImage())
        image.contentTintColor = .secondaryLabelColor
        let stack = NSStackView(views: [image, label])
        stack.spacing = 4
        return stack
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let item = shown[safe: list.selectedRow], item != info?.table else { return }
        open(item)
    }

    func open(_ table: DBTable) {
        guard edits.isEmpty || editsTable?.table == table else {
            Toasts.post("先に、「\(editsTable?.table.name ?? "")」の変更を反映するか破棄してください", in: window)
            return list.deselectAll(nil)
        }
        guard session?.state == .ready else { return list.deselectAll(nil) }
        let limit = limit
        perform({ driver -> (DBTableInfo, DBResult) in
            let info = try driver.describe(table)
            return (info, try driver.page(info, offset: 0, limit: limit))
        }) { [weak self] info, page in
            self?.info = info
            self?.offset = 0
            self?.showPage(page)
        }
    }

    private func showPage(_ page: DBResult) {
        guard let info else { return }
        truncated = page.truncated
        grid.show(page, types: info.fields.map(\.type))
        let range = page.rows.isEmpty ? L("0 行") : L("\(offset + 1)〜\(offset + page.rows.count) 行目")
        let note = session?.profile.readOnly == true ? nil : info.locked.map { L($0) }
        say([info.table.name, range, String(format: "%.0f ms", elapsed * 1000), note].compactMap { $0 }.joined(separator: "　·　"))
        refresh()
    }

    private func turn(to next: Int) {
        guard let info else { return }
        let limit = limit
        perform({ try $0.page(info, offset: next, limit: limit) }) { [weak self] page in
            self?.offset = next
            self?.showPage(page)
        }
    }

    @objc private func previousPage() { turn(to: max(0, offset - limit)) }
    @objc private func nextPage() { turn(to: offset + limit) }
    @objc func reload() { turn(to: offset) }

    // MARK: SQL

    @objc func runQuery() {
        guard session?.state == .ready, let session else { return }
        let range = query.selectedRange(), sql = (range.length > 0 ? (query.string as NSString).substring(with: range) : query.string).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sql.isEmpty else { return }
        guard edits.isEmpty else {
            Toasts.post("先に、表の変更を反映するか破棄してください", in: window)
            return
        }
        let limit = limit, readOnly = session.profile.readOnly
        notify(nil)
        say(L("実行中…"))
        perform({ try $0.run(sql, readOnly: readOnly, limit: limit) }) { [weak self] outcome in
            switch outcome {
            case .rows(let result): self?.showResult(result)
            case .needsConfirmation: self?.confirm(sql, session)
            }
        }
    }

    private func showResult(_ result: DBResult) {
        info = nil
        truncated = result.truncated
        list.deselectAll(nil)
        grid.show(result)
        var parts: [String] = []
        if let affected = result.affected, result.columns.isEmpty { parts.append(L("\(affected) 行を変更しました")) } else if !result.columns.isEmpty {
            parts.append(result.truncated ? L("先頭 \(result.rows.count) 行（続きは LIMIT / OFFSET で）") : L("\(result.rows.count) 行"))
        } else { parts.append(L("実行しました")) }
        parts.append(String(format: "%.0f ms", elapsed * 1000))
        say(parts.joined(separator: "　·　"))
    }

    private func confirm(_ sql: String, _ session: DBSession) {
        say("")
        let text = sql.count > 600 ? String(sql.prefix(600)) + "…" : sql
        ask("データを変える可能性がある SQL を実行しますか？", "\(text)\n\n実行した後、影響した行数を見てから「反映」か「取り消し」を選べます。ただし、MySQL の DROP など、実行と同時に確定して取り消せない文があります。", ["実行", "キャンセル"]) { [weak self] answer in
            guard let self, answer == 0, self.session === session, session.state == .ready else { return }
            self.write(sql, session)
        }
    }

    func write(_ sql: String, _ session: DBSession) {
        let started = Date()
        session.write(sql, limit: limit) { [weak self] result in
            guard let self, self.session === session else { return }
            switch result {
            case .failure(let error): self.say(error.localizedDescription, failed: true)
            case .success(let written):
                self.elapsed = Date().timeIntervalSince(started)
                self.showResult(written.result)
                guard written.held else {
                    self.say(L("実行と同時に確定しました"))
                    return self.loadTables()
                }
                let count = written.result.affected.map { L("\($0) 行が変わります。") } ?? L("影響した行数は、サーバーから届いていません。")
                self.notify(count + L("60 秒以内に選んでください。"), [("反映", { [weak self] in self?.decide(true) }), ("取り消し", { [weak self] in self?.decide(false) })])
            }
        }
    }

    func decide(_ commit: Bool) {
        guard let session, session.state == .deciding else { return }
        notify(nil)
        session.decide(commit: commit) { [weak self] result in
            guard let self, self.session === session else { return }
            if case .failure(let error) = result { return self.say(error.localizedDescription, failed: true) }
            self.loadTables()
            self.say(L(commit ? "反映しました" : "取り消しました"))
        }
    }

    @objc func stop() { session?.cancel() }

    // MARK: 編集

    private func canEdit(_ column: Int) -> Bool { session?.state == .ready && session?.profile.readOnly == false && info?.editable(column) == true }

    private func key(at row: Int) -> [DBValue]? {
        guard let info, let values = grid.result.rows[safe: row], !info.keys.isEmpty else { return nil }
        return info.keys.map { values[$0] }
    }

    private func edit(at row: Int) -> DBRowEdit? {
        guard editsTable?.table == info?.table else { return nil }
        return key(at: row).flatMap { edits[$0] }
    }

    func change(_ row: Int, _ column: Int, _ value: String??) {
        guard canEdit(column), let key = key(at: row), let info else { return }
        let original = edits[key]?.original ?? grid.result.rows[row]
        var edit = edits[key] ?? DBRowEdit(original: original, changes: [:])
        if let value, value != original[column].string { edit.changes[column] = .some(value) } else { edit.changes.removeValue(forKey: column) }
        edits[key] = edit.changes.isEmpty ? nil : edit
        editsTable = edits.isEmpty ? nil : info
        grid.table.reloadData()
        refresh()
    }

    @objc func discardEdits() {
        edits = [:]
        editsTable = nil
        notify(nil)
        grid.table.reloadData()
        refresh()
    }

    private func brief(_ value: String?) -> String {
        guard let value else { return "NULL" }
        let line = value.replacingOccurrences(of: "\n", with: "⏎")
        return "「" + (line.count > 40 ? String(line.prefix(40)) + "…" : line) + "」"
    }

    private func label(_ row: [DBValue], _ info: DBTableInfo) -> String { info.keys.map { "\(info.fields[$0].name) = \(row[$0].display)" }.joined(separator: ", ") }

    @objc func applyEdits() {
        guard let target = editsTable, !edits.isEmpty, session?.state == .ready else { return }
        guard session?.profile.readOnly == false else { return say(L("この接続は読み取り専用です"), failed: true) }
        let list = Array(edits.values)
        var lines = list.prefix(8).map { edit -> String in
            label(edit.original, target) + "\n" + edit.changes.keys.sorted().map { "　\(target.fields[$0].name): \(brief(edit.original[$0].string)) → \(brief(edit.changes[$0]!))" }.joined(separator: "\n")
        }
        if list.count > 8 { lines.append(L("ほか \(list.count - 8) 行")) }
        ask("「\(target.table.name)」の \(list.count) 行を変更しますか？", lines.joined(separator: "\n"), ["反映", "キャンセル"]) { [weak self] answer in
            if answer == 0 { self?.apply(list, target) }
        }
    }

    func apply(_ list: [DBRowEdit], _ target: DBTableInfo) {
        notify(nil)
        perform({ try $0.apply(list, to: target) }) { [weak self] conflicts in
            guard let self else { return }
            guard conflicts.isEmpty else { return self.resolve(conflicts, target) }
            self.discardEdits()
            if self.info?.table == target.table { self.reload() } else { self.open(target.table) }
            Toasts.post("\(list.count) 行の変更を反映しました", in: self.window)
        }
    }

    private func resolve(_ conflicts: [DBConflict], _ target: DBTableInfo) {
        say(L("ほかで変更されていたため、すべて取り消しました"), failed: true)
        let lines = conflicts.prefix(6).map { conflict -> String in
            let head = label(conflict.edit.original, target)
            guard let current = conflict.current else { return head + "\n　" + L("この行は消えています") }
            let columns = Set(conflict.edit.changes.keys).union(target.fields.indices.filter { conflict.edit.original[$0] != current[$0] }).sorted()
            return head + "\n" + columns.map { column -> String in
                let mine = conflict.edit.changes[column] ?? conflict.edit.original[column].string
                return "　\(target.fields[column].name): " + L("元 \(brief(conflict.edit.original[column].string))・自分 \(brief(mine))・今 \(brief(current[column].string))")
            }.joined(separator: "\n")
        }
        ask("ほかの人がデータを変えています", lines.joined(separator: "\n"), ["今の値を元に、もう一度確認…", "変更を破棄して読み直す", "キャンセル"]) { [weak self] answer in
            guard let self else { return }
            if answer == 1 {
                self.discardEdits()
                self.open(target.table)
            }
            guard answer == 0 else { return }
            self.rebase(conflicts, target)
            if !self.edits.isEmpty { DispatchQueue.main.async { self.applyEdits() } }
        }
    }

    func rebase(_ conflicts: [DBConflict], _ target: DBTableInfo) {
        for conflict in conflicts {
            let key = target.keys.map { conflict.edit.original[$0] }
            guard let current = conflict.current else { edits[key] = nil; continue }
            edits[key]?.original = current
        }
        if edits.isEmpty { editsTable = nil }
        grid.table.reloadData()
        refresh()
    }
}
