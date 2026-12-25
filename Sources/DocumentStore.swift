import AppKit

enum DocumentID: Hashable {
    case file(String)
    case untitled(UUID)

    static func of(_ url: URL) -> DocumentID {
        let real = URL(fileURLWithPath: url.standardizedFileURL.resolvingSymlinksInPath().path)
        if let path = canonical(real) { return .file(path) }
        let parent = real.deletingLastPathComponent()
        return .file(((canonical(parent) ?? parent.path) as NSString).appendingPathComponent(real.lastPathComponent))
    }

    private static func canonical(_ url: URL) -> String? { (try? url.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath }
}

final class DocumentStore {
    private struct Entry { weak var buffer: Buffer? }

    private var table: [DocumentID: Entry] = [:]
    var onChange: ((Buffer, Bool) -> Void)?
    var onConflict: ((SaveConflict) -> Void)?
    var savesNow: () -> Bool = { Settings.autosaveImmediate }

    var all: [Buffer] {
        table = table.filter { $0.value.buffer != nil }
        return table.values.compactMap(\.buffer).sorted { $0.url.path < $1.url.path }
    }

    func existing(_ url: URL) -> Buffer? { table[DocumentID.of(url)]?.buffer }

    func buffer(for url: URL) -> Buffer {
        if let found = existing(url) { return found }
        let made = Buffer(url: url)
        register(made)
        return made
    }

    private func register(_ buffer: Buffer) {
        table[buffer.id] = Entry(buffer: buffer)
        buffer.onStateChange = { [weak self] in self?.onChange?($0, $1) }
        buffer.savesNow = { [weak self] in self?.savesNow() ?? false }
        buffer.onConflict = { [weak self] in self?.onConflict?($0) }
    }

    func move(_ buffer: Buffer, to url: URL) {
        if table[buffer.id]?.buffer === buffer { table[buffer.id] = nil }
        buffer.move(to: url)
        register(buffer)
    }

    func saveAll() -> Error? {
        var first: Error?
        for buffer in all where buffer.dirty && buffer.editable {
            do { try buffer.save() } catch { first = first ?? error }
        }
        return first
    }

    func refreshMissing() -> Bool {
        var changed = false
        for buffer in all where buffer.refreshMissing() { changed = true }
        return changed
    }
}

struct ViewState {
    var ranges: [NSRange]
    var carets: [Int]
    var top: Int
    var offset: CGFloat
    var left: CGFloat
}

final class ViewStates {
    private final class Box { var state: ViewState; init(_ state: ViewState) { self.state = state } }
    private let table = NSMapTable<Buffer, Box>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    subscript(buffer: Buffer) -> ViewState? {
        get { table.object(forKey: buffer)?.state }
        set { if let newValue { table.setObject(Box(newValue), forKey: buffer) } else { table.removeObject(forKey: buffer) } }
    }
}

extension CodeView {
    static func attach(_ textView: NSTextView, to storage: NSTextStorage) {
        guard let layout = textView.layoutManager, layout.textStorage !== storage else { return }
        textView.breakUndoCoalescing()
        lineHeights.setHidden([], for: textView, invalidating: false)
        textView.extraCarets = []
        layout.textStorage?.removeLayoutManager(layout)
        storage.addLayoutManager(layout)
        layout.setTemporaryAttributes([:], forCharacterRange: NSRange(location: 0, length: storage.length))
        textView.setSelectedRange(NSRange(location: 0, length: 0))
    }

    static func viewState(_ textView: NSTextView) -> ViewState {
        var state = ViewState(ranges: textView.selectedRanges.map(\.rangeValue), carets: textView.extraCarets, top: 0, offset: 0, left: 0)
        guard let layout = textView.layoutManager, let container = textView.textContainer, let clip = textView.enclosingScrollView?.contentView,
              textView.codeLength > 0 else { return state }
        state.left = clip.bounds.minX + clip.contentInsets.left
        let y = clip.bounds.minY - textView.textContainerOrigin.y
        guard y > 0 else { return state }
        let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
        state.top = layout.characterIndexForGlyph(at: glyph)
        state.offset = y - layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
        return state
    }

    static func restore(_ state: ViewState?, in textView: NSTextView) {
        guard let state else {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scrollToBeginningOfDocument(nil)
            return
        }
        let length = textView.codeLength
        let ranges = state.ranges.map { range -> NSRange in
            let start = min(range.location, length)
            return NSRange(location: start, length: min(range.length, length - start))
        }
        if state.carets.count > 1 {
            textView.setCarets(state.carets.map { min($0, length) })
        } else {
            textView.setSelectedRanges(ranges.isEmpty ? [NSValue(range: NSRange(location: 0, length: 0))] : ranges.map { NSValue(range: $0) },
                                       affinity: .downstream, stillSelecting: false)
        }
        guard state.top > 0 || state.offset > 0 || state.left > 0, length > 0, let layout = textView.layoutManager,
              let scroll = textView.enclosingScrollView else { return textView.scrollToBeginningOfDocument(nil) }
        let top = min(state.top, length - 1)
        let clip = scroll.contentView
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: top + 1))
        let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: top), effectiveRange: nil)
        if let container = textView.textContainer {
            layout.ensureLayout(forBoundingRect: NSRect(x: 0, y: line.minY, width: clip.bounds.width, height: clip.bounds.height + state.offset), in: container)
        }
        textView.sizeToFit()
        let y = state.top > 0 || state.offset > 0 ? line.minY + state.offset + textView.textContainerOrigin.y : 0
        clip.scroll(to: NSPoint(x: state.left - clip.contentInsets.left, y: max(min(y, textView.frame.height - clip.bounds.height), 0)))
        scroll.reflectScrolledClipView(clip)
    }
}
