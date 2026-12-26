import AppKit
import WebKit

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

    suite("プレビューの背景: 透明化") {
        let saved = Settings.editorSnapshot(), dir = try temporaryFolder(), modeKey = "Plugin.preview-test.Mode"
        defer {
            Settings.restoreEditor(saved)
            UserDefaults.standard.removeObject(forKey: modeKey)
            try? FileManager.default.removeItem(at: dir)
        }
        Settings.restoreEditor([:])
        try Data("function render(t, s) { return `<style>html{background:${s.background}}</style><p>${t}</p>` }".utf8).write(to: dir.appendingPathComponent("main.js"))
        try Data(".".utf8).write(to: dir.appendingPathComponent("package.json"))
        UserDefaults.standard.set(2, forKey: modeKey)
        let info = try JSONDecoder().decode(PluginInfo.self, from: Data(#"{"id":"preview-test","name":"t","version":"1.0","author":"t","symbol":"doc","summary":"","fileExtensions":["md"]}"#.utf8))
        guard let preview = ScriptExtension(info: info, folder: dir, file: dir.appendingPathComponent("a.md"), code: NSScrollView()) else { return check(false, "プレビューを作れる") }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        preview.body.frame = window.contentView!.bounds
        window.contentView!.addSubview(preview.body)
        preview.body.layoutSubtreeIfNeeded()
        guard let backdrop = preview.body.subviews.compactMap({ $0 as? PreviewBackdrop }).first, let web = backdrop.subviews.first as? WKWebView else { return check(false, "土台がある") }
        func alpha() -> CGFloat? {
            backdrop.updateLayer()
            return backdrop.layer?.backgroundColor?.alpha
        }
        func pageAlpha() -> CGFloat? {
            var result: CGFloat?, done = false
            let end = Date().addingTimeInterval(5)
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            web.takeSnapshot(with: nil) { image, _ in
                result = image?.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.colorAt(x: 190, y: 100)?.alphaComponent
                done = true
            }
            while !done, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return result
        }
        check(web.frame, backdrop.bounds, "プレビュー全体を覆う")
        check(alpha(), 1, "透明化がオフなら不透明")
        check(pageAlpha(), 1, "ページも不透明")
        Settings.setTransparencyOn(true, for: .editor)
        Settings.setTransparency(40, for: .editor)
        preview.applySettings()
        check(abs((alpha() ?? 0) - 0.6) < 0.01, "土台が編集画面と同じ透明度")
        check(web.underPageBackgroundColor.alphaComponent, 0, "ページの外は透明")
        check(pageAlpha(), 0, "ページは二重に塗らない")
    }

    suite("全画面の壁紙: 画像の選択") {
        guard let screen = NSScreen.main else { return }
        let saved = Settings.editorSnapshot(), dir = try temporaryFolder()
        Wallpaper.directoryOverride = dir.appendingPathComponent("store")
        defer {
            Settings.restoreEditor(saved)
            Wallpaper.directoryOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }
        Settings.restoreEditor([:])
        func picture(_ name: String, _ color: NSColor) throws -> URL {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            for x in 0..<40 { for y in 0..<30 { rep.setColor(color, atX: x, y: y) } }
            let url = dir.appendingPathComponent(name)
            try rep.representation(using: .png, properties: [:])!.write(to: url)
            return url
        }
        let desktop = Wallpaper.source(for: screen)
        let first = try picture("海.png", .red)
        try Wallpaper.choose(first)
        check(Wallpaper.chosenTitle, "海.png", "選んだ名前")
        let original = Settings.wallpaperImage
        try FileManager.default.removeItem(at: first)
        let source = Wallpaper.source(for: screen)
        check(source?.url, Wallpaper.chosen, "選んだ画像を使う")
        check(source?.gravity, .resizeAspectFill, "画面いっぱいに表示")
        check(source.flatMap(Wallpaper.image)?.width, 40, "元の画像を消しても読める")

        try Wallpaper.choose(try picture("b.png", .green), keeping: [original])
        try Wallpaper.choose(try picture("c.png", .blue), keeping: [original])
        try Wallpaper.choose(try picture("d.png", .white), keeping: [original])
        let names = try FileManager.default.contentsOfDirectory(atPath: Wallpaper.directory.path)
        check(names.count, 3, "使わない画像を残さない")
        check(names.contains(original), "取り消しで戻せる")

        let text = dir.appendingPathComponent("x.png")
        try Data("not image".utf8).write(to: text)
        let before = Settings.wallpaperImage
        check((try? Wallpaper.choose(text)) == nil, "画像でなければ断る")
        check(Settings.wallpaperImage, before, "失敗したら変えない")
        Settings.wallpaperImage = "../x.png"
        check(Wallpaper.chosen == nil, "フォルダの外は読まない")
        Settings.wallpaperImage = "none.png"
        check(Wallpaper.source(for: screen), desktop, "画像がなければ macOS の壁紙")
        check(!SettingsTransfer.isTransferable("Surface.WallpaperImage"), "書き出しに含めない")

        Settings.setTransparencyOn(true, for: .editor)
        let view = PreferencesView()
        view.layoutSubtreeIfNeeded()
        check(view.fittingSize.height <= 470, "設定画面に収まる")
        if let path = ProcessInfo.processInfo.environment["WALLPAPER_SNAPSHOT"], let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}
