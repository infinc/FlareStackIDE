import AppKit

extension EditorWindowController {
    func addTab(for url: URL, title: String) {
        if tabs[url] == nil {
            let tab = TabItemView(title: title, closable: true)
            tab.url = url
            tab.toolTip = url.isFileURL ? url.path : title
            tab.onSelect = { [weak self] in
                guard let self, self.selectedURL != url else { return }
                self.open(url)
            }
            tab.onClose = { [weak self] in self?.closeTab(url) }
            if url.isFileURL { tab.contextMenu = { [weak self] in self?.tabMenu(url) } }
            tab.draggable = true
            tab.tint = gitState(url)?.color
            tabs[url] = tab
            fileTabs.stack.addArrangedSubview(tab)
        }
        tabs.forEach { $0.value.selected = $0.key == url }
        if let tab = tabs[url] { fileTabs.reveal(tab) }
    }

    func closeTab(_ url: URL) {
        guard let tab = tabs[url] else { return }
        let index = fileTabs.stack.arrangedSubviews.filter { $0 is TabItemView }.firstIndex(of: tab) ?? 0
        if selectedURL == url { keepView() }
        if let error = saveBeforeClosing([url]) { return showError(error) }
        tab.removeFromSuperview()
        tabs[url] = nil
        buffers[url] = nil
        windowAddons.each { $0.bufferClosed(url) }
        guard selectedURL == url else { updateTitle(); return }
        current = nil
        let remaining = fileTabs.stack.arrangedSubviews.filter { $0 is TabItemView }
        if !remaining.isEmpty,
           let next = tabs.first(where: { $0.value === remaining[min(index, remaining.count - 1)] })?.key {
            open(next)
            return
        }
        showEmpty()
    }

    func saveBeforeClosing(_ urls: [URL]) -> Error? {
        for url in urls {
            guard let buffer = buffers[url], buffer.dirty, buffer.editable, !splitPanes.contains(where: { $0.holds(buffer) }) else { continue }
            do { try buffer.save() } catch { return error }
        }
        return nil
    }

    func updateTitle() {
        guard let current else { return updateCloud() }
        let base = baseDirectory
        var relative = current.url.path
        if relative.hasPrefix(base.path + "/") { relative.removeFirst(base.path.count + 1) }
        fileLabel.stringValue = relative.split(separator: "/").joined(separator: " > ") + (current.missing ? "（\(L("削除されました"))）" : "")
        updateCloud()
    }

    func updateFormat() {
        guard let current, selectedURL == current.url else { return formatButton.isHidden = true }
        formatButton.isHidden = false
        MixedLineEndings.mark(textView)
        let label = !current.editable ? L("文字コード不明")
            : current.text.utf8.contains(13) ? "\(current.format.encoding.short) · \(L("混在"))" : current.format.label
        formatButton.attributedTitle = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: Settings.accent ?? NSColor.secondaryLabelColor])
    }

    func updateCloud() {
        updateFormat()
        let dirty = documents.all.contains { $0.dirty }
        cloudButton.image = Self.cloudImage(dirty ? "icloud.and.arrow.up" : "checkmark.icloud")
        cloudButton.toolTip = (!dirty ? (autosaveOn ? "自動保存済み" : "保存済み") : "未保存") + "（クリックで保存）"
        cloudButton.setAccessibilityLabel(cloudButton.toolTip)
        if let place = bigTabPlacement(of: cloudButton) { fitBigTab(cloudButton, place) }
        window?.isDocumentEdited = dirty
        updateSaveLabel(dirty: dirty)
    }

    private func updateSaveLabel(dirty: Bool) {
        saveFlash?.cancel()
        if dirty {
            wasDirty = true
            saveLabel.stringValue = autosaveOn ? "保存中…" : "未保存"
            saveLabel.textColor = .systemOrange
            saveLabel.isHidden = false
        } else if wasDirty {
            wasDirty = false
            saveLabel.stringValue = "保存しました"
            saveLabel.textColor = .systemGreen
            saveLabel.isHidden = false
            let hide = DispatchWorkItem { [weak self] in self?.saveLabel.isHidden = true }
            saveFlash = hide
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: hide)
        } else {
            saveLabel.isHidden = true
        }
    }

    @discardableResult
    func saveAll() -> Error? {
        let dirty = documents.all.contains { $0.dirty && $0.editable }
        let error = documents.saveAll()
        updateTitle()
        if dirty { refreshGit() }
        return error
    }

    static func cloudImage(_ symbol: String) -> NSImage {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular))!
    }

    @objc func autosave() {
        if let error = saveAll(), window?.attachedSheet == nil { showError(error) }
        refreshGit()
    }

    @objc func autosaveTick() {
        guard let error = saveAll(), window?.attachedSheet == nil else { return }
        guard let conflict = error as? SaveConflict else { return showError(error) }
        guard !conflict.buffer.conflictShown else { return }
        conflict.buffer.conflictShown = true
        Toasts.post("「\(conflict.buffer.url.lastPathComponent)」を自動保存できませんでした", message: conflict.localizedDescription,
                    actions: [("確認…", { [weak self] in self?.resolve(conflict) })], in: window)
    }

    @objc func cloudClicked() {
        if let error = saveAll() { return showError(error) }
        refreshGit()
        Toasts.hint("保存しました", under: cloudButton)
    }

    @objc func saveDocument(_ sender: Any?) {
        if let focused = window?.firstResponder as? NSTextView, focused.isEditable,
           let url = focused === textView ? current?.url : splitPanes.first(where: { $0.textView === focused })?.fileURL {
            focused.cleanUpForSave(file: url, root: projectDirectory)
            if focused === textView { confirmMixedLineEndings() }
        }
        autosave()
    }
}
