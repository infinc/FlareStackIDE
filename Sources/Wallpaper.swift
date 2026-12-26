import AppKit
import CryptoKit

enum Wallpaper {
    struct Source: Equatable {
        var url: URL
        var gravity: CALayerContentsGravity
        var fill: NSColor
        var pixels: Int
        var dark: Bool
        var modified: Date?
    }

    private static let queue = DispatchQueue(label: "\(appName).wallpaper", qos: .userInitiated)

    static var directoryOverride: URL?

    static var directory: URL {
        directoryOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("\(appName)/Wallpapers")
    }

    static var chosen: URL? {
        let name = Settings.wallpaperImage
        guard !name.isEmpty, name == (name as NSString).lastPathComponent, !name.hasPrefix(".") else { return nil }
        let url = directory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static var chosenTitle: String? { chosen.map { String($0.lastPathComponent.dropFirst(13)) } }

    static func choose(_ url: URL, keeping kept: Set<String> = []) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let file = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceCreateThumbnailAtIndex(file, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 16] as CFDictionary) != nil else {
            throw NSError(domain: appName, code: 1, userInfo: [NSLocalizedDescriptionKey: L("画像として読めないファイルです")])
        }
        let hash = SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
        let name = "\(hash)-\(url.lastPathComponent.suffix(80))"
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        let keep = kept.union([name, Settings.wallpaperImage])
        for old in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] where !keep.contains(old.lastPathComponent) { try? fm.removeItem(at: old) }
        Settings.wallpaperImage = name
    }

    static func source(for screen: NSScreen) -> Source? {
        if let chosen { return source(chosen, options: [:], screen: screen) }
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        return source(url, options: NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:], screen: screen)
    }

    private static func source(_ url: URL, options: [NSWorkspace.DesktopImageOptionKey: Any], screen: NSScreen) -> Source {
        let scaling = (options[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) } ?? .scaleProportionallyUpOrDown
        let clips = (options[.allowClipping] as? NSNumber)?.boolValue ?? true
        let side = max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor
        return Source(url: url, gravity: gravity(scaling, clips: clips), fill: options[.fillColor] as? NSColor ?? .black, pixels: Int(side * 1.25),
                      dark: UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark",
                      modified: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)
    }

    static func gravity(_ scaling: NSImageScaling, clips: Bool) -> CALayerContentsGravity {
        switch scaling {
        case .scaleAxesIndependently: return .resize
        case .scaleNone: return .center
        default: return clips ? .resizeAspectFill : .resizeAspect
        }
    }

    static func load(_ source: Source, _ done: @escaping (CGImage?) -> Void) {
        queue.async {
            let image = image(source)
            DispatchQueue.main.async { done(image) }
        }
    }

    static func image(_ source: Source) -> CGImage? {
        guard let file = CGImageSourceCreateWithURL(source.url as CFURL, nil), CGImageSourceGetCount(file) > 0 else { return nil }
        let index = index(file, dark: source.dark)
        if source.gravity == .center { return CGImageSourceCreateImageAtIndex(file, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
        return CGImageSourceCreateThumbnailAtIndex(file, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: source.pixels,
        ] as CFDictionary)
    }

    private static func index(_ file: CGImageSource, dark: Bool) -> Int {
        guard let metadata = CGImageSourceCopyMetadataAtIndex(file, 0, nil) else { return 0 }
        for name in ["apr", "solar", "h24"] {
            guard let text = CGImageMetadataCopyStringValueWithPath(metadata, nil, "apple_desktop:\(name)" as CFString) as String?, let data = Data(base64Encoded: text),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let found = (plist["ap"] as? [String: Any] ?? plist)[dark ? "d" : "l"] as? Int, (0..<CGImageSourceGetCount(file)).contains(found) else { continue }
            return found
        }
        return 0
    }
}

final class WallpaperView: NSView {
    private(set) var source: Wallpaper.Source?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = true
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ next: Wallpaper.Source, scale: CGFloat) {
        guard next != source else { return }
        source = next
        Wallpaper.load(next) { [weak self] image in
            guard let self, self.source == next else { return }
            guard let image else { return self.removeFromSuperview() }
            self.layer?.contentsGravity = next.gravity
            self.layer?.contentsScale = scale
            self.layer?.backgroundColor = next.fill.cgColor
            self.layer?.contents = image
        }
    }
}

extension NSWindow {
    func updateWallpaper(fullScreen: Bool? = nil) {
        guard let content = contentView else { return }
        let current = content.subviews.lazy.compactMap { $0 as? WallpaperView }.first
        guard fullScreen ?? styleMask.contains(.fullScreen), Settings.fullScreenWallpaper, Settings.anyTranslucent,
              let screen = screen ?? NSScreen.main, let source = Wallpaper.source(for: screen) else {
            current?.removeFromSuperview()
            return
        }
        let view = current ?? WallpaperView(frame: content.bounds)
        if current == nil { content.addSubview(view, positioned: .below, relativeTo: nil) }
        view.show(source, scale: screen.backingScaleFactor)
    }
}
