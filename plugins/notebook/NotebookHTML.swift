import AppKit
import WebKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class NotebookHTML: NSView, WKNavigationDelegate, WKUIDelegate {
    static let policy = "default-src 'none'; img-src data:; style-src 'unsafe-inline'; frame-src 'none'; form-action 'none'; base-uri 'none'"
    static let blocked = ["https?", "wss?", "ftp", "file", "blob", "flarestack-file"]
    private static var rules: WKContentRuleList?
    static let maxHeight: CGFloat = 600

    private let html: String
    private var web: WKWebView?
    private var started = false
    private var loading = false
    private(set) var finished = false
    private(set) var refused: [String] = []
    private lazy var height = heightAnchor.constraint(equalToConstant: 60)
    var openLink: (URL) -> Void = NotebookHTML.confirm

    init(html: String) {
        self.html = html
        super.init(frame: .zero)
        height.isActive = true
    }

    convenience init(svg: String) {
        self.init(html: "<img alt=\"SVG\" style=\"max-width:100%\" src=\"data:image/svg+xml;base64,\(Data(svg.utf8).base64EncodedString())\">")
    }

    required init?(coder: NSCoder) { fatalError() }

    static func page(_ body: String, color: NSColor) -> String {
        let hex = color.usingColorSpace(.sRGB).map { String(format: "#%02X%02X%02X", Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255)) } ?? "#808080"
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="\(policy)">\
        <style>html{background:transparent}body{margin:4px;color:\(hex);font:12px -apple-system,sans-serif}table{border-collapse:collapse}\
        td,th{padding:3px 8px;border:1px solid rgba(128,128,128,.35);text-align:right}</style></head><body>\(body)</body></html>
        """
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        guard !started else { return }
        DispatchQueue.main.async { [weak self] in self?.start() }
    }

    func start() {
        guard !started else { return }
        started = true
        if let rules = Self.rules { return load(rules) }
        let list = "[" + Self.blocked.map { #"{"trigger":{"url-filter":"^\#($0):"},"action":{"type":"block"}}"# }.joined(separator: ",") + "]"
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "notebook.block", encodedContentRuleList: list) { [weak self] rules, _ in
            DispatchQueue.main.async {
                guard let rules else { self?.fail(); return }
                Self.rules = rules
                self?.load(rules)
            }
        }
    }

    private func fail() {
        let label = NSTextField(labelWithString: "通信の遮断を準備できないため、表示を止めました。")
        label.textColor = .systemRed
        label.frame = bounds.insetBy(dx: 4, dy: 4)
        addSubview(label)
    }

    private func load(_ rules: WKContentRuleList) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(rules)
        let made = WKWebView(frame: bounds, configuration: configuration)
        made.autoresizingMask = [.width, .height]
        made.navigationDelegate = self
        made.uiDelegate = self
        made.setValue(false, forKey: "drawsBackground")
        addSubview(made)
        web = made
        loading = true
        made.loadHTMLString(Self.page(html, color: Settings.foreground), baseURL: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if loading, action.navigationType == .other, action.targetFrame?.isMainFrame == true, action.request.url?.absoluteString == "about:blank" {
            loading = false
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)
        guard let url = action.request.url else { return }
        refused.append(url.absoluteString)
        if action.navigationType == .linkActivated, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { openLink(url) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.isForMainFrame && response.response.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("document.body.scrollHeight + 8", in: nil, in: .defaultClient) { [weak self] result in
            if case .success(let value) = result, let value = value as? NSNumber { self?.height.constant = min(max(CGFloat(truncating: value), 24), Self.maxHeight) }
            self?.finished = true
        }
    }

    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }

    private static func confirm(_ url: URL) {
        let alert = NSAlert()
        alert.messageText = "このリンクを開きますか？"
        alert.informativeText = String(url.absoluteString.prefix(500))
        alert.addButton(withTitle: "開く")
        alert.addButton(withTitle: "キャンセル")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
    }
}
