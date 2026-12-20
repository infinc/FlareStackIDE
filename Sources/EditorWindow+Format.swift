import AppKit

extension EditorWindowController {
    @objc func formatClicked() {
        guard let current else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let reopen = NSMenuItem(title: "文字コードを指定して開き直す", action: nil, keyEquivalent: "")
        let convert = NSMenuItem(title: "文字コードを変えて保存", action: nil, keyEquivalent: "")
        let reopenMenu = NSMenu(), convertMenu = NSMenu()
        for encoding in TextEncoding.all {
            let again = menuItem(encoding.title, #selector(reopenEncoding(_:)), encoding.id)
            again.state = current.editable && current.format.encoding == encoding ? .on : .off
            reopenMenu.addItem(again)
            let save = menuItem(encoding.title, #selector(convertEncoding(_:)), encoding.id)
            save.state = again.state
            convertMenu.addItem(save)
        }
        reopen.submenu = reopenMenu
        convert.submenu = convertMenu
        convert.isEnabled = current.editable
        menu.addItem(reopen)
        menu.addItem(convert)
        menu.addItem(.separator())
        let header = menuItem("改行コード", nil)
        header.isEnabled = false
        menu.addItem(header)
        let mixed = current.editable && current.text.utf8.contains(13)
        if mixed {
            let note = menuItem("混在（選ぶとすべての行をそろえます）", nil)
            note.isEnabled = false
            note.state = .on
            menu.addItem(note)
        }
        for ending in LineEnding.allCases {
            let item = menuItem(ending.title, #selector(lineEndingClicked(_:)), ending.rawValue)
            item.state = !mixed && current.editable && current.format.lineEnding == ending ? .on : .off
            item.isEnabled = current.editable
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: formatButton.bounds.height + 4), in: formatButton)
    }

    @objc private func reopenEncoding(_ sender: NSMenuItem) {
        guard let current, let encoding = TextEncoding.all.first(where: { $0.id == sender.representedObject as? String }) else { return }
        storeCurrent()
        if current.dirty {
            let alert = NSAlert()
            alert.messageText = "未保存の変更を破棄して開き直しますか？"
            alert.informativeText = "「\(current.url.lastPathComponent)」を \(encoding.title) として読み込み直します。"
            alert.addButton(withTitle: "開き直す")
            alert.addButton(withTitle: "キャンセル")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do { try current.reopen(as: encoding) } catch { return showError(error) }
        textView.string = current.text
        open(current.url)
    }

    private func changeFormat(_ change: (inout TextFormat) -> Void) {
        guard let current, current.editable else { return }
        storeCurrent()
        let old = current.format
        change(&current.format)
        do {
            try current.save()
        } catch {
            current.format = old
            showError(error)
        }
        updateTitle()
        refreshGit()
    }

    @objc private func convertEncoding(_ sender: NSMenuItem) {
        guard let encoding = TextEncoding.all.first(where: { $0.id == sender.representedObject as? String }) else { return }
        changeFormat { $0.encoding = encoding }
    }

    @objc private func lineEndingClicked(_ sender: NSMenuItem) {
        guard let ending = (sender.representedObject as? String).flatMap(LineEnding.init) else { return }
        applyLineEnding(ending)
    }

    func applyLineEnding(_ ending: LineEnding) {
        let text = textView.string
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if unified != text {
            let whole = NSRange(location: 0, length: (text as NSString).length)
            if textView.shouldChangeText(in: whole, replacementString: unified) {
                textView.textStorage?.replaceCharacters(in: whole, with: unified)
                textView.didChangeText()
            }
        }
        changeFormat { $0.lineEnding = ending }
    }

    func tabMenu(_ url: URL) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(menuItem("右に開く", #selector(openRightTab(_:)), url))
        if canAddPane { menu.addItem(menuItem("新しい分割で開く", #selector(openNewSplitTab(_:)), url)) }
        if LocalHistory.isTracked(url) { menu.addItem(menuItem("ローカル履歴…", #selector(historyItem(_:)), url)) }
        if let tab = tabs[url], let pin = tab.onPin {
            menu.addItem(.separator())
            menu.addItem(TabItemView.pinItem(tab.pinned, pin))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem("閉じる", #selector(closeTabItem(_:)), url))
        return menu
    }

    @objc private func openRightTab(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { openRight(url) }
    }

    @objc private func closeTabItem(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { closeTab(url) }
    }

    var splitURLs: [URL] { splitPane?.urls ?? [] }

    var splitTextView: NSTextView? { splitPane?.textView }

    var splitFileURL: URL? { splitPane?.fileURL }

    func openRight(_ url: URL) {
        let pane = splitPane ?? makeSplitPane()
        if pane.contains(url) { return pane.select(url) }
        let buffer: Buffer
        if let existing = buffers[url] {
            if selectedURL == url { storeCurrent() }
            buffer = existing
            detachTab(url)
        } else {
            buffer = Buffer(url: url)
        }
        pane.open(buffer)
        updateCloud()
    }

    private func makeSplitPane() -> SplitPane { makePane(first: true) }

    func makePane(first: Bool) -> SplitPane {
        let pane = SplitPane()
        pane.onChange = { [weak self] in self?.updateCloud() }
        pane.onEmpty = { [weak self, weak pane] in if let pane { self?.closePane(pane) } }
        pane.baseDirectory = { [weak self] in self?.projectDirectory }
        pane.tabColor = { [weak self] in self?.gitState($0)?.color }
        pane.onMoveLeft = { [weak self, weak pane] url in
            guard let self, let buffer = pane?.take(url) else { return }
            self.storeCurrent()
            self.buffers[url] = buffer
            self.open(url)
        }
        if first { splitPane = pane } else { extraPanes.append(pane) }
        editorSplit.isVertical = !UserDefaults.standard.bool(forKey: "Editor.SplitStacked")
        editorSplit.addArrangedSubview(pane)
        evenSplits(nil)
        return pane
    }

    @objc func toggleSplitOrientation(_ sender: Any?) {
        let stacked = !UserDefaults.standard.bool(forKey: "Editor.SplitStacked")
        UserDefaults.standard.set(stacked, forKey: "Editor.SplitStacked")
        editorSplit.isVertical = !stacked
        evenSplits(nil)
    }

    func closePane(_ pane: SplitPane) {
        if pane === splitPane {
            splitPane = extraPanes.first
            if !extraPanes.isEmpty { extraPanes.removeFirst() }
        } else {
            extraPanes.removeAll { $0 === pane }
        }
        pane.detachAddons()
        pane.removeFromSuperview()
        evenSplits(nil)
        updateCloud()
        window?.makeFirstResponder(textView)
    }

    func detachTab(_ url: URL) {
        guard let tab = tabs[url] else { return }
        let index = fileTabs.stack.arrangedSubviews.filter { $0 is TabItemView }.firstIndex(of: tab) ?? 0
        tab.removeFromSuperview()
        tabs[url] = nil
        buffers[url] = nil
        windowAddons.each { $0.bufferClosed(url) }
        guard selectedURL == url else { return }
        current = nil
        let remaining = fileTabs.stack.arrangedSubviews.filter { $0 is TabItemView }
        if !remaining.isEmpty, let next = tabs.first(where: { $0.value === remaining[min(index, remaining.count - 1)] })?.key {
            return open(next)
        }
        showEmpty()
    }

    @objc func closeAllTabs() { closeTabs(keeping: []) }

    func closeTabs(keeping kept: Set<URL>) {
        storeCurrent()
        let closing = tabs.keys.filter { !kept.contains($0) }
        for url in closing {
            guard let buffer = buffers[url], buffer.dirty, buffer.editable else { continue }
            do {
                try buffer.save()
            } catch {
                return showError(error)
            }
        }
        for url in closing {
            tabs[url]?.removeFromSuperview()
            tabs[url] = nil
            buffers[url] = nil
            windowAddons.each { $0.bufferClosed(url) }
        }
        updateCloud()
        guard let selectedURL, closing.contains(selectedURL) else { return }
        current = nil
        if let next = openURLs.first { return open(next) }
        showEmpty()
    }
}


enum MixedLineEndings {
    private static var asked: Set<String> = []

    static func lineRanges(in text: String, limit: Int = 300) -> [NSRange] {
        let ns = text as NSString
        guard ns.length > 0, text.utf8.contains(13) else { return [] }
        var result: [NSRange] = []
        var index = 0
        while index < ns.length, result.count < limit {
            let found = ns.range(of: "\r", options: .literal, range: NSRange(location: index, length: ns.length - index))
            guard found.location != NSNotFound else { break }
            let line = ns.lineRange(for: NSRange(location: found.location, length: 0))
            result.append(line)
            index = max(NSMaxRange(line), found.location + 1)
        }
        return result
    }

    static func mark(_ textView: NSTextView) {
        let marks = lineRanges(in: textView.string).map { (range: $0, color: NSColor.systemOrange.withAlphaComponent(0.22)) }
        CodeView.setBackgrounds(marks, owner: "mixed-eol", in: textView)
    }

    static func shouldAsk(_ url: URL, text: String) -> Bool {
        text.utf8.contains(13) && asked.insert(url.path).inserted
    }
}

extension EditorWindowController {
    func confirmMixedLineEndings() {
        guard let current, current.editable, MixedLineEndings.shouldAsk(current.url, text: textView.string) else { return }
        let alert = NSAlert()
        alert.messageText = "改行コードが混在しています"
        alert.informativeText = "「\(current.url.lastPathComponent)」の行末が LF と CRLF などで混ざっています（色付きの行）。そろえて保存しますか？"
        alert.addButton(withTitle: "\(current.format.lineEnding.rawValue) にそろえる")
        alert.addButton(withTitle: "そのまま保存")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        applyLineEnding(current.format.lineEnding)
    }
}
