import AppKit

extension EditorWindowController {
    var feeds: [(feed: NSView, button: ToolStripButton?)] {
        [(treeFeed as NSView?, folderButton), (pluginFeed, pluginButton), (terminalFeed, terminalButton), (gitFeed, gitButton)]
            .compactMap { pair in pair.0.map { ($0, pair.1) } } + pluginFeeds
    }

    func inUpper(_ view: NSView) -> Bool {
        feeds.first { $0.feed === view }?.button?.isDescendant(of: upperColumn) ?? false
    }

    func closeEmptyLeft() {
        guard !leftPane.isHidden, leftPane.subviews.allSatisfy(\.isHidden) else { return }
        leftPane.isHidden = true
        mainSplit.adjustSubviews()
    }

    func closeFeed(_ feed: NSView) {
        feed.isHidden = true
        feed.removeFromSuperview()
    }

    func showBottom(_ view: NSView) {
        let upper = inUpper(view)
        let height = rightSplit.arrangedSubviews.count > 1 ? editorSplit.frame.height : rightSplit.bounds.height * 0.62
        for (feed, button) in feeds where inUpper(feed) == upper {
            if feed !== view { closeFeed(feed) }
            button?.active = feed === view
        }
        view.isHidden = false
        if upper {
            show(view, in: leftPane)
            rightSplit.adjustSubviews()
            guard leftPane.isHidden else { return }
            leftPane.isHidden = false
            mainSplit.adjustSubviews()
            mainSplit.setPosition(260, ofDividerAt: 0)
        } else {
            if view.superview !== rightSplit {
                view.translatesAutoresizingMaskIntoConstraints = true
                rightSplit.addArrangedSubview(view)
            }
            closeEmptyLeft()
            rightSplit.adjustSubviews()
            rightSplit.setPosition(height, ofDividerAt: 0)
        }
    }

    func hideBottom(_ view: NSView) {
        feeds.first { $0.feed === view }?.button?.active = false
        closeFeed(view)
        closeEmptyLeft()
        rightSplit.adjustSubviews()
        window?.makeFirstResponder(textView)
    }

    func settleFeeds() {
        feeds.filter { !$0.feed.isHidden && ($0.feed.superview === leftPane) != inUpper($0.feed) }.forEach { showBottom($0.feed) }
    }

    @objc func toggleTerminal() {
        if let feed = terminalFeed, !feed.isHidden {
            hideBottom(feed)
            terminalButton.active = false
            return
        }
        let feed: TerminalFeed
        if let existing = terminalFeed {
            feed = existing
        } else {
            feed = TerminalFeed(cwd: baseDirectory.path)
            feed.onRemove = { [weak self] in self?.toggleTerminal() }
            feed.onEmpty = { [weak self, weak feed] in
                guard let self, let feed, self.terminalFeed === feed else { return }
                feed.removeFromSuperview()
                self.terminalFeed = nil
                self.terminalButton.active = false
                self.closeEmptyLeft()
                self.rightSplit.adjustSubviews()
            }
            terminalFeed = feed
        }
        terminalButton.active = true
        showBottom(feed)
        DispatchQueue.main.async { feed.focus() }
    }

    @objc func toggleGit() {
        if let feed = gitFeed, !feed.isHidden {
            hideBottom(feed)
            gitButton.active = false
            return
        }
        let feed: FeedView
        if let existing = gitFeed {
            feed = existing
        } else {
            let reload = FeedView.barButton(symbol: "arrow.clockwise", tip: "再読み込み", target: self, action: #selector(reloadGitReport))
            feed = FeedView(title: "Git", content: gitPanel, extras: [reload])
            feed.onRemove = { [weak self] in self?.toggleGit() }
            gitFeed = feed
        }
        gitButton.active = true
        showBottom(feed)
        reloadGitReport()
    }

    @objc func reloadGitReport() {
        let dir = baseDirectory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let overview = Git.overview(for: dir)
            DispatchQueue.main.async { self?.gitPanel.show(overview) }
        }
    }

    func refreshGit() {
        guard Settings.gitEnabled else {
            git = nil
            branchView.isHidden = true
            outline.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outline.numberOfRows), columnIndexes: IndexSet(integer: 0))
            colorTabs()
            return
        }
        guard !gitRefreshing else { return }
        gitRefreshing = true
        let dir = baseDirectory
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snapshot = Git.snapshot(for: dir)
            DispatchQueue.main.async {
                guard let self else { return }
                self.gitRefreshing = false
                self.gitQuietUntil = Date().addingTimeInterval(1)
                guard Settings.gitEnabled else { return }
                self.git = snapshot
                self.branchLabel.stringValue = snapshot?.branch ?? ""
                self.branchView.isHidden = snapshot == nil
                let rows = IndexSet(integersIn: 0..<self.outline.numberOfRows)
                self.outline.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
                self.colorTabs()
                if self.gitButton.active { self.reloadGitReport() }
            }
        }
    }

    func colorTabs() {
        tabs.forEach { $0.value.tint = gitState($0.key)?.color }
        splitPanes.forEach { $0.colorTabs() }
    }

    func gitState(_ url: URL) -> GitFileState? {
        guard let git, url.isFileURL else { return nil }
        let path = url.standardizedFileURL.path
        let base = root.url.standardizedFileURL.path
        let resolved = path.hasPrefix(base) ? rootResolved + path.dropFirst(base.count) : path
        return git.state(of: resolved)
    }
}
