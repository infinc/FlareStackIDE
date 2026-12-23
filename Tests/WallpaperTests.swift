import AppKit

func wallpaperTests() {
    suite("全画面の壁紙") {
        _ = NSApplication.shared
        let saved = Settings.editorSnapshot()
        defer { Settings.restoreEditor(saved) }
        Settings.restoreEditor([:])
        check(Settings.fullScreenWallpaper, true, "最初はオン")
        check(Wallpaper.gravity(.scaleProportionallyUpOrDown, clips: true), .resizeAspectFill)
        check(Wallpaper.gravity(.scaleProportionallyUpOrDown, clips: false), .resizeAspect)
        check(Wallpaper.gravity(.scaleAxesIndependently, clips: false), .resize)
        check(Wallpaper.gravity(.scaleNone, clips: true), .center)

        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let editor = EditorWindowController(project: Project(name: "t", path: dir.path)), window = editor.window!, content = window.contentView!
        defer { window.close() }
        func wallpaper() -> WallpaperView? { content.subviews.first as? WallpaperView }
        window.updateWallpaper(fullScreen: true)
        check(wallpaper() == nil, "透明化がオフなら描かない")
        Settings.setTransparencyOn(true, for: .editor)
        check(wallpaper() == nil, "全画面でなければ描かない")
        guard let screen = window.screen ?? NSScreen.main, let source = Wallpaper.source(for: screen), let image = Wallpaper.image(source) else { return print("  壁紙を読めない環境のため省略") }
        check(max(image.width, image.height) <= source.pixels, "画面に合わせて縮小")
        window.updateWallpaper(fullScreen: true)
        check(wallpaper() != nil, "一番後ろに置く")
        check(wallpaper()?.hitTest(.zero) == nil, "クリックを受けない")
        let end = Date().addingTimeInterval(5)
        while wallpaper()?.layer?.contents == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        check(wallpaper()?.layer?.contents != nil, "画像を表示")
        window.updateWallpaper(fullScreen: true)
        check(content.subviews.filter { $0 is WallpaperView }.count, 1, "重ねて置かない")
        Settings.fullScreenWallpaper = false
        check(wallpaper() == nil, "オフにすると消える")
        window.updateWallpaper(fullScreen: true)
        check(wallpaper() == nil, "オフなら描かない")
        check(SettingsTransfer.isTransferable("Surface.FullScreenWallpaper"), "設定の書き出しに含む")
    }
}
