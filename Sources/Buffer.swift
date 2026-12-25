import AppKit

final class FileNode {
    let url: URL
    let isDirectory: Bool
    private var cached: [FileNode]?

    init(url: URL) {
        self.url = url
        isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    static let hiddenNames: Set<String> = [".DS_Store", ".git"]

    var children: [FileNode] {
        if let cached { return cached }
        let urls = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let nodes = urls.filter { !FileNode.hiddenNames.contains($0.lastPathComponent) }.map(FileNode.init).sorted {
            $0.isDirectory != $1.isDirectory ? $0.isDirectory
                : $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
        cached = nodes
        return nodes
    }

    func invalidate() { cached = nil }

    func loadedChild(_ name: String) -> FileNode? { cached?.first { $0.url.lastPathComponent == name } }

    var isLoaded: Bool { cached != nil }

    func refresh() {
        guard let old = cached else { return }
        let existing = Dictionary(old.map { ($0.url.standardizedFileURL, $0) }, uniquingKeysWith: { a, _ in a })
        cached = nil
        cached = children.map { existing[$0.url.standardizedFileURL] ?? $0 }
        cached?.forEach { $0.refresh() }
    }
}

protocol BufferViewing: AnyObject {
    var bufferTextView: NSTextView { get }
    func bufferEditedElsewhere(_ buffer: Buffer)
}

struct SaveConflict: LocalizedError {
    enum Kind { case changed, deleted }
    let buffer: Buffer
    let kind: Kind

    var errorDescription: String? {
        let name = buffer.url.lastPathComponent
        return kind == .changed ? "「\(name)」はほかのアプリで変更されているため、上書きしませんでした。" : "「\(name)」は削除または移動されているため、保存しませんでした。"
    }
}

struct DiskStamp: Equatable {
    var size: Int
    var date: Date

    init?(_ url: URL) {
        var url = url.resolvingSymlinksInPath()
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let date = values.contentModificationDate else { return nil }
        self.size = size
        self.date = date
    }
}

private final class BufferAgent: NSObject, NSTextViewDelegate {
    static let shared = BufferAgent()
    private let blank = NSTextStorage()
    private let textView: NSTextView
    private weak var buffer: Buffer?

    override init() {
        let layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 100, height: 100))
        layout.backgroundLayoutEnabled = false
        layout.addTextContainer(container)
        blank.addLayoutManager(layout)
        textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 100), textContainer: container)
        super.init()
        textView.isRichText = false
        textView.allowsUndo = true
        textView.delegate = self
    }

    func undoManager(for view: NSTextView) -> UndoManager? { buffer?.undo }

    func edit(_ buffer: Buffer, _ edits: [(range: NSRange, text: String)], name: String?) -> Bool {
        guard !edits.isEmpty, let layout = textView.layoutManager else { return false }
        self.buffer = buffer
        blank.removeLayoutManager(layout)
        buffer.storage.addLayoutManager(layout)
        defer {
            textView.breakUndoCoalescing()
            buffer.storage.removeLayoutManager(layout)
            blank.addLayoutManager(layout)
            self.buffer = nil
        }
        let sorted = edits.sorted { $0.range.location < $1.range.location }
        guard textView.shouldChangeText(inRanges: sorted.map { NSValue(range: $0.range) }, replacementStrings: sorted.map(\.text)) else { return false }
        let attributes = CodeView.attributes
        buffer.storage.beginEditing()
        for edit in sorted.reversed() { buffer.storage.replaceCharacters(in: edit.range, with: NSAttributedString(string: edit.text, attributes: attributes)) }
        buffer.storage.endEditing()
        textView.didChangeText()
        if let name { buffer.undo.setActionName(name) }
        return true
    }
}

final class Buffer {
    private(set) var url: URL
    private(set) var id: DocumentID
    let storage = NSTextStorage()
    let undo = UndoManager()
    private(set) var revision = 0
    var dirty = false
    private(set) var missing = false
    var conflictShown = false
    private(set) var editable: Bool
    var format = TextFormat()
    var onStateChange: ((Buffer, Bool) -> Void)?
    var onConflict: ((SaveConflict) -> Void)?
    var savesNow: () -> Bool = { Settings.autosaveImmediate }
    private var announced = 0
    private let viewers = NSHashTable<AnyObject>.weakObjects()
    private var watch: StorageWatch?

