import AppKit
import ImageIO
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

enum NotebookRender: Equatable {
    case text(String, error: Bool, cut: Bool)
    case image(Data)
    case html(String)
    case svg(String)
    case markdown(String)
    case broken(String)

    static func of(_ output: NotebookOutput) -> [NotebookRender] {
        if let name = output.stream {
            let shown = NotebookText.display(output.text)
            return [.text(shown.text, error: name == "stderr", cut: shown.cut)]
        }
        let raw = output.raw
        if raw["output_type"]?.string == "error" {
            let trace = raw["traceback"]?.items?.compactMap(\.string) ?? []
            let head = "\(raw["ename"]?.string ?? ""): \(raw["evalue"]?.string ?? "")"
            let shown = NotebookText.display(trace.isEmpty ? head : trace.joined(separator: "\n"))
            return [.text(shown.text, error: true, cut: shown.cut)]
        }
        guard let data = raw["data"], data.members != nil else { return [.broken("この出力は表示できません")] }
        let plain = data["text/plain"]?.joined
        func text(_ value: String) -> NotebookRender {
            let shown = NotebookText.display(value)
            return .text(shown.text, error: false, cut: shown.cut)
        }
        for type in ["image/png", "image/jpeg", "image/gif"] {
            guard let value = data[type] else { continue }
            guard let encoded = value.joined, let bytes = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters), size(bytes) != nil else {
                return [.broken("\(type) の画像は表示できません")] + (plain.map { [text($0)] } ?? [])
            }
            return [.image(bytes)]
        }
        if let svg = data["image/svg+xml"]?.joined { return [.svg(svg)] }
        if data["application/vnd.jupyter.widget-view+json"] != nil { return [.broken("ウィジェットには対応していません")] + (plain.map { [text($0)] } ?? []) }
        if let html = data["text/html"]?.joined, html.utf8.count <= NotebookText.limit {
            if html.range(of: "<script", options: .caseInsensitive) != nil, let plain { return [.broken("この出力の表示には JavaScript が必要です"), text(plain)] }
            return [.html(html)]
        }
        if let markdown = data["text/markdown"]?.joined { return [.markdown(NotebookText.display(markdown).text)] }
        if let value = plain ?? data["text/latex"]?.joined { return [text(value)] }
        if let json = data["application/json"] { return [text(json.write(indent: "  "))] }
        return [.broken("この出力は表示できません（\(data.members?.first?.key ?? "")）")]
    }

    static func size(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? CGFloat, let height = facts[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    static let maxSide: CGFloat = 4096

    static func image(_ data: Data) -> NSImage? {
        guard let size = size(data), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(max(size.width, size.height), maxSide)]
        guard size.width * size.height <= 400_000_000, let made = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: made, size: NSSize(width: made.width, height: made.height))
    }
}

enum NotebookANSI {
    private static let colors: [NSColor] = [.systemGray, .systemRed, .systemGreen, .systemOrange, .systemBlue, .systemPurple, .systemTeal, .secondaryLabelColor]

    static func render(_ text: String, font: NSFont, color base: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var color = base, bold = false
        func append(_ part: Substring) {
            guard !part.isEmpty else { return }
            result.append(NSAttributedString(string: String(part), attributes: [
                .foregroundColor: color, .font: bold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font]))
        }
        var rest = text[...]
        while let escape = rest.firstIndex(of: "\u{1B}") {
            append(rest[..<escape])
            rest = rest[rest.index(after: escape)...]
            guard rest.first == "[" else { continue }
            let body = rest.dropFirst()
            guard let end = body.firstIndex(where: { $0.isASCII && ($0.isLetter || $0 == "~") }) else { rest = body; break }
            if body[end] == "m" {
                let codes = body[..<end].split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
                var index = 0
                while index < codes.count {
                    switch codes[index] {
                    case 0: color = base; bold = false
                    case 1: bold = true
                    case 22: bold = false
                    case 30...37: color = colors[codes[index] - 30]
                    case 39: color = base
                    case 90...97: color = colors[codes[index] - 90]
                    case 38, 48: index += codes.indices.contains(index + 1) && codes[index + 1] == 2 ? 4 : 2
                    default: break
                    }
                    index += 1
                }
            }
            rest = body[body.index(after: end)...]
        }
        append(rest)
        return result
    }
}

