import AppKit
import JavaScriptCore
import UniformTypeIdentifiers
import WebKit

private var highlighterStops: [ObjectIdentifier: Date] = [:]

enum ScriptTimeLimit {
    static let seconds = 3.0

    private typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void

    @discardableResult
    static func apply(to context: JSContext, seconds: Double = ScriptTimeLimit.seconds) -> Bool {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit"),
              let group = JSContextGetGroup(context.jsGlobalContextRef) else { return false }
        unsafeBitCast(symbol, to: SetLimit.self)(group, seconds, nil, nil)
        return true
    }
}

final class Highlighter {
    private let context = JSContext()!
    private let queue = DispatchQueue(label: "\(appName).highlight", qos: .userInitiated)
    private let function: JSValue
    private let paletteFunction: JSValue?
    private let name: String
    private var palette: [NSColor] = []
    private var paletteDark: Bool?
    private var failures = 0
    private var reported = false
    static let limit = 400_000
    static let windowThreshold = 150_000
    private static let windowMargin = 20_000
    private static let maxFailures = 3

    init?(folder: URL, name: String) {
        let file = folder.appendingPathComponent("main.js")
        guard let script = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        self.name = name
        ScriptTimeLimit.apply(to: context)
        PluginDev.prepare(context, folder: folder)
        context.evaluateScript(script, withSourceURL: file)
        guard context.exception == nil, let highlight = context.objectForKeyedSubscript("highlight"), highlight.isObject else {
            PluginFault.report(name, context.exception?.toString() ?? "highlight が見つかりません")
            return nil
        }
        function = highlight
        paletteFunction = context.objectForKeyedSubscript("palette").flatMap { $0.isObject ? $0 : nil }
    }

    private func colors(dark: Bool) -> [NSColor] {
        if paletteDark != dark {
            paletteDark = dark
            let hexes = paletteFunction?.call(withArguments: [dark])?.toArray() as? [String] ?? []
            palette = hexes.map { NSColor(hex: $0) ?? .textColor }
        }
        return palette
    }

    static func needsWindow(_ length: Int) -> Bool { length > windowThreshold }

    private struct Job {
        let source: String
        let offset: Int
        let length: Int
        let ext: String
        let name: String
        let palette: [NSColor]
    }

    private func prepare(_ text: String, file: URL, visible: NSRange?) -> Job? {
        if failures >= Self.maxFailures {
            guard let stopped = highlighterStops[ObjectIdentifier(self)], Date().timeIntervalSince(stopped) >= 30 else { return nil }
            highlighterStops[ObjectIdentifier(self)] = nil
            failures = 0
        }
        let whole = text as NSString
        let length = whole.length
        var source = text
        var offset = 0
        if Self.needsWindow(length) {
            guard let visible else { return nil }
            let start = max(visible.location - Self.windowMargin, 0)
            let end = min(NSMaxRange(visible) + Self.windowMargin, length)
            let range = whole.lineRange(for: NSRange(location: start, length: max(end - start, 0)))
            source = whole.substring(with: range)
            offset = range.location
        }
        var palette = colors(dark: Settings.editorIsDark)
        if let custom = Settings.tokenPalette {
            for (i, color) in custom.enumerated() where palette.indices.contains(i) { if let color { palette[i] = color } }
        }
        return Job(source: source, offset: offset, length: length, ext: file.pathExtension.lowercased(),
                   name: file.lastPathComponent.lowercased(), palette: palette)
    }

    private func evaluate(_ job: Job) -> (spans: [(range: NSRange, color: NSColor)], exception: String?) {
        context.exception = nil
        let result = function.call(withArguments: [job.source, job.ext, job.name])
        if let exception = context.exception { return ([], exception.toString()) }
        guard let numbers = result?.toArray() as? [NSNumber] else { return ([], nil) }
        var spans: [(range: NSRange, color: NSColor)] = []
        spans.reserveCapacity(numbers.count / 3)
        var i = 0
        while i + 2 < numbers.count {
            let start = numbers[i].intValue + job.offset, count = numbers[i + 1].intValue, kind = numbers[i + 2].intValue
            i += 3
            guard start >= job.offset, count > 0, start + count <= job.length, job.palette.indices.contains(kind) else { continue }
            spans.append((NSRange(location: start, length: count), job.palette[kind]))
        }
        return (spans, nil)
    }

    private func finish(_ exception: String?) {
        guard let exception else {
            failures = 0
            return
        }
        failures += 1
        if failures >= Self.maxFailures { highlighterStops[ObjectIdentifier(self)] = Date() }
        if !reported {
            reported = true
            PluginFault.report(name, exception, stopped: failures >= Self.maxFailures)
        } else if failures >= Self.maxFailures {
            PluginFault.report(name, exception, stopped: true)
        }
    }

