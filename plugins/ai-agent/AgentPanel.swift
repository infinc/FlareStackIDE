import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class AgentInput: NSTextView {
    var onSend: () -> Void = {}
    var placeholder = "" { didSet { needsDisplay = true } }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard window?.firstResponder === self, modifiers == .command, ["\r", "\u{3}"].contains(event.charactersIgnoringModifiers) else {
            return super.performKeyEquivalent(with: event)
        }
        if !hasMarkedText() { onSend() }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers == .shift, [36, 76].contains(event.keyCode), !hasMarkedText() else { return super.keyDown(with: event) }
        onSend()
    }

    override func draw(_ rect: NSRect) {
        super.draw(rect)
        guard string.isEmpty, !hasMarkedText() else { return }
        NSAttributedString(string: placeholder, attributes: [.font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.placeholderTextColor])
            .draw(in: bounds.insetBy(dx: textContainerInset.width + 5, dy: textContainerInset.height))
    }
}

final class AgentPanel: NSView, NSTextViewDelegate, AgentInterface, AgentHost {
    static var makeClient: ((AgentConnection, String?) -> AgentClient)?
    static var discover: (AgentProviderKind, URL, String, String?) async throws -> AgentModelDetails = {
        try await AgentDiscovery.details(kind: $0, baseURL: $1, model: $2, key: $3, session: AgentClient.defaultSession)
    }

    private weak var editor: EditorWindowController?
    private(set) var session: AgentSession?
    private var signature = ""
    private var permission = AgentPermission.read
    private var connecting: Task<Void, Never>?
    private var configured = false
    private var context: (name: String, text: String)?
    private var pending: (() -> Void)?
    private var live: AgentText?
    var isShown: () -> Bool = { true }
    var reveal: () -> Void = {}

    private let scroll = NSScrollView()
    private let transcript = AgentColumn(spacing: 10)
    let input = AgentInput(frame: NSRect(x: 0, y: 0, width: 240, height: 60))
    let permissionButton = NSButton()
    let sendButton = NSButton()
    private let modelLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let statusRow = NSStackView()
    private let contextButton = NSButton()

    var busy: Bool { connecting != nil || session?.running == true }
    var cards: [NSView] { transcript.arrangedSubviews }

