import AppKit

extension EditorWindowController {
    func replaceInProject(_ query: String, with replacement: String, options: ProjectSearch.Options) {
        guard let window else { return }
        if let error = saveAll() { return showError(error) }
        let base = baseDirectory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let plan = ProjectSearch.replacements(query, with: replacement, in: base, options: options)
            DispatchQueue.main.async {
                guard let self else { return }
                let count = plan.reduce(0) { $0 + $1.count }
                guard count > 0 else {
                    Toasts.post("置換する箇所はありません", in: window)
                    return
                }
                let alert = NSAlert()
                alert.messageText = "\(count) 件を置換しますか？"
                alert.informativeText = "\(plan.count) ファイルの差分を確認してください。"
                alert.accessoryView = self.diffView(ProjectSearch.diffPreview(plan, name: { self.relativePath($0) }))
                alert.addButton(withTitle: "置換")
                alert.addButton(withTitle: "キャンセル")
                alert.beginSheetModal(for: window) { response in
                    guard response == .alertFirstButtonReturn else { return }
                    self.applyReplacements(plan, count: count)
                }
            }
        }
    }

    func diffView(_ lines: [ProjectSearch.DiffLine]) -> NSView {
        let text = NSMutableAttributedString()
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        for line in lines {
            let color: NSColor
            switch line.kind {
            case .file: color = .labelColor
            case .removed: color = .systemRed
            case .added: color = .systemGreen
            }
            let face = line.kind == .file ? NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold) : font
            text.append(NSAttributedString(string: line.text + "\n", attributes: [.font: face, .foregroundColor: color]))
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 260))
        let textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = false
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.autoresizingMask = [.width]
        textView.textStorage?.setAttributedString(text)
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        return scroll
    }

    private func applyReplacements(_ replacements: [ProjectSearch.Replacement], count: Int) {
        do {
            var plan = EditPlan(title: "置換")
            for item in replacements { try plan.add(item.url, original: item.original, text: item.text, format: item.format, count: item.count) }
            perform(plan, done: "\(count) 件を置換しました")
        } catch { showError(error) }
    }
}