    func spans(_ text: String, file: URL, visible: NSRange? = nil) -> [(range: NSRange, color: NSColor)] {
        guard let job = prepare(text, file: file, visible: visible) else { return [] }
        let result = queue.sync { evaluate(job) }
        finish(result.exception)
        return result.spans
    }

    func spans(_ text: String, file: URL, visible: NSRange?, completion: @escaping ([(range: NSRange, color: NSColor)]) -> Void) {
        guard let job = prepare(text, file: file, visible: visible) else { return completion([]) }
        queue.async {
            let result = self.evaluate(job)
            DispatchQueue.main.async {
                self.finish(result.exception)
                completion(result.spans)
            }
        }
    }
}

enum PluginFault {
    private static var shown: Set<String> = []

    static func reset(_ name: String) {
        shown.remove(name)
        shown.remove(name + ".stopped")
    }

    static func report(_ name: String, _ message: String, stopped: Bool = false) {
        if let id = PluginDev.ids.first(where: { PluginStore.installed($0)?.name == name }) { PluginDevLog.add(id, message, error: true) }
        let key = name + (stopped ? ".stopped" : "")
        guard !shown.contains(key) else { return }
        shown.insert(key)
        DispatchQueue.main.async {
            Toasts.post(stopped ? "\(name) を一時的に止めました" : "\(name) でエラーが起きました",
                        message: (stopped ? "エラーが続いたため、30秒止めてから再開します。\n" : "") + message)
        }
    }
}

