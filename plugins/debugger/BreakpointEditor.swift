import AppKit
@testable import FlareStackIDE

final class BreakpointEditor: NSViewController {
    enum Result { case save(BreakpointCondition), remove }

    var onDone: ((Result?) -> Void)?
    private let line: Int
    private let exists: Bool
    private let initial: BreakpointCondition
    private let condition = NSTextField()
    private let hit = NSTextField()
    private let log = NSTextField()

    init(line: Int, exists: Bool, condition: BreakpointCondition) {
        self.line = line
        self.exists = exists
        initial = condition
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(labelWithString: L("\(line) 行目のブレークポイント"))
        title.font = .boldSystemFont(ofSize: 12)
        let fields: [(String, NSTextField, String, String)] = [
            ("条件", condition, "例: x > 3", "supportsConditionalBreakpoints"),
            ("回数", hit, "例: 5（5回目に止まる）", "supportsHitConditionalBreakpoints"),
            ("ログ", log, "例: x = {x}（止まらずに出力）", "supportsLogPoints"),
        ]
        let session = DebuggerPlugin.session
        var rows: [[NSView]] = []
        var unsupported: [String] = []
        for (label, field, placeholder, capability) in fields {
            field.placeholderString = placeholder
            field.widthAnchor.constraint(equalToConstant: 240).isActive = true
            if let session, !session.supports(capability) {
                field.isEnabled = false
                unsupported.append(label)
            }
            let name = NSTextField(labelWithString: label)
            name.alignment = .right
            rows.append([name, field])
        }
        condition.stringValue = initial.condition
        hit.stringValue = initial.hitCondition
        log.stringValue = initial.logMessage
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline

        var views: [NSView] = [title, grid]
        if let session, !unsupported.isEmpty {
            let note = NSTextField(wrappingLabelWithString: L("今のデバッガー（\(session.adapter.name)）は「\(unsupported.joined(separator: "・"))」に対応していません"))
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            note.preferredMaxLayoutWidth = 300
            views.append(note)
        }
        let save = NSButton(title: exists ? "保存" : "ブレークポイントを追加", target: self, action: #selector(saveClicked))
        save.keyEquivalent = "\r"
        save.bezelStyle = .rounded
        var buttons: [NSView] = [save]
        if exists {
            let remove = NSButton(title: "削除", target: self, action: #selector(removeClicked))
            remove.bezelStyle = .rounded
            buttons.insert(remove, at: 0)
        }
        let buttonRow = NSStackView(views: buttons)
        buttonRow.spacing = 8
        views.append(buttonRow)

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        buttonRow.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -14).isActive = true
        view = stack
    }

    @objc private func saveClicked() {
        let trim = { (field: NSTextField) in field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        onDone?(.save(BreakpointCondition(condition: trim(condition), hitCondition: trim(hit), logMessage: trim(log))))
    }

    @objc private func removeClicked() { onDone?(.remove) }
}