    init(url: URL) {
        self.url = url
        id = DocumentID.of(url)
        let stamp = DiskStamp(url)
        let initial: String
        if let data = try? Data(contentsOf: url, options: .mappedIfSafe), let file = TextFile.read(data) {
            initial = file.text
            format = file.format
            editable = true
            if data.isEmpty {
                let config = EditorConfig.of(url)
                if let ending = config.endOfLine { format.lineEnding = ending }
                if let charset = config.charset { format.encoding = charset }
            }
            if data.count <= LocalHistory.maxBytes { baseline = Data(data) }
            remember(data, stamp)
        } else {
            initial = "このファイルは表示できません。"
            editable = false
        }
        storage.mutableString.setString(initial)
        watch = StorageWatch(storage) { [weak self] _ in self?.revision += 1 }
    }

    var text: String {
        get { storage.string }
        set {
            storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: NSAttributedString(string: newValue, attributes: CodeView.attributes))
            undo.removeAllActions()
        }
    }

    func reopen(as encoding: TextEncoding) throws {
        let stamp = DiskStamp(url)
        guard let data = try? Data(contentsOf: url), let file = TextFile.read(data, encoding: encoding) else {
            throw TextFile.failure("\(encoding.title) として読み込めませんでした。")
        }
        text = file.text
        format = file.format
        editable = true
        dirty = false
        remember(data, stamp)
        didEdit(origin: nil)
    }

    private var baseline: Data?
    private var disk: (stamp: DiskStamp, hash: String)?
    private var pendingSave: DispatchWorkItem?
    private var autosaveFailed = false

    private func remember(_ data: Data, _ stamp: DiskStamp?) {
        disk = stamp.map { ($0, PluginTrust.sha256(data)) }
        missing = false
        conflictShown = false
    }

    func move(to url: URL) {
        self.url = url
        id = DocumentID.of(url)
        missing = false
    }

    func attach(_ viewer: BufferViewing) { viewers.add(viewer) }

    func detach(_ viewer: BufferViewing) { viewers.remove(viewer) }

    private var shown: [BufferViewing] { viewers.allObjects.compactMap { $0 as? BufferViewing }.filter { $0.bufferTextView.textStorage === storage } }

    func didEdit(origin: BufferViewing?) {
        guard announced != revision else { return }
        announced = revision
        for viewer in shown where viewer !== origin { viewer.bufferEditedElsewhere(self) }
    }

    func touch(origin: BufferViewing?) {
        if editable {
            if savesNow() {
                scheduleSave()
                onStateChange?(self, false)
            } else if !dirty {
                dirty = true
                onStateChange?(self, false)
            }
        }
        didEdit(origin: origin)
    }

    @discardableResult
    func edit(_ edits: [(range: NSRange, text: String)], name: String? = nil) -> Bool {
        let views = shown.map { ($0.bufferTextView, $0.bufferTextView.selectedRanges.map(\.rangeValue)) }
        let sorted = edits.sorted { $0.range.location < $1.range.location }
        guard BufferAgent.shared.edit(self, sorted, name: name) else { return false }
        func shift(_ index: Int) -> Int {
            var delta = 0
            for edit in sorted {
                let length = (edit.text as NSString).length
                if index >= NSMaxRange(edit.range) { delta += length - edit.range.length } else {
                    return index > edit.range.location ? edit.range.location + delta + min(index - edit.range.location, length) : index + delta
                }
            }
            return index + delta
        }
        for (view, ranges) in views {
            view.setSelectedRanges(ranges.map { range in
                let start = shift(range.location)
                return NSValue(range: NSRange(location: start, length: max(shift(NSMaxRange(range)) - start, 0)))
            }, affinity: .downstream, stillSelecting: false)
        }
        return true
    }

    func replace(with new: String, name: String? = nil) {
        guard let change = Self.difference(storage.mutableString, new as NSString) else { return }
        edit([change], name: name)
        didEdit(origin: nil)
    }

    static func difference(_ old: NSString, _ new: NSString) -> (range: NSRange, text: String)? {
        let limit = min(old.length, new.length)
        var head = 0
        while head < limit, old.character(at: head) == new.character(at: head) { head += 1 }
        var tail = 0
        while tail < limit - head, old.character(at: old.length - 1 - tail) == new.character(at: new.length - 1 - tail) { tail += 1 }
        let range = NSRange(location: head, length: old.length - head - tail)
        let length = new.length - head - tail
        return range.length == 0 && length == 0 ? nil : (range, new.substring(with: NSRange(location: head, length: length)))
    }

    @discardableResult
    func reloadFromDisk() -> Bool {
        let stamp = DiskStamp(url)
        guard let data = try? Data(contentsOf: url), let file = TextFile.read(data, encoding: format.encoding) else { return false }
        cancelSave()
        replace(with: file.text, name: "外部の変更")
        format = file.format
        remember(data, stamp)
        dirty = false
        autosaveFailed = false
        return true
    }

    var conflict: SaveConflict.Kind? {
        guard let disk else { return nil }
        guard let now = DiskStamp(url) else { return .deleted }
        if now == disk.stamp { return nil }
        guard let data = try? Data(contentsOf: url) else { return .changed }
        guard PluginTrust.sha256(data) == disk.hash else { return .changed }
        self.disk = (now, disk.hash)
        return nil
    }

    func refreshMissing() -> Bool {
        let now = disk != nil && DiskStamp(url) == nil
        defer { missing = now }
        return now != missing
    }

    private func cancelSave() {
        pendingSave?.cancel()
        pendingSave = nil
    }

    func save(atomically: Bool = true, force: Bool = false) throws {
        cancelSave()
        let snapshot = text, saved = revision
        if !force, let kind = conflict, kind == .deleted || (try? Data(contentsOf: url)) != (try? TextFile.encode(snapshot, format: format)) {
            let error = SaveConflict(buffer: self, kind: kind)
            Recovery.stash(url, text: snapshot, reason: error.localizedDescription)
            throw error
        }
        let data: Data
        do {
            data = try TextFile.write(snapshot, to: url, format: format, atomically: atomically)
        } catch {
            Recovery.stash(url, text: snapshot, reason: error.localizedDescription)
            throw error
        }
        Recovery.clear(url)
        remember(data, DiskStamp(url))
        dirty = revision != saved
        autosaveFailed = false
        LocalHistory.record(url, data: data, previous: baseline)
        baseline = nil
    }

    func scheduleSave() {
        dirty = true
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingSave != nil else { return }
            if self.shown.contains(where: { $0.bufferTextView.hasMarkedText() }) { return self.scheduleSave() }
            do { try self.save() } catch {
                self.dirty = true
                if !self.autosaveFailed {
                    self.autosaveFailed = true
                    let conflict = error as? SaveConflict
                    Toasts.post("「\(self.url.lastPathComponent)」を自動保存できませんでした", message: error.localizedDescription,
                                actions: conflict.map { found in [("確認…", { [weak self] in self?.onConflict?(found) })] } ?? [])
                }
            }
            self.onStateChange?(self, true)
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    var changedOnDisk: Bool {
        guard let disk, let now = DiskStamp(url) else { return true }
        return now != disk.stamp
    }

    func diskText() -> String? { TextFile.read(url, encoding: format.encoding)?.text }
}

