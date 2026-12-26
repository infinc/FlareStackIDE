import AppKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

protocol NotebookObserver: AnyObject {
    func notebookReloaded()
    func notebookCells(_ keys: Set<UUID>)
    func notebookState()
}

final class NotebookSession {
    enum State: Equatable { case none, starting, idle, busy, stopping, dead, missing(String), failed(String) }
    enum Mark: Equatable { case queued, running, failed, interrupted }

    static let pluginID = "notebook"
    private static var all: [String: NotebookSession] = [:]
    private static var closed = NSHashTable<NSWindow>.weakObjects()
    private static var timer: Timer?
    private static var installed = false

    let url: URL
    let store: NotebookStore
    private(set) var document: NotebookDocument
    private(set) var version = 0
    private(set) var state = State.none { didSet { if state != oldValue { each { $0.notebookState() } } } }
    private(set) var marks: [UUID: Mark] = [:]
    private(set) var notice: String?
    private(set) var stuck = false
    private var queue: [(key: UUID, code: String)] = []
    private var active: (key: UUID, code: String, id: String?, replied: Bool, idle: Bool, ok: Bool)?
    private var stale: [UUID: String] = [:]
    private var owners: [String: UUID] = [:]
    private var runs: [UUID: CellRun] = [:]
    private var link: KernelLink?
    private var savedVersion = 0
    private var saveWork: DispatchWorkItem?
    private var lastEvent = Date()
    private let observers = NSHashTable<AnyObject>.weakObjects()
    var makeLink: ((NotebookSession) throws -> KernelLink)
    var saveDelay = 0.5
    private(set) var saveError: String?

    static var isOpen: (URL) -> Bool = { url in
        NSApp.windows.contains { window in
            guard !closed.contains(window), let editor = window.windowController as? EditorWindowController else { return false }
            return editor.buffers[url] != nil || editor.splitPanes.contains { $0.contains(url) }
        }
    }

    static func open(_ url: URL) throws -> NotebookSession {
        let key = url.resolvingSymlinksInPath().standardizedFileURL.path
        if let session = all[key] { return session }
        let session = try NotebookSession(url: url)
        all[key] = session
        install()
        return session
    }

    static var sessions: [NotebookSession] { Array(all.values) }

    private static func install() {
        if timer == nil {
            let made = Timer(timeInterval: 2, repeats: true) { _ in sweep() }
            RunLoop.main.add(made, forMode: .common)
            timer = made
        }
        guard !installed else { return }
        installed = true
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: nil) { note in
            guard let window = note.object as? NSWindow, window.windowController is EditorWindowController else { return }
            sessions.forEach { $0.flush() }
            closed.add(window)
            DispatchQueue.main.async { sweep() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            sessions.forEach {
                $0.flush()
                $0.link?.stopNow()
            }
        }
    }

