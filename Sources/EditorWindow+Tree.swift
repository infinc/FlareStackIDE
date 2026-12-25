import AppKit

extension EditorWindowController {
    private static let refactorKey = "RefactorOnRename"

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let picked = multiSelection()
        if picked.count > 1 {
            let open = NSMenuItem(title: "右に開く", action: #selector(openRightSelection(_:)), keyEquivalent: "")
            open.target = self
            open.representedObject = picked
            menu.addItem(open)
            let remove = NSMenuItem(title: "削除", action: #selector(deleteSelection(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = picked
            menu.addItem(remove)
            return
        }
        guard let node = outline.item(atRow: outline.clickedRow) as? FileNode else { return }
        let isRoot = node === root
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
            item.representedObject = node
            menu.addItem(item)
        }
        if node.isDirectory {
            add("フォルダ名を変更…", #selector(renameItem(_:)), enabled: !isRoot)
            add("新規ファイル…", #selector(newFileItem(_:)))
            add("新規フォルダ…", #selector(newFolderItem(_:)))
        } else {
            add("右に開く", #selector(openRightItem(_:)))
            menu.addItem(.separator())
            add("ファイル名を変更…", #selector(renameItem(_:)), enabled: !isRoot)
            add("ファイルをコピー…", #selector(copyFileItem(_:)))
            if LocalHistory.isTracked(node.url) { add("ローカル履歴…", #selector(historyItem(_:))) }
        }
        add("パスをコピー", #selector(copyPathItem(_:)))
        menu.addItem(.separator())
        add("削除", #selector(deleteItem(_:)), enabled: !isRoot)
    }

    func multiSelection() -> [FileNode] {
        let rows = outline.selectedRowIndexes
        guard rows.count > 1, rows.contains(outline.clickedRow) else { return [] }
        return rows.compactMap { outline.item(atRow: $0) as? FileNode }.filter { $0 !== root }
    }

    private func nodes(of sender: Any?) -> [FileNode] {
        (sender as? NSMenuItem)?.representedObject as? [FileNode] ?? []
    }

    @objc private func openRightSelection(_ sender: Any?) {
        nodes(of: sender).filter { !$0.isDirectory }.forEach { openRight($0.url) }
    }

    @objc private func deleteSelection(_ sender: Any?) {
        let picked = nodes(of: sender)
        let paths = picked.map { $0.url.standardizedFileURL.path }
        let top = picked.filter { node in
            let path = node.url.standardizedFileURL.path
            return !paths.contains { path.hasPrefix($0 + "/") }
        }
        guard !top.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "選択した \(top.count) 件を削除しますか？"
        alert.informativeText = "ゴミ箱に移動します。"
        alert.addButton(withTitle: "削除")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let error = saveAll() { showError(error); return }
        var moved: [(original: URL, trashed: URL)] = []
        var failure: Error?
        for node in top {
            var trashed: NSURL?
            do {
                try FileManager.default.trashItem(at: node.url, resultingItemURL: &trashed)
                if let trashed = trashed as URL? { moved.append((node.url, trashed)) }
            } catch {
                failure = error
            }
        }
        let gone = moved.map { $0.original.standardizedFileURL.path }
        let inside = { (url: URL) -> Bool in
            let path = url.standardizedFileURL.path
            return gone.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        let closed = openURLs.filter(inside)
        reopenTabs { inside($0) ? nil : $0 }
        reloadTree()
        refreshGit()
        if let failure { showError(failure) }
        guard !moved.isEmpty else { return }
        Toasts.post("\(moved.count) 件をゴミ箱に移動しました", actions: [("元に戻す", { [weak self] in
            self?.restoreFromTrash(moved, reopening: closed)
        })], in: window)
    }

    func node(of sender: Any?) -> FileNode? {
        (sender as? NSMenuItem)?.representedObject as? FileNode
    }

    func showError(_ error: Error) {
        guard let window else { return }
        if let conflict = error as? SaveConflict { return resolve(conflict) }
        Toasts.record("エラー", error.localizedDescription, failed: true)
        let alert = NSAlert(error: error)
        alert.addButton(withTitle: "ログを開く")
        alert.addButton(withTitle: "Issueを作る")
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { CrashReport.openLog() }
            if response == .alertThirdButtonReturn { CrashReport.openIssue(forError: error.localizedDescription) }
        }
    }

    func showMessage(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        alert.addButton(withTitle: "OK")
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    func askName(title: String, initial: String, button: String, refactor: Bool = false) -> (name: String, refactor: Bool)? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "キャンセル")
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: refactor ? 28 : 0, width: 320, height: 24)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: refactor ? 52 : 24))
        accessory.addSubview(field)
        let check = NSButton(checkboxWithTitle: "参照も更新する（リファクタリング）", target: nil, action: nil)
        if refactor {
            UserDefaults.standard.register(defaults: [Self.refactorKey: true])
            check.state = UserDefaults.standard.bool(forKey: Self.refactorKey) ? .on : .off
            check.frame = NSRect(x: 0, y: 0, width: 320, height: 20)
            accessory.addSubview(check)
        }
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        if refactor { UserDefaults.standard.set(check.state == .on, forKey: Self.refactorKey) }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
            showMessage("その名前は使用できません。")
            return nil
        }
        return (name, refactor && check.state == .on)
    }

    func destination(_ name: String, in directory: URL) -> URL? {
        let url = directory.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            showMessage("「\(name)」は既に存在します。")
            return nil
        }
        return url
    }

    func treeDiffers(_ paths: Set<String>) -> Bool {
        guard !paths.isEmpty else { return false }
        let base = realpath(root.url.path, nil).map { resolved in defer { free(resolved) }; return String(cString: resolved) } ?? root.url.standardizedFileURL.path
        var info = stat()
        let exists = { (path: String) in lstat(path, &info) == 0 }
        guard root.isDirectory else {
            return (paths.contains(base) || paths.contains(root.url.standardizedFileURL.path)) && !exists(base)
        }
        for path in paths {
            guard path.hasPrefix(base + "/") else { return true }
            let parts = path.dropFirst(base.count + 1).split(separator: "/").map(String.init)
            guard let name = parts.last else { return true }
            if FileNode.hiddenNames.contains(name) { continue }
            var parent: FileNode? = root
            for part in parts.dropLast() { parent = parent?.loadedChild(part) }
            guard let parent, parent.isLoaded else { continue }
            if (parent.loadedChild(name) != nil) != exists(path) { return true }
        }
        return false
    }

    func reloadTree() {
        textAddons.each { $0.treeChanged() }
        root.refresh()
        outline.reloadData()
        fitTreeColumn()
    }

    func reopenTabs(_ map: (URL) -> URL?) {
        let order = openURLs
        let titles = tabs.mapValues(\.title)
        let selected = selectedURL
        let held = buffers
        keepView()
        for buffer in documents.all {
            guard let target = map(buffer.url) else { continue }
            if target != buffer.url { documents.move(buffer, to: target) }
            if !buffer.dirty, buffer.editable, buffer.changedOnDisk { buffer.reloadFromDisk() }
        }
        tabs.values.forEach { $0.removeFromSuperview() }
        tabs = [:]
        buffers = [:]
        current = nil
        splitPanes.forEach { $0.remap(map) }
        let reopened = order.filter { $0.isFileURL && map($0) != nil }.compactMap { held[$0] }
        reopened.forEach { buffers[$0.url] = $0 }
        for (url, title) in order.compactMap({ url in url.isFileURL ? held[url].flatMap { map(url) == nil ? nil : ($0.url, $0.url.lastPathComponent) } : (url, titles[url] ?? "") }) {
            addTab(for: url, title: title)
        }
        if let selected, !selected.isFileURL || map(selected) != nil {
            open(held[selected]?.url ?? selected)
        } else if let last = reopened.last {
            open(last.url)
        } else {
            showEmpty()
        }
    }

    @objc private func openRightItem(_ sender: Any?) {
        guard let node = node(of: sender), !node.isDirectory else { return }
        openRight(node.url)
    }

    static func moved(_ url: URL, from old: URL, to new: URL) -> URL? {
        let path = url.standardizedFileURL.path, oldPath = old.standardizedFileURL.path
        if path == oldPath { return new }
        guard path.hasPrefix(oldPath + "/") else { return url }
        return URL(fileURLWithPath: new.standardizedFileURL.path + path.dropFirst(oldPath.count))
    }

    @objc private func renameItem(_ sender: Any?) {
        guard let node = node(of: sender) else { return }
        renameFile(node.url)
    }

    @objc private func newFileItem(_ sender: Any?) {
        guard let node = node(of: sender), node.isDirectory,
              let answer = askName(title: "新規ファイル", initial: "", button: "作成"),
              let url = destination(answer.name, in: node.url) else { return }
        guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
            showMessage("ファイルを作成できませんでした。")
            return
        }
        reloadTree()
        outline.expandItem(node)
        open(url)
        refreshGit()
    }

    @objc private func newFolderItem(_ sender: Any?) {
        guard let node = node(of: sender), node.isDirectory,
              let answer = askName(title: "新規フォルダ", initial: "", button: "作成"),
              let url = destination(answer.name, in: node.url) else { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } catch {
            showError(error)
            return
        }
        reloadTree()
        outline.expandItem(node)
        refreshGit()
    }

    func moveNode(_ node: FileNode, into folder: FileNode) { moveFiles([node.url], into: folder.url) }

    @objc private func copyFileItem(_ sender: Any?) {
        guard let node = node(of: sender), !node.isDirectory else { return }
        let ext = node.url.pathExtension
        let stem = node.url.deletingPathExtension().lastPathComponent
        let initial = ext.isEmpty ? "\(stem) copy" : "\(stem) copy.\(ext)"
        guard let answer = askName(title: "ファイルをコピー", initial: initial, button: "コピー"),
              let url = destination(answer.name, in: node.url.deletingLastPathComponent()) else { return }
        if let error = saveAll() { showError(error); return }
        do {
            try FileManager.default.copyItem(at: node.url, to: url)
        } catch {
            showError(error)
            return
        }
        reloadTree()
        open(url)
        refreshGit()
    }

    @objc private func copyPathItem(_ sender: Any?) {
        guard let node = node(of: sender) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(node.url.path, forType: .string)
    }

    @objc private func deleteItem(_ sender: Any?) {
        guard let node = node(of: sender), node !== root else { return }
        trashFile(node.url)
    }

    func trashFile(_ url: URL, note: String? = nil) {
        let alert = NSAlert()
        alert.messageText = "「\(url.lastPathComponent)」を削除しますか？"
        alert.informativeText = (note.map { $0 + "\n" } ?? "") + "ゴミ箱に移動します。"
        alert.addButton(withTitle: "削除")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let error = saveAll() { showError(error); return }
        let original = url
        var trashed: NSURL?
        do {
            try FileManager.default.trashItem(at: original, resultingItemURL: &trashed)
        } catch {
            showError(error)
            return
        }
        let gone = original.standardizedFileURL.path
        let inside = { (url: URL) -> Bool in
            let path = url.standardizedFileURL.path
            return path == gone || path.hasPrefix(gone + "/")
        }
        let closed = openURLs.filter(inside)
        reopenTabs { inside($0) ? nil : $0 }
        reloadTree()
        refreshGit()
        guard let trashed = trashed as URL? else { return }
        Toasts.post("「\(original.lastPathComponent)」をゴミ箱に移動しました", actions: [("元に戻す", { [weak self] in
            self?.restoreFromTrash([(original, trashed)], reopening: closed)
        })], in: window)
    }

    private func restoreFromTrash(_ items: [(original: URL, trashed: URL)], reopening urls: [URL]) {
        let fm = FileManager.default
        var restored = 0
        for item in items {
            guard !fm.fileExists(atPath: item.original.path) else {
                showMessage("「\(item.original.lastPathComponent)」は既に存在するため戻せません。")
                continue
            }
            do {
                try fm.createDirectory(at: item.original.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: item.trashed, to: item.original)
                restored += 1
            } catch {
                showError(error)
            }
        }
        guard restored > 0 else { return }
        reloadTree()
        refreshGit()
        urls.filter { fm.fileExists(atPath: $0.path) }.forEach { open($0) }
        let label = items.count == 1 ? "「\(items[0].original.lastPathComponent)」" : "\(restored) 件"
        Toasts.post("\(label)を元に戻しました", in: window)
    }
}