final class ToolStripButton: NSButton {
    var active = false { didSet { needsDisplay = true } }
    private var symbol = ""
    private var width: NSLayoutConstraint!
    private var height: NSLayoutConstraint!

    convenience init(symbol: String, tip: String, target: AnyObject, action: Selector) {
        self.init(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!, target: target, action: action)
        self.symbol = symbol
        isBordered = false
        toolTip = tip
        translatesAutoresizingMaskIntoConstraints = false
        width = widthAnchor.constraint(equalToConstant: 30)
        height = heightAnchor.constraint(equalToConstant: 30)
        NSLayoutConstraint.activate([width, height])
        applySize()
    }

    func applySize() {
        let side = placement.buttonSide
        width.constant = side
        height.constant = side
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: placement.iconSize, weight: .regular))
    }

    var placement = BigTabPlacement.lower { didSet { applySize(); needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        if active, let accent = Settings.accent {
            accent.withAlphaComponent(0.26).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
            accent.setFill()
            let bar = placement.isLeft ? NSRect(x: 0, y: bounds.height * 0.2, width: 2.5, height: bounds.height * 0.6)
                : NSRect(x: bounds.width * 0.2, y: isFlipped ? bounds.height - 2.5 : 0, width: bounds.width * 0.6, height: 2.5)
            NSBezierPath(roundedRect: bar, xRadius: 1.25, yRadius: 1.25).fill()
        } else if active {
            ButtonHover.activeFill(for: self).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
}