    static func sweep() {
        for (key, session) in all where !isOpen(session.url) {
            session.flush()
            if session.store.conflict || session.version != session.savedVersion { session.stashUnsaved() }
            session.shutdown()
            all[key] = nil
        }
        if all.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    init(url: URL) throws {
        self.url = url
        store = NotebookStore(url: url)
        document = try NotebookDocument(data: store.read())
        makeLink = NotebookSession.launch
    }

    private struct Problem: LocalizedError {
        let errorDescription: String?
    }

    private static func launch(_ session: NotebookSession) throws -> KernelLink {
        guard let info = PluginStore.installed(pluginID) else { throw Problem(errorDescription: "Notebook プラグインが見つかりません") }
        if let reason = PluginDev.trustIssue(pluginID, info: info, files: ["bridge.py"]) { throw Problem(errorDescription: reason) }
        guard let python = NotebookPython.find(for: session.url, setting: PluginStore.setting(pluginID, "python")) else {
            throw Problem(errorDescription: "python3 が見つかりません。プラグインの設定で Python の場所を指定してください。")
        }
        return KernelBridge(python: python, script: PluginStore.folder(pluginID).appendingPathComponent("bridge.py"),
                            folder: session.url.deletingLastPathComponent(), language: session.document.language, name: session.document.kernelName ?? "python3")
    }

    func observe(_ observer: NotebookObserver) { observers.add(observer) }

    private func each(_ body: (NotebookObserver) -> Void) { observers.allObjects.forEach { ($0 as? NotebookObserver).map(body) } }

    func edited(_ key: UUID) -> Bool { stale[key].map { code in document.index(key).map { document.cells[$0].source != code } ?? false } ?? false }

    // MARK: 編集

    private func touched() {
        version += 1
        scheduleSave()
    }

    func setSource(_ key: UUID, _ text: String) {
        guard let index = document.index(key), document.cells[index].source != text else { return }
        document.cells[index].source = text
        touched()
        each { $0.notebookState() }
    }

    @discardableResult
    func insert(_ kind: NotebookCell.Kind, at index: Int) -> UUID {
        let cell = document.fresh(kind)
        document.cells.insert(cell, at: min(max(index, 0), document.cells.count))
        touched()
        each { $0.notebookReloaded() }
        return cell.key
    }

    func remove(_ key: UUID) -> (NotebookCell, Int)? {
        guard let index = document.index(key) else { return nil }
        let cell = document.cells.remove(at: index)
        queue.removeAll { $0.key == key }
        if active?.key != key { marks[key] = nil }
        touched()
        each { $0.notebookReloaded() }
        return (cell, index)
    }

    func restore(_ cell: NotebookCell, at index: Int) {
        document.cells.insert(cell, at: min(index, document.cells.count))
        touched()
        each { $0.notebookReloaded() }
    }

    func move(_ key: UUID, by offset: Int) {
        guard let index = document.index(key), document.cells.indices.contains(index + offset) else { return }
        document.cells.swapAt(index, index + offset)
        touched()
        each { $0.notebookReloaded() }
    }

    func setKind(_ key: UUID, _ kind: NotebookCell.Kind) {
        guard let index = document.index(key), document.cells[index].kind != kind, active?.key != key else { return }
        queue.removeAll { $0.key == key }
        marks[key] = nil
        document.cells[index].kind = kind
        document.cells[index].outputs = []
        document.cells[index].count = nil
        touched()
        each { $0.notebookReloaded() }
    }

    func clearOutputs() {
        for index in document.cells.indices where document.cells[index].key != active?.key {
            document.cells[index].outputs = []
            document.cells[index].count = nil
        }
        touched()
        each { $0.notebookReloaded() }
    }

    // MARK: 実行

    func run(_ keys: [UUID]) {
        guard !store.conflict else { return }
        for key in keys {
            guard let index = document.index(key), document.cells[index].kind == .code, active?.key != key, !queue.contains(where: { $0.key == key }) else { continue }
            let code = document.cells[index].source
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            queue.append((key, code))
            marks[key] = .queued
        }
        guard !queue.isEmpty else { return }
        flush()
        each { $0.notebookCells(Set(keys)) }
        switch state {
        case .none, .dead, .missing, .failed: startKernel()
        case .idle: next()
        default: break
        }
    }

    private func startKernel() {
        notice = nil
        stuck = false
        do {
            let link = try makeLink(self)
            self.link = link
            link.onEvents = { [weak self, weak link] events in
                guard let self, let link, self.link === link else { return }
                self.receive(events)
            }
            state = .starting
            try link.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 65) { [weak self, weak link] in
                guard let self, let link, self.link === link, self.state == .starting else { return }
                self.lost(.failed("カーネルが 60 秒以内に起動しませんでした"))
            }
        } catch {
            lost(.failed(error.localizedDescription))
        }
    }

