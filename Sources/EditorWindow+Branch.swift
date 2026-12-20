import AppKit

extension EditorWindowController {
    @objc func branchClicked() {
        guard branchView.superview != nil, !branchView.isHidden else { return }
        let dir = baseDirectory
        let current = branchLabel.stringValue
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let locals = Git.localBranches(in: dir)
            let remotes = Git.remoteBranches(in: dir).filter { remote in !locals.contains { remote.hasSuffix("/" + $0) } }
            let stashes = Git.stashes(in: dir)
            DispatchQueue.main.async { self?.showBranchMenu(current: current, locals: locals, remotes: remotes, stashes: stashes) }
        }
    }

    private func showBranchMenu(current: String, locals: [String], remotes: [String], stashes: [Git.Stash]) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for name in locals {
            let item = menuItem(name, #selector(switchBranchItem(_:)), name)
            item.state = name == current ? .on : .off
            menu.addItem(item)
        }
        if !remotes.isEmpty {
            let parent = menuItem("リモートのブランチ", nil)
            let submenu = NSMenu()
            for name in remotes { submenu.addItem(menuItem(name, #selector(trackRemoteItem(_:)), name)) }
            parent.submenu = submenu
            menu.addItem(.separator())
            menu.addItem(parent)
        }
        menu.addItem(.separator())
        menu.addItem(menuItem("新しいブランチ…", #selector(createBranchItem)))
        menu.addItem(.separator())
        menu.addItem(menuItem("変更を Stash に退避…", #selector(stashPushItem)))
        if !stashes.isEmpty {
            let parent = menuItem("Stash（\(stashes.count)）", nil)
            let submenu = NSMenu()
            for stash in stashes {
                let entry = menuItem(stash.message.isEmpty ? stash.ref : stash.message, nil)
                let actions = NSMenu()
                actions.addItem(menuItem("適用", #selector(stashApplyItem(_:)), stash.ref))
                actions.addItem(menuItem("適用して削除", #selector(stashPopItem(_:)), stash.ref))
                actions.addItem(.separator())
                actions.addItem(menuItem("削除", #selector(stashDropItem(_:)), stash.ref))
                entry.submenu = actions
                submenu.addItem(entry)
            }
            parent.submenu = submenu
            menu.addItem(parent)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: branchView.bounds.height + 4), in: branchView)
    }

    private func runGit(_ title: String, work: @escaping (URL) -> (ok: Bool, output: String), reload: Bool = true, detail: Bool = true) {
        if let error = saveAll() { return showError(error) }
        let dir = baseDirectory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = work(dir)
            DispatchQueue.main.async {
                guard let self else { return }
                if result.ok {
                    Toasts.post(title, message: detail ? result.output.split(separator: "\n").last.map(String.init) : nil, in: self.window)
                } else {
                    Toasts.post("\(title)に失敗しました", message: result.output, in: self.window)
                }
                if reload { self.reloadExternal(Set(self.buffers.keys.map { $0.standardizedFileURL.path })) }
                self.refreshGit()
            }
        }
    }

    private func prompt(_ title: String, button: String, placeholder: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "キャンセル")
        let field = NSTextField(string: "")
        field.placeholderString = placeholder
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @objc private func switchBranchItem(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, name != branchLabel.stringValue else { return }
        runGit("ブランチを \(name) に切り替えました", work: { Git.switchBranch(name, in: $0) }, detail: false)
    }

    @objc private func trackRemoteItem(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        runGit("ブランチを \(name) から作って切り替えました", work: { Git.trackRemote(name, in: $0) }, detail: false)
    }

    @objc private func createBranchItem() {
        guard let name = prompt("新しいブランチ", button: "作成して切り替え", placeholder: "ブランチ名"), !name.isEmpty else { return }
        runGit("ブランチ \(name) を作りました") { Git.createBranch(name, in: $0) }
    }

    @objc private func stashPushItem() {
        guard let message = prompt("変更を Stash に退避", button: "退避", placeholder: "メッセージ（省略可）") else { return }
        runGit("変更を Stash に退避しました") { Git.stashPush(message: message, includeUntracked: true, in: $0) }
    }

    @objc private func stashApplyItem(_ sender: NSMenuItem) {
        guard let ref = sender.representedObject as? String else { return }
        runGit("Stash を適用しました") { Git.stashApply(ref, drop: false, in: $0) }
    }

    @objc private func stashPopItem(_ sender: NSMenuItem) {
        guard let ref = sender.representedObject as? String else { return }
        runGit("Stash を適用して削除しました") { Git.stashApply(ref, drop: true, in: $0) }
    }

    @objc private func stashDropItem(_ sender: NSMenuItem) {
        guard let ref = sender.representedObject as? String else { return }
        let alert = NSAlert()
        alert.messageText = "この Stash を削除しますか？"
        alert.informativeText = "\(ref) を削除します。元に戻せません。"
        alert.addButton(withTitle: "削除")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        runGit("Stash を削除しました", work: { Git.stashDrop(ref, in: $0) }, reload: false)
    }
}
