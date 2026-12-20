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

    private func diffView(_ lines: [ProjectSearch.DiffLine]) -> NSView {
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

    private func applyReplacements(_ plan: [ProjectSearch.Replacement], count: Int) {
        let paths = Set(plan.map { $0.url.standardizedFileURL.path })
        if let error = saveAll() { return showError(error) }
        do {
            let applied = try ProjectSearch.apply(plan)
            reloadExternal(paths)
            let done = plan.filter { applied.written[$0.url] != nil }.reduce(0) { $0 + $1.count }
            var message = "\(applied.written.count) ファイル"
            if !applied.skipped.isEmpty { message += "\n" + skippedMessage("検索の後に変更されたため置換しなかったファイル", applied.skipped) }
            guard !applied.written.isEmpty else {
                Toasts.post("置換しませんでした", message: skippedMessage("検索の後に変更されたため置換しなかったファイル", applied.skipped), in: window)
                return
            }
            Toasts.post("\(done) 件を置換しました", message: message, actions: [("元に戻す", { [weak self] in
                guard let self else { return }
                if let error = self.saveAll() { return self.showError(error) }
                do {
                    let skipped = try ProjectSearch.restore(applied)
                    if !skipped.isEmpty { Toasts.post("一部を元に戻しませんでした", message: self.skippedMessage("置換の後に変更されたため戻さなかったファイル", skipped), in: self.window) }
                } catch { self.showError(error) }
                self.reloadExternal(paths)
            })], in: window)
        } catch {
            reloadExternal(paths)
            showError(error)
        }
    }

    private func skippedMessage(_ title: String, _ urls: [URL]) -> String {
        title + ": " + urls.prefix(5).map { relativePath($0) }.joined(separator: "、")
            + (urls.count > 5 ? "、ほか \(urls.count - 5) 件" : "")
    }
}
