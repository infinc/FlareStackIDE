import AppKit

extension EditorWindowController {
    private static let frameKey = "Editor.LastFrame"
    private static let fullScreenKey = "Editor.FullScreen"

    func restoreFrame() {
        guard let window else { return }
        let saved = UserDefaults.standard.string(forKey: Self.frameKey).map(NSRectFromString) ?? .zero
        guard saved.width >= window.minSize.width, saved.height >= window.minSize.height else { return window.center() }
        window.setFrame(window.constrainFrameRect(saved, to: window.screen ?? NSScreen.main), display: false)
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        guard UserDefaults.standard.bool(forKey: Self.fullScreenKey), let window, !window.styleMask.contains(.fullScreen) else { return }
        DispatchQueue.main.async { window.toggleFullScreen(nil) }
    }

    func saveFrame() {
        guard let window, !resizingFullScreen, !window.styleMask.contains(.fullScreen) else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.frameKey)
    }

    func windowDidResize(_ notification: Notification) { saveFrame() }

    func windowDidMove(_ notification: Notification) { saveFrame() }

    func windowWillEnterFullScreen(_ notification: Notification) {
        resizingFullScreen = true
        setBackInset(10)
        window?.updateWallpaper(fullScreen: true)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        resizingFullScreen = false
        UserDefaults.standard.set(true, forKey: Self.fullScreenKey)
        window?.updateWallpaper()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        resizingFullScreen = false
        setBackInset(Self.trafficLightInset)
        window.updateWallpaper(fullScreen: false)
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        resizingFullScreen = true
        setBackInset(Self.trafficLightInset)
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        resizingFullScreen = false
        setBackInset(10)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        resizingFullScreen = false
        UserDefaults.standard.set(false, forKey: Self.fullScreenKey)
        window?.updateWallpaper(fullScreen: false)
        saveFrame()
    }

    private func setBackInset(_ inset: CGFloat) {
        func find(_ view: NSView) -> NSLayoutConstraint? {
            view.constraints.first { $0.identifier == Self.backLeadingID } ?? view.subviews.lazy.compactMap(find).first
        }
        guard let content = window?.contentView else { return }
        find(content)?.constant = inset
    }
}