    private func next() {
        guard state == .idle, active == nil, let item = queue.first, let link else { return }
        queue.removeFirst()
        active = (item.key, item.code, nil, false, false, false)
        stale[item.key] = item.code
        runs[item.key] = CellRun()
        owners = owners.filter { $0.value != item.key }
        marks[item.key] = .running
        if let index = document.index(item.key) {
            document.cells[index].outputs = []
            document.cells[index].count = nil
        }
        touched()
        state = .busy
        lastEvent = Date()
        each { $0.notebookCells([item.key]) }
        link.execute(item.code, key: item.key.uuidString)
    }

    private func receive(_ events: [KernelEvent]) {
        var changed: Set<UUID> = []
        let link = self.link
        for event in events {
            guard self.link === link else { break }
            lastEvent = Date()
            handle(event, &changed)
        }
        if !changed.isEmpty {
            touched()
            each { $0.notebookCells(changed) }
        }
    }

    private func handle(_ event: KernelEvent, _ changed: inout Set<UUID>) {
        switch event {
        case .started: break
        case .ready:
            guard state == .starting else { return }
            state = .idle
            next()
        case .sent(let key, let id):
            guard let owner = UUID(uuidString: key) else { return }
            owners[id] = owner
            if active?.key == owner { active?.id = id }
        case .message(let id, let message):
            if message.type == "status" {
                if message.content["execution_state"]?.string == "idle", active?.id == id {
                    active?.idle = true
                    settle(&changed)
                }
                return
            }
            guard let key = owners[id] else { return }
            if message.type == "update_display_data" {
                for index in document.cells.indices where KernelMessages.update(message, cell: &document.cells[index]) { changed.insert(document.cells[index].key) }
                return
            }
            guard let index = document.index(key) else { return }
            var run = runs[key] ?? CellRun()
            if KernelMessages.apply(message, to: &document.cells[index], run: &run) { changed.insert(key) }
            runs[key] = run
            if message.type == "error", message.content["ename"]?.string == "StdinNotImplementedError" { inputRefused() }
        case .reply(let id, let ok, let count):
            guard active?.id == id, let key = active?.key else { return }
            active?.replied = true
            active?.ok = ok
            if let count, let index = document.index(key) { document.cells[index].count = count }
            changed.insert(key)
            settle(&changed)
            let mark = lastEvent
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.settleLate(id, since: mark) }
        case .input(let id):
            guard active?.id == id else { return }
            inputRefused()
            link?.interrupt()
        case .missing(let python): lost(.missing(python))
        case .failed(let message): lost(.failed(message))
        case .died: lost(.dead)
        case .exited(let message):
            if state == .starting { lost(.failed(message.isEmpty ? "カーネルを起動できませんでした" : message)) } else { lost(.dead) }
        }
    }

    private func inputRefused() {
        notice = "input() には対応していません。値はセルの中で変数に入れてください。"
        each { $0.notebookState() }
    }

    private func settleLate(_ id: String, since: Date) {
        guard active?.id == id, active?.replied == true else { return }
        guard Date().timeIntervalSince(lastEvent) >= 4.5 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.settleLate(id, since: since) }
            return
        }
        active?.idle = true
        var changed: Set<UUID> = []
        settle(&changed)
        each { $0.notebookCells(changed) }
    }

    private func settle(_ changed: inout Set<UUID>) {
        guard let done = active, done.replied, done.idle else { return }
        active = nil
        stuck = false
        if done.ok { marks[done.key] = nil } else {
            marks[done.key] = marks[done.key] == .interrupted ? .interrupted : .failed
            changed.formUnion(cancelQueue())
        }
        changed.insert(done.key)
        state = .idle
        next()
    }

    private func cancelQueue() -> Set<UUID> {
        let keys = Set(queue.map(\.key))
        queue = []
        keys.forEach { marks[$0] = nil }
        return keys
    }

    private func lost(_ next: State) {
        var changed = cancelQueue()
        if let key = active?.key {
            marks[key] = .interrupted
            changed.insert(key)
        }
        active = nil
        stuck = false
        owners = [:]
        let old = link
        link = nil
        old?.onEvents = nil
        old?.stop(nil)
        if next == .dead { notice = "カーネルが終了しました。変数などの状態は失われています。" }
        state = next
        each { $0.notebookCells(changed) }
        each { $0.notebookState() }
    }

    func interrupt() {
        let changed = cancelQueue()
        each { $0.notebookCells(changed) }
        guard let active, let link else {
            if state == .starting { shutdown() }
            return
        }
        marks[active.key] = .interrupted
        link.interrupt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak link] in
            guard let self, let link, self.link === link, self.active?.key == active.key, self.marks[active.key] == .interrupted else { return }
            self.stuck = true
            self.each { $0.notebookState() }
        }
    }

    func shutdown(_ done: (() -> Void)? = nil) {
        guard let old = link else { done?(); return }
        var changed = cancelQueue()
        if let key = active?.key {
            marks[key] = .interrupted
            changed.insert(key)
        }
        active = nil
        stuck = false
        owners = [:]
        link = nil
        old.onEvents = nil
        state = .stopping
        each { $0.notebookCells(changed) }
        old.stop { [weak self] in
            if self?.link == nil { self?.state = .none }
            done?()
        }
    }

    func restart(_ then: (() -> Void)? = nil) {
        notice = nil
        shutdown { [weak self] in
            guard let self, self.link == nil else { return }
            self.marks = [:]
            self.startKernel()
            then?()
        }
    }

    // MARK: 保存

    private func scheduleSave() {
        saveWork?.cancel()
        guard !store.conflict else { return }
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (state == .busy ? max(saveDelay, 1) : saveDelay), execute: work)
    }

    @discardableResult
    func flush() -> Bool {
        saveWork?.cancel()
        saveWork = nil
        guard version != savedVersion else { return true }
        let saving = version
        let outcome = store.save(document.data)
        let error = saveError
        saveError = nil
        switch outcome {
        case .saved, .unchanged: savedVersion = saving
        case .conflict: break
        case .failed(let message): saveError = message
        }
        if outcome == .conflict || saveError != error { each { $0.notebookState() } }
        if savedVersion != version, outcome == .saved { scheduleSave() }
        return outcome == .saved || outcome == .unchanged
    }

    func diskChanged() {
        guard !store.conflict, store.changedOutside else { return }
        guard version == savedVersion, active == nil, queue.isEmpty else {
            store.markConflict()
            saveWork?.cancel()
            each { $0.notebookState() }
            return
        }
        reload()
    }

    private func reload() {
        do {
            document = try NotebookDocument(data: store.read())
            savedVersion = version
            saveError = nil
        } catch {
            store.markConflict()
            saveError = error.localizedDescription
        }
        marks = [:]
        each { $0.notebookReloaded() }
        each { $0.notebookState() }
    }

    private func stashUnsaved() {
        if Recovery.stash(url, text: String(decoding: document.data, as: UTF8.self), reason: "ディスクの内容と競合したため、自分の版を退避しました") { return }
        Toasts.notice("「\(url.lastPathComponent)」の編集を退避できませんでした", message: Recovery.directory.path)
    }

    func resolveWithDisk() {
        guard store.conflict else { return }
        interruptForReload()
        stashUnsaved()
        reload()
    }

    func resolveWithMine() {
        guard store.conflict else { return }
        if let data = store.current { _ = Recovery.stash(url, text: String(decoding: data, as: UTF8.self), reason: "自分の版で上書きする前の、ディスクの内容です") }
        store.acceptDisk()
        version += 1
        flush()
        each { $0.notebookState() }
    }

    func resolveBySaving(to other: URL) throws {
        guard store.conflict else { return }
        guard other.resolvingSymlinksInPath().standardizedFileURL != url.resolvingSymlinksInPath().standardizedFileURL else { return resolveWithMine() }
        try document.data.write(to: other, options: .atomic)
        interruptForReload()
        reload()
    }

    private func interruptForReload() {
        guard active != nil else { return }
        shutdown()
    }
}
