import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class DBConnectionForm: NSObject {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420), styleMask: [.titled], backing: .buffered, defer: true)
    private var profile: DBProfile
    private let isNew: Bool
    private let name = NSTextField(), host = NSTextField(), port = NSTextField(), database = NSTextField(), user = NSTextField(), password = NSSecureTextField(), authority = NSTextField()
    private let kind = NSPopUpButton()
    private let tls = NSButton(checkboxWithTitle: "TLS で暗号化する", target: nil, action: nil)
    private let readOnly = NSButton(checkboxWithTitle: "読み取り専用にする", target: nil, action: nil)
    private let pin = NSTextField(labelWithString: "")
    private let forget = NSButton(title: "登録を解除", target: nil, action: nil)
    private let problem = NSTextField(wrappingLabelWithString: "")
    private var done: ((DBProfile?) -> Void)?

    init(_ profile: DBProfile?) {
        self.profile = profile ?? DBProfile()
        isNew = profile == nil
        super.init()
        build()
    }

    private func build() {
        kind.addItems(withTitles: DBKind.allCases.map(\.title))
        kind.selectItem(at: DBKind.allCases.firstIndex(of: profile.kind) ?? 0)
        kind.target = self
        kind.action = #selector(kindChanged)
        name.stringValue = profile.name
        name.placeholderString = "空ならユーザー名とホスト"
        host.stringValue = profile.host
        port.stringValue = String(profile.port)
        database.stringValue = profile.database
        user.stringValue = profile.user
        password.placeholderString = isNew ? "キーチェーンに保存します" : "変えないときは空のまま"
        authority.stringValue = profile.authority ?? ""
        authority.placeholderString = "空なら macOS の証明書で確かめます"
        tls.state = profile.tls ? .on : .off
        tls.target = self
        tls.action = #selector(check)
        readOnly.state = profile.readOnly ? .on : .off
        pin.lineBreakMode = .byTruncatingMiddle
        pin.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        forget.target = self
        forget.action = #selector(forgetPin)
        forget.controlSize = .small
        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: 11)
        let choose = NSButton(title: "選ぶ…", target: self, action: #selector(chooseFile))
        func row(_ title: String, _ view: NSView) -> [NSView] {
            let label = NSTextField(labelWithString: title)
            label.alignment = .right
            return [label, view]
        }
        let place = NSStackView(views: [host, NSTextField(labelWithString: "ポート"), port])
        port.widthAnchor.constraint(equalToConstant: 64).isActive = true
        host.delegate = self
        let grid = NSGridView(views: [row("種類", kind), row("名前", name), row("ホスト", place), row("データベース", database), row("ユーザー名", user), row("パスワード", password),
                                      row("", tls), row("CA ファイル", NSStackView(views: [authority, choose])), row("登録した証明書", NSStackView(views: [pin, forget])), row("", readOnly), row("", problem)])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.rowAlignment = .firstBaseline
        let cancel = NSButton(title: "キャンセル", target: self, action: #selector(cancel)), save = NSButton(title: "保存", target: self, action: #selector(save))
        cancel.keyEquivalent = "\u{1B}"
        save.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, save]), all = NSStackView(views: [grid, buttons])
        all.orientation = .vertical
        all.spacing = 14
        all.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 16, right: 18)
        NSLayoutConstraint.activate([all.widthAnchor.constraint(equalToConstant: 480), buttons.widthAnchor.constraint(equalTo: grid.widthAnchor), name.widthAnchor.constraint(greaterThanOrEqualToConstant: 280)])
        window.contentView = all
        refresh()
    }

    private func refresh() {
        pin.stringValue = profile.pin ?? "なし"
        forget.isHidden = profile.pin == nil
        check()
    }

    private var draft: DBProfile {
        var made = profile
        made.kind = DBKind.allCases[safe: kind.indexOfSelectedItem] ?? .postgres
        made.name = name.stringValue.trimmingCharacters(in: .whitespaces)
        made.host = host.stringValue.trimmingCharacters(in: .whitespaces)
        made.port = Int(port.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        made.database = database.stringValue.trimmingCharacters(in: .whitespaces)
        made.user = user.stringValue
        made.authority = authority.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? nil : authority.stringValue.trimmingCharacters(in: .whitespaces)
        made.tls = tls.state == .on
        made.readOnly = readOnly.state == .on
        return made
    }

    @objc private func check() {
        let draft = draft, optional = draft.kind == .postgres && DBProfile.isLocal(draft.host)
        tls.isEnabled = optional
        if !optional { tls.state = .on }
    }

    @objc private func kindChanged() {
        if DBKind.allCases.contains(where: { String($0.port) == port.stringValue }) { port.stringValue = String(draft.kind.port) }
        check()
    }

    @objc private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.authority.stringValue = url.path }
        }
    }

    @objc private func forgetPin() {
        profile.pin = nil
        refresh()
    }

    @objc private func cancel() { close(nil) }

    @objc private func save() {
        let made = draft
        if let text = made.problem { problem.stringValue = text; return }
        do {
            try DBStore.put(made)
            profile = made
            if !password.stringValue.isEmpty { try DBKeychain.save(password.stringValue, for: made.id) }
        } catch {
            problem.stringValue = error.localizedDescription
            return
        }
        close(made)
    }

    private func close(_ result: DBProfile?) {
        password.stringValue = ""
        window.sheetParent?.endSheet(window)
        done?(result)
        done = nil
    }

    func begin(in parent: NSWindow, _ done: @escaping (DBProfile?) -> Void) {
        self.done = done
        window.layoutIfNeeded()
        window.setContentSize(window.contentView!.fittingSize)
        parent.beginSheet(window)
        window.makeFirstResponder(isNew ? name : host)
    }
}

extension DBConnectionForm: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) { check() }
}
