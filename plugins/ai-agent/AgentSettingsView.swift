import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class AgentSettingsView: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    private let provider = NSPopUpButton()
    private let url = NSTextField()
    private let model = NSComboBox()
    private let key = NSSecureTextField()
    private let keyState = NSTextField(labelWithString: "")
    private let context = NSTextField()
    private let output = NSTextField()
    private let confirm = NSButton(checkboxWithTitle: "新しいファイルを送る前に確認する", target: nil, action: nil)
    private let history = NSButton(checkboxWithTitle: "会話をこの Mac に保存する", target: nil, action: nil)
    private let exclude = NSTextView.scrollableTextView()
    private let result = NSTextField(wrappingLabelWithString: "")
    private let explanation = AgentText()
    private var keyRow: NSGridRow?
    private var work: Task<Void, Never>?
    private var kind: AgentProviderKind { AgentSettings.kind }

    init() {
        super.init(frame: .zero)
        provider.addItems(withTitles: AgentProviderKind.allCases.map(\.title))
        provider.target = self
        provider.action = #selector(providerChanged)
        for field in [url, model, context, output] as [NSTextField] {
            field.delegate = self
            field.widthAnchor.constraint(equalToConstant: field === context || field === output ? 100 : 240).isActive = true
        }
        context.placeholderString = "自動"
        output.placeholderString = "自動"
        model.completes = false
        key.widthAnchor.constraint(equalToConstant: 170).isActive = true
        keyState.font = .systemFont(ofSize: 11)
        keyState.textColor = .secondaryLabelColor
        for box in [confirm, history] {
            box.target = self
            box.action = #selector(toggled)
        }
        exclude.borderType = .bezelBorder
        exclude.widthAnchor.constraint(equalToConstant: 240).isActive = true
        exclude.heightAnchor.constraint(equalToConstant: 54).isActive = true
        if let text = exclude.documentView as? NSTextView {
            text.isRichText = false
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.isAutomaticQuoteSubstitutionEnabled = false
            text.isAutomaticDashSubstitutionEnabled = false
            text.delegate = self
        }
        result.font = .systemFont(ofSize: 11)
        result.textColor = .secondaryLabelColor
        result.isSelectable = true
        result.preferredMaxLayoutWidth = 400

        func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }
        func small(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: 11)
            field.textColor = .secondaryLabelColor
            return field
        }
        let save = AgentButton("保存") { [weak self] in self?.saveKey() }
        let remove = AgentButton("削除") { [weak self] in self?.removeKey() }
        let grid = NSGridView(views: [
            [label("接続先"), provider],
            [label("URL"), url],
            [label("API キー"), NSStackView(views: [key, save, remove])],
            [NSGridCell.emptyContentView, keyState],
            [label("モデル"), model],
            [label("文脈の上限"), NSStackView(views: [context, small("トークン（1024 以上）")])],
            [label("出力の上限"), NSStackView(views: [output, small("トークン（256 以上）")])],
            [NSGridCell.emptyContentView, NSStackView(views: [AgentButton("モデルの一覧を取得") { [weak self] in self?.loadModels() },
                                                               AgentButton("接続を確認") { [weak self] in self?.test() }])],
            [NSGridCell.emptyContentView, confirm],
            [label("読ませないファイル"), exclude],
            [NSGridCell.emptyContentView, small("1行に1件。例: private/ や *.log")],
            [NSGridCell.emptyContentView, history],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        let stack = NSStackView(views: [grid, result, explanation])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            explanation.widthAnchor.constraint(equalToConstant: 430), widthAnchor.constraint(equalToConstant: 430),
        ])
        explanation.set(Self.explanationText())
        explanation.frame.size.width = 430
        load()
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func explanationText() -> NSAttributedString {
        let lines = [
            "料金: Claude API の利用料金は、API キーの所有者にかかります。",
            "データの保持: Claude Opus 5.6 は、送った内容の30日間の保持が必要なモデルです。データを保持しない契約の組織は、使えるか確認してください。",
            "学習: 保持とは別の話です。商用規約では、顧客の内容をモデルの学習に使わないとされています。",
            "秘密情報: .env や鍵のファイルは読まず、キーらしい値は伏せます。ただし、検出は完全ではありません。",
            "ローカル: Ollama と LM Studio では Anthropic に送りません。ただし、そのソフトがクラウドのモデルを使う場合は、そのソフトの送信先に送られます。",
        ]
        let text = NSMutableAttributedString()
        for line in lines { text.append(NSAttributedString(string: "• " + L(line) + "\n", attributes: AgentText.plain(11, color: .secondaryLabelColor))) }
        for (title, address) in [("データの保持（英語）", "https://platform.claude.com/docs/en/manage-claude/api-and-data-retention"),
                                 ("商用規約（英語）", "https://www.anthropic.com/legal/commercial-terms")] {
            var attributes = AgentText.plain(11)
            attributes[.link] = URL(string: address)
            text.append(NSAttributedString(string: L(title), attributes: attributes))
            text.append(NSAttributedString(string: "　", attributes: AgentText.plain(11)))
        }
        return text
    }

    private func load() {
        provider.selectItem(at: AgentProviderKind.allCases.firstIndex(of: kind) ?? 0)
        url.stringValue = AgentSettings.url(kind)
        url.isEnabled = kind.isLocal
        model.removeAllItems()
        model.addItems(withObjectValues: kind.suggestedModels)
        model.stringValue = AgentSettings.model(kind)
        context.stringValue = AgentSettings.context(kind).map(String.init) ?? ""
        output.stringValue = AgentSettings.output(kind).map(String.init) ?? ""
        confirm.state = AgentSettings.confirmsSend(kind) ? .on : .off
        history.state = AgentSettings.savesHistory ? .on : .off
        (exclude.documentView as? NSTextView)?.string = AgentSettings.excluded.joined(separator: "\n")
        showKeyState()
        result.stringValue = ""
    }

    private func showKeyState() {
        key.stringValue = ""
        key.isEnabled = kind.usesKey
        guard kind.usesKey else {
            keyState.stringValue = "この接続先では使いません"
            return
        }
        let saved = !(AgentKeychain.key(kind) ?? "").isEmpty
        keyState.stringValue = saved ? "キーチェーンに保存済み" : kind.needsKey ? "未設定" : "未設定（認証を使う場合だけ必要）"
    }

    @objc private func providerChanged() {
        work?.cancel()
        window?.makeFirstResponder(nil)
        AgentSettings.set(AgentProviderKind.allCases[provider.indexOfSelectedItem].rawValue, "provider")
        load()
    }

    private func saveKey() {
        guard kind.usesKey, !key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard AgentKeychain.save(key.stringValue, for: kind) else {
            result.stringValue = "キーチェーンに保存できませんでした。"
            return
        }
        AgentSettings.keyVersion += 1
        showKeyState()
    }

    private func removeKey() {
        guard kind.usesKey else { return }
        AgentKeychain.save("", for: kind)
        AgentSettings.keyVersion += 1
        showKeyState()
    }

    @objc private func toggled() {
        AgentSettings.set(confirm.state == .on, "confirm.\(kind.rawValue)")
        AgentSettings.set(history.state == .on, "history")
    }

    func controlTextDidEndEditing(_ notification: Notification) { saveFields() }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.saveFields() }
    }

    private func saveFields() {
        let kind = self.kind
        func store(_ value: String, _ name: String, unless current: String) {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if value != current { AgentSettings.set(value.isEmpty ? nil : value, name + "." + kind.rawValue) }
        }
        if kind.isLocal {
            if AgentConnection.validate(url.stringValue, kind: kind) != nil || url.stringValue.isEmpty { store(url.stringValue, "url", unless: AgentSettings.url(kind)) } else {
                result.stringValue = "URL は、この Mac（localhost）の http か https だけを使えます。"
                url.stringValue = AgentSettings.url(kind)
            }
        }
        store(model.stringValue, "model", unless: AgentSettings.model(kind))
        for (field, name, minimum) in [(context, "context", 1024), (output, "output", 256)] {
            if !field.stringValue.isEmpty, (Int(field.stringValue) ?? 0) < minimum {
                result.stringValue = "上限は \(minimum) 以上の整数で入力してください。"
                field.stringValue = (name == "context" ? AgentSettings.context(kind) : AgentSettings.output(kind)).map(String.init) ?? ""
            }
        }
        store(context.stringValue, "context", unless: AgentSettings.context(kind).map(String.init) ?? "")
        store(output.stringValue, "output", unless: AgentSettings.output(kind).map(String.init) ?? "")
    }

    func textDidChange(_ notification: Notification) {
        guard let text = notification.object as? NSTextView, text === exclude.documentView else { return }
        AgentSettings.set(text.string, "exclude")
    }

    private func request(_ body: @escaping (AgentProviderKind, URL, String?) async throws -> String) {
        window?.makeFirstResponder(nil)
        saveFields()
        let kind = self.kind
        guard let base = AgentConnection.validate(AgentSettings.url(kind), kind: kind) else { return }
        work?.cancel()
        result.stringValue = "接続しています"
        work = Task { @MainActor [weak self] in
            let message: String
            do { message = try await body(kind, base, AgentKeychain.key(kind)) } catch { message = error.localizedDescription }
            if !Task.isCancelled { self?.result.stringValue = message }
        }
    }

    private func loadModels() {
        request { [weak self] kind, base, key in
            let models = try await AgentDiscovery.models(kind: kind, baseURL: base, key: key, session: AgentClient.defaultSession)
            await MainActor.run {
                guard let self, self.kind == kind else { return }
                self.model.removeAllItems()
                self.model.addItems(withObjectValues: models)
                if self.model.stringValue.isEmpty, let first = models.first {
                    self.model.stringValue = first
                    self.saveFields()
                }
            }
            return models.isEmpty ? "モデルが見つかりません。接続先のソフトでモデルを用意してください。" : "\(models.count) 個のモデルを読み込みました。"
        }
    }

    private func test() {
        let name = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            result.stringValue = "モデルを入力してください。"
            return
        }
        request { kind, base, key in
            let details = try await AgentDiscovery.details(kind: kind, baseURL: base, model: name, key: key, session: AgentClient.defaultSession)
            let used = AgentSettings.apply(details, kind: kind)
            var lines = ["接続できました。", details.capabilities.toolUse ? "ツールに対応しています。" : "ツールに対応していないため、ファイルの読み取りだけができます。",
                         "文脈の上限 \(used.limits.contextWindow) · 出力の上限 \(used.limits.maxOutput)"]
            if let maximum = details.modelMaximum, kind.isLocal { lines.append("モデルの最大長 \(maximum)（参考）") }
            return lines.joined(separator: "\n")
        }
    }
}