class NotebookTextView: NSTextView {
    required override init(frame: NSRect, textContainer: NSTextContainer?) { super.init(frame: frame, textContainer: textContainer) }
    required init?(coder: NSCoder) { fatalError() }

    static func make(editable: Bool) -> Self {
        let storage = NSTextStorage(), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 6
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let view = Self(frame: NSRect(x: 0, y: 0, width: 400, height: 20), textContainer: container)
        view.isEditable = editable
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = NSSize(width: 0, height: 4)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.required, for: .vertical)
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        return view
    }

    override var intrinsicContentSize: NSSize {
        guard let layoutManager, let textContainer else { return super.intrinsicContentSize }
        layoutManager.ensureLayout(for: textContainer)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(layoutManager.usedRect(for: textContainer).height) + textContainerInset.height * 2)
    }

    override func didChangeText() {
        super.didChangeText()
        invalidateIntrinsicContentSize()
    }

    override func setFrameSize(_ size: NSSize) {
        let old = frame.width
        super.setFrameSize(size)
        if size.width != old { invalidateIntrinsicContentSize() }
    }
}

enum NotebookOutputView {
    static let textHeight: CGFloat = 420

    static func make(_ render: NotebookRender) -> NSView {
        switch render {
        case .text(let text, let error, let cut):
            let view = NotebookTextView.make(editable: false)
            let font = Settings.font.withSize(max(Settings.fontSize - 1, 10))
            let shown = NSMutableAttributedString(attributedString: NotebookANSI.render(text.hasSuffix("\n") ? String(text.dropLast()) : text, font: font, color: Settings.foreground))
            if cut { shown.append(NSAttributedString(string: "\n…（1 MB を超えたため、続きは表示していません）", attributes: [.foregroundColor: NSColor.systemOrange, .font: font])) }
            view.textStorage?.setAttributedString(shown)
            if error {
                view.drawsBackground = true
                view.backgroundColor = NSColor.systemRed.withAlphaComponent(0.09)
            }
            return shown.string.utf8.count > 4000 || shown.string.utf8.lazy.filter({ $0 == 10 }).count > 24 ? scrolling(view) : view
        case .image(let data):
            guard let image = NotebookRender.image(data) else { return note("画像が大きすぎるため表示できません") }
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyDown
            view.imageAlignment = .alignTopLeft
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            let ratio = view.heightAnchor.constraint(equalTo: view.widthAnchor, multiplier: image.size.height / image.size.width)
            ratio.priority = .defaultHigh
            let width = view.widthAnchor.constraint(equalToConstant: min(image.size.width, 900))
            width.priority = .defaultHigh
            NSLayoutConstraint.activate([ratio, width, view.heightAnchor.constraint(lessThanOrEqualToConstant: 700)])
            return view
        case .html(let html): return NotebookHTML(html: html)
        case .svg(let svg): return NotebookHTML(svg: svg)
        case .markdown(let text):
            let view = NotebookTextView.make(editable: false)
            view.textStorage?.setAttributedString(renderMarkdown(text, size: Settings.fontSize, color: Settings.foreground))
            return view
        case .broken(let reason): return note(reason)
        }
    }

    private static func note(_ text: String) -> NSView {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .systemOrange
        return label
    }

    private static func scrolling(_ view: NotebookTextView) -> NSView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        view.translatesAutoresizingMaskIntoConstraints = true
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.layoutManager?.allowsNonContiguousLayout = true
        scroll.documentView = view
        scroll.heightAnchor.constraint(equalToConstant: textHeight).isActive = true
        return scroll
    }
}
