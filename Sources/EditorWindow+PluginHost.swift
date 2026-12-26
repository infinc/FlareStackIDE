import AppKit

extension EditorWindowController: CodeEditing, OverlayHosting, TabClosing {
    var scrollView: NSScrollView { editorScroll }
    var fileURL: URL? { current?.editable == true ? current?.url : nil }
    var tabStrip: TabStrip? { fileTabs }
    var projectDirectory: URL? { root.isDirectory ? baseDirectory : nil }

    var openTexts: [(url: URL, text: String)] {
        return buffers.values.filter { $0.editable }.map { ($0.url, $0.text) }
    }

    var openURLs: [URL] { fileTabs.stack.arrangedSubviews.compactMap { view in tabs.first { $0.value === view }?.key } }

    func isOpen(_ url: URL) -> Bool { buffers[url] != nil }

    func isCurrent(_ url: URL) -> Bool { current.map { $0.url == url || $0 === documents.existing(url) } ?? false }

    func reveal(_ url: URL, range: NSRange) {
        if !isCurrent(url) { open(url) }
        guard isCurrent(url), NSMaxRange(range) <= textView.codeLength else { return }
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        textView.showFindIndicator(for: range)
    }

    private static let overlayID = NSUserInterfaceItemIdentifier("editor.overlay")

    var overlays: [NSView] { bodyHost.superview?.subviews.filter { $0.identifier == Self.overlayID } ?? [] }

    func setOverlayInset(_ inset: CGFloat) {
        overlayInset = inset
        overlayTrailing.forEach { $0.constant = -4 - inset - codeInset }
        if ext?.floating == true { layoutExtensionBar() }
    }

    func addOverlay(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.identifier = Self.overlayID
        bodyHost.superview?.addSubview(view)
        let trailing = view.trailingAnchor.constraint(equalTo: bodyHost.trailingAnchor, constant: -4 - overlayInset - codeInset)
        overlayTrailing.append(trailing)
        NSLayoutConstraint.activate([view.topAnchor.constraint(equalTo: bodyHost.topAnchor, constant: 4), trailing])
        if ext?.floating == true { layoutExtensionBar() }
    }

    func removeOverlay(_ view: NSView) {
        guard view.identifier == Self.overlayID else { return }
        view.removeFromSuperview()
        if ext?.floating == true { layoutExtensionBar() }
    }

    func addTopButton(_ view: NSView) {
        guard view.superview == nil else { return }
        let name = L10n.original(view.toolTip) ?? String(describing: type(of: view))
        placeBigTab(view, id: view.identifier?.rawValue ?? "top.plugin." + name, home: .top)
    }

    func addStripButton(_ view: NSView, id: String, home: BigTabPlacement = .lower) {
        guard view.superview == nil else { return }
        placeBigTab(view, id: id, home: home)
    }

    func pressStripButton(_ id: String) -> Bool {
        guard let button = stripButtons.first(where: { $0.identifier?.rawValue == id }) else { return false }
        Self.press(button)
        return true
    }

    func goBack() { backClicked() }

    func addFeed(_ feed: NSView, button: ToolStripButton?) {
        guard !pluginFeeds.contains(where: { $0.feed === feed }) else { return }
        pluginFeeds.append((feed, button))
        feed.isHidden = true
    }

    func removeFeed(_ feed: NSView) {
        if !feed.isHidden { hideBottom(feed) }
        pluginFeeds.removeAll { $0.feed === feed }
    }

    func toggleTopFeed(_ feed: NSView, height: CGFloat) {
        let open = feed.superview === topFeedHost
        topFeedHost.subviews.forEach { $0.removeFromSuperview() }
        topFeedHeight.constant = open ? 0 : height
        topFeedLine.isHidden = open
        topFeedLineHeight.constant = open ? 0 : 1
        if !open { show(feed, in: topFeedHost) }
    }

    func removeTopFeed(_ feed: NSView) {
        if feed.superview === topFeedHost { toggleTopFeed(feed, height: 0) }
    }

    func toggleBottom(_ feed: NSView) {
        if feed.isHidden { showBottom(feed) } else { hideBottom(feed) }
    }
}