final class PreviewBackdrop: NSView {
    init(_ content: NSView) {
        super.init(frame: content.frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() { layer?.backgroundColor = Settings.editorFill.cgColor }
}

final class ScriptExtension: NSObject, EditorExtension, WKNavigationDelegate {
    private enum Mode: Int { case code, split, preview }

    let bar = NSView()
    private(set) var floating = false
    private(set) var corner = FloatCorner.bottomRight
    private var minimize = false
    private var hovering = false
    private let images: [NSImage]
    private let single: NSSegmentedControl
    private var barWidth: NSLayoutConstraint!
    private let id: String
    private let barLine = NSBox()
    private let barTitle: NSTextField
    private let modeKey: String
    private let base: URL
    private let context: JSContext
    private let renderer: JSValue
    private static var renderers: [String: (context: JSContext, render: JSValue)] = [:]

    static func discardRenderers(_ id: String) {
        renderers = renderers.filter { !($0.key.components(separatedBy: "\n").first ?? "").hasSuffix("/Plugins/\(id)") }
    }

    private static func projectRoot(of directory: URL) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        var current = directory.standardizedFileURL
        while current.path != "/" && current.path != home {
            if [".git", "package.json"].contains(where: { FileManager.default.fileExists(atPath: current.appendingPathComponent($0).path) }) { return current }
            current = current.deletingLastPathComponent()
        }
        return nil
    }
    private let split = NSSplitView()
    private let code: NSView
    private let preview: WKWebView
    private let backdrop: PreviewBackdrop
    private let modes: NSSegmentedControl
    private var pending: DispatchWorkItem?
    private var latest = ""
    private var mode: Mode
    private var ready = false
    private var queued: String?

    var body: NSView { split }

    init?(info: PluginInfo, folder: URL, file: URL, code: NSView) {
        guard let script = try? String(contentsOf: folder.appendingPathComponent("main.js"), encoding: .utf8) else { return nil }
        let key = folder.path + "\n" + script
        if let cached = Self.renderers[key] {
            (context, renderer) = cached
        } else {
            let context = JSContext()!
            ScriptTimeLimit.apply(to: context)
            PluginDev.prepare(context, folder: folder)
            context.evaluateScript(script, withSourceURL: folder.appendingPathComponent("main.js"))
            if let exception = context.exception, PluginDev.isDevelopment(folder) { PluginDevLog.add(info.id, exception.toString(), error: true) }
            guard context.exception == nil, let render = context.objectForKeyedSubscript("render"), render.isObject else { return nil }
            Self.renderers = Self.renderers.filter { !$0.key.hasPrefix(folder.path + "\n") }
            Self.renderers[key] = (context, render)
            (self.context, renderer) = (context, render)
        }
        base = LocalFileScheme.url(for: file.deletingLastPathComponent())
        self.code = code
        id = info.id
        barTitle = NSTextField(labelWithString: info.name)
        modeKey = "Plugin.\(info.id).Mode"
        mode = Mode(rawValue: UserDefaults.standard.integer(forKey: modeKey)) ?? .code

        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(LocalFileScheme(root: Self.projectRoot(of: file.deletingLastPathComponent())), forURLScheme: LocalFileScheme.scheme)
        preview = WKWebView(frame: .zero, configuration: config)
        backdrop = PreviewBackdrop(preview)
        images = ["doc.plaintext", "rectangle.split.2x1", "eye"].map { PluginStore.symbol($0, size: 12) }
        modes = NSSegmentedControl(images: images, trackingMode: .selectOne, target: nil, action: nil)
        single = NSSegmentedControl(images: [images[0]], trackingMode: .selectOne, target: nil, action: nil)
        super.init()
        single.controlSize = .small
        single.setWidth(28, forSegment: 0)
        single.setImageScaling(.scaleProportionallyDown, forSegment: 0)
        single.selectedSegment = 0
        single.isHidden = true
        single.translatesAutoresizingMaskIntoConstraints = false
        modes.controlSize = .small
        for (i, label) in ["コード", "コード＋プレビュー", "プレビュー"].enumerated() {
            modes.setToolTip(label, forSegment: i)
            modes.setWidth(28, forSegment: i)
            modes.setImageScaling(.scaleProportionallyDown, forSegment: i)
        }
        modes.target = self
        modes.action = #selector(modeChanged)
        modes.translatesAutoresizingMaskIntoConstraints = false

        let title = barTitle
        title.font = .systemFont(ofSize: 11, weight: .medium)
        title.textColor = .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false
        let line = barLine
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        [modes, single, title, line].forEach(bar.addSubview)
        barWidth = bar.widthAnchor.constraint(equalToConstant: 100)
        bar.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        NSLayoutConstraint.activate([
            single.centerXAnchor.constraint(equalTo: bar.centerXAnchor),
            single.centerYAnchor.constraint(equalTo: modes.centerYAnchor),
            modes.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            modes.centerYAnchor.constraint(equalTo: bar.centerYAnchor, constant: -1),
            title.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            title.centerYAnchor.constraint(equalTo: modes.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])

        preview.navigationDelegate = self
        code.removeFromSuperview()
        code.translatesAutoresizingMaskIntoConstraints = true
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(code)
        split.addArrangedSubview(backdrop)
        applySettings()
        apply(mode)
        askHiddenFolder(file.deletingLastPathComponent())
    }

    private func askHiddenFolder(_ folder: URL) {
        guard Self.projectRoot(of: folder) == nil, LocalFileScheme.shouldAsk(folder) else { return }
        Toasts.post("隠しフォルダの画像を表示しますか？", message: folder.path, actions: [("許可", { [weak self] in
            LocalFileScheme.allow(folder)
            guard let self else { return }
            self.update(text: self.latest)
        })])
    }

    var needsText: Bool { mode != .code }

    func update(text: String) {
        latest = text
        pending?.cancel()
        guard mode != .code else { return }
        let work = DispatchWorkItem { [weak self] in self?.render() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    func applySettings() {
        let translucent = Settings.isTranslucent(.editor)
        preview.setValue(!translucent, forKey: "drawsBackground")
        preview.underPageBackgroundColor = translucent ? .clear : Settings.background
        backdrop.needsDisplay = true
        floating = PluginStore.setting(id, "barTransparent") == "true"
        minimize = PluginStore.setting(id, "barMinimize") == "true"
        corner = PluginStore.setting(id, "barPosition").flatMap(FloatCorner.init) ?? .bottomRight
        barWidth.isActive = floating
        updateCollapsed()
        bar.wantsLayer = true
        bar.layer?.cornerRadius = floating ? 7 : 0
        bar.layer?.backgroundColor = floating ? nil : PluginStore.color(id, "barColor")?.cgColor
        bar.appearance = floating ? nil : PluginStore.color(id, "barColor").map { NSAppearance(named: $0.isDark ? .darkAqua : .aqua)! }
        barLine.isHidden = floating
        barTitle.isHidden = floating
        render()
    }

    @objc func mouseEntered(with event: NSEvent) {
        hovering = true
        updateCollapsed()
    }

    @objc func mouseExited(with event: NSEvent) {
        hovering = false
        updateCollapsed()
    }

    private func updateCollapsed() {
        let collapsed = floating && minimize && !hovering
        modes.isHidden = collapsed
        single.isHidden = !collapsed
        single.setImage(images[mode.rawValue], forSegment: 0)
        barWidth.constant = collapsed ? 40 : 100
    }

    private static func css(_ color: NSColor) -> String {
        var rgb = color
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance { rgb = color.usingColorSpace(.sRGB) ?? color }
        return String(format: "rgba(%d,%d,%d,%.3f)", Int(rgb.redComponent * 255), Int(rgb.greenComponent * 255),
                      Int(rgb.blueComponent * 255), rgb.alphaComponent)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private func render() {
        guard mode != .code else { return }
        let settings: [String: Any] = [
            "background": Self.css(Settings.isTranslucent(.editor) ? Settings.background.withAlphaComponent(0) : Settings.background),
            "foreground": Self.css(Settings.foreground),
            "fontSize": Double(max(Settings.fontSize, 12)),
            "fontName": Settings.font.familyName ?? "",
            "dark": Settings.editorIsDark,
        ]
        context.exception = nil
        let result = renderer.call(withArguments: [latest, settings])
        let html: String
        if let exception = context.exception {
            PluginFault.report(barTitle.stringValue, exception.toString())
            html = "<pre style=\"color:#d33;white-space:pre-wrap\">\(Self.escape(exception.toString()))</pre>"
        } else {
            html = result?.toString() ?? ""
        }
        show(html)
    }

    private func show(_ html: String) {
        guard ready else {
            if queued == nil { preview.loadHTMLString(html, baseURL: base) }
            queued = html
            return
        }
        preview.callAsyncJavaScript("document.documentElement.innerHTML = html", arguments: ["html": html],
                                    in: nil, in: .defaultClient, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        if let html = queued {
            queued = nil
            show(html)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url {
            if url.scheme == LocalFileScheme.scheme, url.fragment != nil { return decisionHandler(.allow) }
            if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    @objc private func modeChanged() {
        guard let next = Mode(rawValue: modes.selectedSegment) else { return }
        UserDefaults.standard.set(next.rawValue, forKey: modeKey)
        apply(next)
    }

    private func apply(_ next: Mode) {
        if mode == .code, next != .code, let textView = (code as? NSScrollView)?.documentView as? NSTextView { latest = textView.string }
        mode = next
        modes.selectedSegment = next.rawValue
        updateCollapsed()
        let shown: [NSView] = next == .code ? [code] : next == .preview ? [backdrop] : [code, backdrop]
        if split.arrangedSubviews != shown {
            split.arrangedSubviews.forEach { split.removeArrangedSubview($0); $0.removeFromSuperview() }
            shown.forEach { $0.isHidden = false; split.addArrangedSubview($0) }
        }
        split.adjustSubviews()
        render()
        if next == .split {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.split.layoutSubtreeIfNeeded()
                self.split.setPosition(self.split.bounds.width / 2, ofDividerAt: 0)
            }
        }
        if next != .preview { code.window?.makeFirstResponder((code as? NSScrollView)?.documentView) }
    }
}

final class LocalFileScheme: NSObject, WKURLSchemeHandler {
    static let scheme = "flarestack-file"
    private let root: String?
    private static let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path

    init(root: URL? = nil) {
        self.root = root.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
    }

    private static let allowedKey = "Preview.AllowedFolders"
    private static var asked: Set<String> = []

    static var allowedFolders: [String] {
        get { UserDefaults.standard.stringArray(forKey: allowedKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: allowedKey) }
    }

    private static func resolved(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    private static func isHidden(_ path: String) -> Bool { path.split(separator: "/").contains { $0.hasPrefix(".") } }

    static func isAllowed(_ directory: URL) -> Bool {
        let real = resolved(directory)
        return allowedFolders.contains { real == $0 || real.hasPrefix($0 + "/") }
    }

    static func allow(_ directory: URL) {
        let real = resolved(directory)
        if !allowedFolders.contains(real) { allowedFolders.append(real) }
    }

    static func needsPermission(_ directory: URL) -> Bool {
        let real = resolved(directory)
        return isHidden(real) && !real.hasPrefix(library + "/") && !isAllowed(directory)
    }

    static func shouldAsk(_ directory: URL) -> Bool { needsPermission(directory) && asked.insert(resolved(directory)).inserted }

    func allows(_ path: String) -> Bool {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        if let root { return real == root || real.hasPrefix(root + "/") }
        if real.hasPrefix(Self.library + "/") { return false }
        if Self.isAllowed(URL(fileURLWithPath: real)) { return true }
        return !Self.isHidden(real)
    }

    static func url(for directory: URL) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = ""
        parts.path = directory.standardizedFileURL.path + "/"
        return parts.url ?? directory
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path, allows(path),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let mime = UTType(filenameExtension: (path as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