    init(editor: EditorWindowController) {
        self.editor = editor
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 500))
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: AgentSettings.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applyFont), name: .settingsChanged, object: nil)
        applyFont()
        settingsChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        transcript.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        scroll.documentView = transcript
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        spinner.style = .spinning
        spinner.controlSize = .small
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusRow.setViews([spinner, statusLabel], in: .leading)
        statusRow.spacing = 6
        statusRow.isHidden = true

        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderColor = .separatorColor
        box.fillColor = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0, alpha: 0.22) : NSColor(white: 1, alpha: 0.7) }
        box.contentViewMargins = .zero

        input.isRichText = false
        input.allowsUndo = true
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.isAutomaticSpellingCorrectionEnabled = false
        input.drawsBackground = false
        input.isVerticallyResizable = true
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.textContainerInset = NSSize(width: 4, height: 7)
        input.placeholder = L("依頼を入力（⇧Return で送信）")
        input.setAccessibilityLabel(L("メッセージ"))
        input.delegate = self
        input.onSend = { [weak self] in self?.submit() }
        let field = NSScrollView()
        field.documentView = input
        field.drawsBackground = false
        field.hasVerticalScroller = true
        field.autohidesScrollers = true

        contextButton.isBordered = false
        contextButton.imagePosition = .imageLeading
        contextButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: L("選択範囲を外す"))
        contextButton.toolTip = "選択範囲を外す"
        contextButton.contentTintColor = .secondaryLabelColor
        contextButton.cell?.lineBreakMode = .byTruncatingMiddle
        contextButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        contextButton.target = self
        contextButton.action = #selector(clearContext)
        contextButton.isHidden = true

        permissionButton.bezelStyle = .rounded
        permissionButton.controlSize = .small
        permissionButton.imagePosition = .imageLeading
        permissionButton.target = self
        permissionButton.action = #selector(choosePermission)
        permissionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        permissionButton.setContentHuggingPriority(.required, for: .horizontal)
        modelLabel.font = .systemFont(ofSize: 10)
        modelLabel.textColor = .secondaryLabelColor
        modelLabel.alignment = .right
        modelLabel.usesSingleLineMode = true
        modelLabel.maximumNumberOfLines = 1
        modelLabel.lineBreakMode = .byTruncatingHead
        modelLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        modelLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        sendButton.isBordered = false
        sendButton.imagePosition = .imageOnly
        sendButton.target = self
        sendButton.action = #selector(sendOrStop)
        sendButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let bar = NSStackView(views: [permissionButton, modelLabel, sendButton])
        bar.spacing = 6

        let content = box.contentView!
        for view in [contextButton, field, bar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        for view in [scroll, statusRow, box] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let contextHeight = contextButton.heightAnchor.constraint(equalToConstant: 0)
        contextHeight.identifier = "context"
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            transcript.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            transcript.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            transcript.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            statusRow.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4),
            statusRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            statusRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            statusRow.heightAnchor.constraint(equalToConstant: 16),
            box.topAnchor.constraint(equalTo: statusRow.bottomAnchor, constant: 4),
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            box.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            contextHeight,
            contextButton.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            contextButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            contextButton.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -8),
            field.topAnchor.constraint(equalTo: contextButton.bottomAnchor),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            field.heightAnchor.constraint(equalToConstant: 64),
            bar.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 2),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
            sendButton.widthAnchor.constraint(equalToConstant: 26),
            sendButton.heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    @objc private func applyFont() {
        input.font = .systemFont(ofSize: 13)
        input.textColor = .labelColor
        input.insertionPointColor = .labelColor
        input.typingAttributes = AgentText.plain(13)
    }

    private static func settingsSignature() -> String {
        let kind = AgentSettings.kind
        return [kind.rawValue, AgentSettings.url(kind), AgentSettings.model(kind), "\(AgentSettings.context(kind) ?? 0)", "\(AgentSettings.output(kind) ?? 0)",
                "\(AgentSettings.keyVersion)"].joined(separator: "|")
    }

    @objc private func settingsChanged() {
        let kind = AgentSettings.kind
        configured = AgentConnection.validate(AgentSettings.url(kind), kind: kind) != nil && !AgentSettings.model(kind).isEmpty
            && (!kind.needsKey || !(AgentKeychain.key(kind) ?? "").isEmpty)
        if session == nil, connecting == nil { showWelcome() }
        refresh()
    }

    private func showWelcome() {
        clearTranscript()
        guard editor?.projectDirectory != nil else {
            append(AgentText.make(L("AI Agent を使うには、フォルダをプロジェクトとして開いてください。"), color: .secondaryLabelColor))
            return
        }
        guard configured else {
            let card = AgentCard("接続先の設定が必要です", symbol: "gearshape")
            card.note("Claude API のキーを保存するか、この Mac で動く Ollama か LM Studio のモデルを選んでください。")
            card.buttons([AgentButton("設定を開く", primary: true) { [weak self] in self?.openSettings() }])
            append(card)
            return
        }
        append(AgentText.make(L("プロジェクトについて質問するか、変更を依頼してください。ファイルは差分を承認するまで変わりません。"), color: .secondaryLabelColor))
    }

    private func refresh() {
        let running = busy
        let level = session?.permission ?? permission
        let tint = level == .command ? NSColor.systemOrange : .labelColor
        permissionButton.attributedTitle = NSAttributedString(string: L("権限: \(level.title)"), attributes: AgentText.plain(11, color: tint))
        permissionButton.image = NSImage(systemSymbolName: level.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [tint]))
        permissionButton.toolTip = level.detail
        let empty = input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.isEnabled = running || (!empty && configured && editor?.projectDirectory != nil)
        sendButton.image = NSImage(systemSymbolName: running ? "stop.circle.fill" : "arrow.up.circle.fill", accessibilityDescription: L(running ? "停止" : "送信"))?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 20, weight: .medium))
        sendButton.contentTintColor = running ? .systemRed : sendButton.isEnabled ? .controlAccentColor : .tertiaryLabelColor
        sendButton.toolTip = running ? "停止" : configured ? "送信（⇧Return）" : "先に接続先を設定してください"
        let kind = session?.connection.kind ?? AgentSettings.kind, model = session?.connection.model ?? AgentSettings.model(AgentSettings.kind)
        let usage = session?.usage ?? AgentUsage()
        let total = usage.context
        let count = total == 0 ? "" : " · " + (total >= 1000 ? String(format: "%.1fk", Double(total) / 1000) : "\(total)")
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingHead
        style.alignment = .right
        modelLabel.attributedStringValue = NSAttributedString(string: (model.isEmpty ? kind.title : model) + count,
                                                              attributes: AgentText.plain(10, color: .secondaryLabelColor).merging([.paragraphStyle: style]) { $1 })
        modelLabel.toolTip = total == 0 ? kind.title : "\(kind.title) · \(L("入力")) \(usage.input) · \(L("キャッシュ")) \(usage.cacheRead + usage.cacheWrite) · \(L("出力")) \(usage.output)"
        statusLabel.stringValue = connecting != nil ? "接続しています" : session?.status ?? ""
        statusRow.isHidden = !running
        if running { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    func textDidChange(_ notification: Notification) {
        input.needsDisplay = true
        refresh()
    }

    @objc private func sendOrStop() { if busy { stop() } else { submit() } }

    func stop() {
        connecting?.cancel()
        session?.stop()
        pending?()
    }

    func submit() {
        let text = input.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, configured, !text.isEmpty, !input.hasMarkedText(), editor?.projectDirectory != nil else { return }
        if let session, signature == (session.store.file.map { "reopened:" + $0.path } ?? "") || signature == Self.settingsSignature() {
            deliver(text, to: session)
            return
        }
        let changed = session != nil
        connecting = Task { @MainActor in
            do {
                let new = try await self.connect(changed: changed)
                self.connecting = nil
                self.deliver(text, to: new)
            } catch {
                self.connecting = nil
                if (error as? AgentError)?.kind != .cancelled, !(error is CancellationError) { self.agentShow(.error(error.localizedDescription, canRetry: false)) }
                self.refresh()
            }
        }
        refresh()
    }

    private func deliver(_ text: String, to session: AgentSession) {
        session.send(text, context: context)
        input.string = ""
        clearContext()
        refresh()
    }

    private func connect(changed: Bool) async throws -> AgentSession {
        let kind = AgentSettings.kind, model = AgentSettings.model(kind), key = AgentKeychain.key(kind), signed = Self.settingsSignature()
        guard let url = AgentConnection.validate(AgentSettings.url(kind), kind: kind) else { throw AgentError(kind: .setup, message: "接続先の URL が正しくありません。") }
        let project = agentProject.path
        if kind == .claude, !AgentSettings.consented(project) {
            let agreed = await ask(false) { AgentCards.question("Claude API に送信しますか？", "このプロジェクトの依頼と、確認したファイルの内容を Anthropic に送ります。利用料金は API キーの所有者にかかります。",
                                                                yes: "このプロジェクトで許可", no: "やめる", finish: $0) }
            guard agreed else { throw AgentError(kind: .cancelled, message: "停止しました。") }
            AgentSettings.consent(project)
        }
        let details = AgentSettings.apply(try await Self.discover(kind, url, model, key), kind: kind)
        try Task.checkCancellation()
        guard details.limits.maxOutput < details.limits.contextWindow else { throw AgentError(kind: .setup, message: "出力の上限は、文脈の上限より小さくしてください。") }
        let connection = AgentConnection(kind: kind, baseURL: url, model: model, capabilities: details.capabilities, limits: details.limits)
        let made = try AgentSession(host: self, interface: self, connection: connection, key: key, savesHistory: AgentSettings.savesHistory,
                                    patterns: { AgentSettings.excluded }, makeClient: Self.makeClient)
        if session == nil || changed { clearTranscript() }
        if changed { agentShow(.info("接続先の設定が変わったため、新しい会話を始めました。")) }
        if !details.capabilities.toolUse { agentShow(.info(AgentToolbox.withoutTools)) }
        made.setPermission(permission)
        session = made
        signature = signed
        return made
    }

    @objc func newConversation() {
        guard !busy else {
            hint("応答を止めてから操作してください")
            return
        }
        session = nil
        permission = .read
        clearContext()
        showWelcome()
        refresh()
        focus()
    }

    func open(_ file: URL) {
        guard !busy else {
            hint("応答を止めてから操作してください")
            return
        }
        do {
            let saved = try AgentStore.load(file)
            let key = AgentKeychain.key(saved.store.header.connection.kind)
            let made = try AgentSession(host: self, interface: self, saved: saved, key: key, patterns: { AgentSettings.excluded }, makeClient: Self.makeClient)
            clearTranscript()
            replay(saved.events)
            session = made
            permission = .read
            signature = "reopened:" + file.path
            if made.canResume { showResume("前回は応答の途中で終わっています。") }
        } catch { agentShow(.error(error.localizedDescription, canRetry: false)) }
        refresh()
        scrollToEnd()
    }

    private func replay(_ events: [[String: Any]]) {
        for event in events {
            let text = event["text"] as? String ?? event["message"] as? String ?? ""
            switch event["type"] as? String {
            case "prompt": agentShow(.user(text))
            case "message" where event["role"] as? String == "assistant":
                for block in event["content"] as? [[String: Any]] ?? [] {
                    if block["type"] as? String == "text", let text = block["text"] as? String, !text.isEmpty { agentShow(.assistant(text)) }
                    guard block["type"] as? String == "tool_use", let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                    agentShow(.tool(AgentSession.describe(AgentToolCall(id: id, name: name, input: block["input"] as? [String: Any] ?? [:], invalid: nil)), failed: false))
                }
            case "attached": for item in event["items"] as? [String] ?? [] { agentShow(.tool(item, failed: false)) }
            case "stopped": agentShow(.info("停止しました。"))
            case "error": agentShow(.error(text, canRetry: false))
            case "edits":
                for (key, title) in [("applied", "反映しました"), ("rejected", "却下しました"), ("failed", "反映できませんでした"), ("discarded", "未反映のまま破棄しました")] {
                    if let paths = event[key] as? [String], !paths.isEmpty { agentShow(.info("\(title): \(paths.joined(separator: ", "))")) }
                }
            case "undo": agentShow(.info("元に戻しました: \((event["paths"] as? [String] ?? []).joined(separator: ", "))"))
            case "command_changes": agentShow(.info("コマンドによる変更: \((event["paths"] as? [String] ?? []).joined(separator: ", "))"))
            default: break
            }
        }
    }

    @objc func showHistory(_ sender: NSButton) {
        let menu = NSMenu()
        let project = AgentRoot.realPath(agentProject.path) ?? agentProject.path
        let saved = AgentStore.list(project)
        let format = DateFormatter()
        format.dateStyle = .short
        format.timeStyle = .short
        func entry(_ item: AgentStore.Summary, _ handler: @escaping () -> Void) -> NSMenuItem {
            let entry = ClosureMenuItem(title: item.header.id, handler: handler)
            entry.attributedTitle = NSAttributedString(string: "\(item.title)　\(format.string(from: item.modified)) · \(item.header.connection.model)", attributes: [.font: NSFont.menuFont(ofSize: 0)])
            return entry
        }
        for item in saved {
            let made = entry(item) { [weak self] in self?.open(item.file) }
            made.state = item.file.lastPathComponent == session?.store.file?.lastPathComponent ? .on : .off
            menu.addItem(made)
        }
        if saved.isEmpty { menu.addItem(withTitle: "保存した会話はありません", action: nil, keyEquivalent: "") }
        menu.addItem(.separator())
        let log = ClosureMenuItem(title: "送信内容…", symbol: "paperplane") { [weak self] in self?.showSendLog(from: sender) }
        if session == nil { log.action = nil }
        menu.addItem(log)
        if !saved.isEmpty {
            let delete = NSMenuItem(title: "会話を削除", action: nil, keyEquivalent: "")
            let list = NSMenu()
            for item in saved { list.addItem(entry(item) { [weak self] in self?.delete([item.file], title: "この会話を削除しますか？") }) }
            list.addItem(.separator())
            list.addItem(ClosureMenuItem(title: "このプロジェクトの会話をすべて削除…") { [weak self] in self?.delete(saved.map(\.file), title: "このプロジェクトの会話をすべて削除しますか？") })
            delete.submenu = list
            menu.addItem(delete)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func delete(_ files: [URL], title: String) {
        guard !busy, let window else { return hint("応答を止めてから操作してください") }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "削除した会話は元に戻せません。"
        alert.addButton(withTitle: "削除").keyEquivalent = ""
        alert.addButton(withTitle: "キャンセル")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, !self.busy else { return }
            let current = self.session?.store.file?.lastPathComponent
            for file in files {
                do { try AgentStore.delete(file) } catch { self.agentShow(.error(error.localizedDescription, canRetry: false)) }
            }
            if files.contains(where: { $0.lastPathComponent == current }) { self.newConversation() }
        }
    }

    private func showSendLog(from view: NSView) {
        let format = DateFormatter()
        format.dateStyle = .short
        format.timeStyle = .medium
        let lines = (session?.sendLog ?? []).map { item -> String in
            var line = "\(format.string(from: item.date))  \(item.destination)\n  \(item.name)"
            if !item.lines.isEmpty { line += "  (\(item.lines))" }
            line += "  \(ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file))"
            return item.redactions > 0 ? line + "  " + L("伏せ字 \(item.redactions) か所") : line
        }
        let list = NSTextView.scrollableTextView()
        (list.documentView as? NSTextView)?.isEditable = false
        (list.documentView as? NSTextView)?.textContainerInset = NSSize(width: 6, height: 8)
        let text = lines.isEmpty ? L("まだ送信していません") : lines.joined(separator: "\n\n")
        (list.documentView as? NSTextView)?.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: AgentText.plain(11, mono: true)))
        let controller = NSViewController()
        list.frame = NSRect(x: 0, y: 0, width: 440, height: 320)
        controller.view = list
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = list.frame.size
        popover.behavior = .transient
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    @objc private func choosePermission() {
        let menu = NSMenu(), current = session?.permission ?? permission
        for level in AgentPermission.allCases {
            let item = ClosureMenuItem(title: level.title, symbol: level.symbol) { [weak self] in self?.requestPermission(level) }
            item.state = level == current ? .on : .off
            item.toolTip = level.detail
            menu.addItem(item)
        }
        menu.popUp(positioning: menu.items.first { $0.state == .on }, at: .zero, in: permissionButton)
    }

    private func requestPermission(_ level: AgentPermission) {
        let current = session?.permission ?? permission
        guard level.rawValue > current.rawValue, let window else { return apply(level) }
        let alert = NSAlert()
        alert.messageText = "権限を「\(level.title)」に上げますか？"
        alert.informativeText = level.detail
        alert.addButton(withTitle: "変更").keyEquivalent = ""
        alert.addButton(withTitle: "キャンセル")
        alert.beginSheetModal(for: window) { [weak self] in if $0 == .alertFirstButtonReturn { self?.apply(level) } }
    }

    func apply(_ level: AgentPermission) {
        permission = level
        session?.setPermission(level)
        refresh()
    }

    @objc func openSettings() {
        Popups.show("plugin-settings-ai-agent", title: "AI Agent の設定", over: window) { PluginSettingsView(id: "ai-agent") }
    }

    func attach(_ name: String, _ text: String) {
        guard !AgentSecrets.blocked(name, patterns: AgentSettings.excluded) else { return hint("このファイルは秘密情報か除外の設定に当たるため、送れません") }
        context = (name, text)
        contextButton.attributedTitle = NSAttributedString(string: " \(name) · \(L("選択範囲"))", attributes: AgentText.plain(11, color: .secondaryLabelColor))
        contextButton.isHidden = false
        contextButton.constraints.first { $0.identifier == "context" }?.constant = 18
        focus()
    }

    @objc private func clearContext() {
        context = nil
        contextButton.isHidden = true
        contextButton.constraints.first { $0.identifier == "context" }?.constant = 0
    }

    func focus() { window?.makeFirstResponder(input) }
    private func hint(_ text: String) { _ = Toasts.post(text, in: window) }

    private func clearTranscript() {
        live = nil
        transcript.arrangedSubviews.forEach { $0.removeFromSuperview() }
    }

    private func append(_ view: NSView) {
        let follow = atEnd
        transcript.add(view)
        if follow { scrollToEnd() }
    }

    private var atEnd: Bool { transcript.frame.height - scroll.contentView.bounds.maxY < 60 }

    private func scrollToEnd() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutSubtreeIfNeeded()
            let y = max(0, self.transcript.frame.height - self.scroll.contentView.bounds.height)
            self.scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            self.scroll.reflectScrolledClipView(self.scroll.contentView)
        }
    }

    private func ask<T>(_ fallback: T, _ make: (@escaping (T) -> Void) -> AgentCard) async -> T {
        if !isShown() { _ = Toasts.post("AI Agent が確認を待っています", actions: [("開く", { [weak self] in self?.reveal() })], in: editor?.window) }
        return await withCheckedContinuation { continuation in
            var card: AgentCard?
            var done = false
            let finish = { [weak self] (value: T) in
                guard !done else { return }
                done = true
                self?.pending = nil
                card?.removeFromSuperview()
                continuation.resume(returning: value)
            }
            let made = make(finish)
            card = made
            pending = { finish(fallback) }
            transcript.add(made)
            scrollToEnd()
        }
    }

    private func showResume(_ reason: String) {
        let card = AgentCard(nil)
        card.note(reason, color: .labelColor)
        card.buttons([AgentButton("再試行", primary: true) { [weak self, weak card] in
            guard let self, !self.busy, self.session?.canResume == true else { return }
            card?.removeFromSuperview()
            self.session?.resume()
            self.refresh()
        }])
        append(card)
    }

    func agentShow(_ entry: AgentEntry) {
        switch entry {
        case .user(let text):
            let card = AgentCard(nil, tone: .message)
            card.add(AgentText.make(text))
            append(card)
            scrollToEnd()
        case .assistant(let text):
            let body = NSMutableAttributedString(attributedString: renderMarkdown(text))
            while body.string.hasSuffix("\n") { body.deleteCharacters(in: NSRange(location: body.length - 1, length: 1)) }
            append(AgentText(body))
        case .tool(let text, let failed): append(AgentText.make((failed ? "✕ " : "✓ ") + L(text), size: 11, color: failed ? .systemOrange : .secondaryLabelColor))
        case .info(let text): append(AgentText.make(L(text), size: 11, color: .secondaryLabelColor))
        case .error(let text, true): showResume(text)
        case .error(let text, false):
            let card = AgentCard(nil, tone: .warning)
            card.note(text, color: .labelColor)
            append(card)
        case .interrupted(let text):
            append(AgentText.make(text, color: .secondaryLabelColor))
            append(AgentText.make(L("中断: 上の文章は途中で終わっています。次の送信には含めません。"), size: 11, color: .systemOrange))
        case .applied(let edits):
            let owner = session
            append(AgentCards.applied(edits) { [weak self] in self?.undo(owner) { $0.undo(edits) } ?? false })
        case .commandChanges(let changes):
            let owner = session
            append(AgentCards.changes(changes) { [weak self] in self?.undo(owner) { $0.undo(changes) } ?? false })
        }
    }

    private func undo(_ owner: AgentSession?, _ body: (AgentSession) -> [String]) -> Bool {
        guard let owner, !busy else {
            hint("応答を止めてから操作してください")
            return false
        }
        let failures = body(owner)
        if !failures.isEmpty { agentShow(.error(L("元に戻せなかったファイルがあります。") + "\n" + failures.joined(separator: "\n"), canRetry: false)) }
        return true
    }

    func agentStream(_ text: String) {
        guard !text.isEmpty else {
            live?.removeFromSuperview()
            live = nil
            return
        }
        let follow = atEnd
        if live == nil {
            let made = AgentText()
            live = made
            transcript.add(made)
        }
        live?.append(text)
        if follow { scrollToEnd() }
    }

    func agentChanged() { refresh() }

    func agentConfirmSend(_ items: [AgentSendItem]) async -> AgentSendDecision {
        let connection = session?.connection
        let destination = "\(connection?.kind.title ?? "") · \(connection?.model ?? "")"
        return await ask(AgentSendDecision(allowed: [])) { AgentCards.send(items, destination: destination, finish: $0) }
    }

    func agentConfirmEdits(_ edits: [AgentEdit], beforeCommand command: String?) async -> AgentEditDecision {
        await ask(.abort) { AgentCards.edits(edits, command: command, finish: $0) }
    }

    func agentConfirmCommand(_ command: String, reason: String) async -> Bool {
        await ask(false) { AgentCards.command(command, reason: reason, finish: $0) }
    }

    func agentConfirmContinue() async -> Bool {
        await ask(false) { AgentCards.question("続けますか？", "50回のやり取りが終わりました。続けると、さらに料金か時間がかかります。", yes: "続ける", no: "止める", finish: $0) }
    }

    var agentProject: URL { editor?.projectDirectory ?? editor?.baseDirectory ?? URL(fileURLWithPath: NSTemporaryDirectory()) }

    var agentOpenFile: URL? { editor?.fileURL }

    func agentSaveAll() -> String? {
        guard let editor else { return "ウインドウが閉じられています。" }
        return editor.saveAll()?.localizedDescription
    }

    func agentReload(_ paths: [URL]) {
        guard !paths.isEmpty else { return }
        editor?.reloadExternal(Set(paths.flatMap { [$0.standardizedFileURL.path, AgentRoot.realPath($0.path) ?? $0.path] }))
        editor?.refreshGit()
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        stop()
    }
}
