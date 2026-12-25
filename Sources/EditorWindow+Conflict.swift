import AppKit

enum ConflictChoice { case disk, mine }

extension EditorWindowController {
    func resolve(_ conflict: SaveConflict, showingDiff: Bool = false) {
        guard let window, window.attachedSheet == nil else { return }
        let buffer = conflict.buffer
        guard let kind = buffer.conflict else { return finish(.mine, buffer) }
        let alert = NSAlert()
        let name = buffer.url.lastPathComponent
        var actions: [(String, () -> Void)] = []
        if kind == .deleted {
            alert.messageText = "「\(name)」は削除または移動されています"
            alert.informativeText = "編集した内容はまだ画面にあります。同じ場所に作り直して保存できます。"
            actions = [("作り直して保存", { [weak self] in self?.finish(.mine, buffer) })]
        } else {
            alert.messageText = "「\(name)」はほかのアプリで変更されています"
            alert.informativeText = "未保存の編集とディスクの内容が違います。どちらを残すか選んでください。"
            if showingDiff, let data = try? Data(contentsOf: buffer.url) {
                let change = ProjectSearch.Replacement(url: buffer.url, original: data, text: buffer.text, format: buffer.format, count: 1)
                alert.accessoryView = diffView(ProjectSearch.diffPreview([change], name: { $0.lastPathComponent }).map {
                    $0.kind == .file && $0.text != "…" ? .init(kind: .file, text: "\(name)  " + L("赤: ディスクの版 / 緑: 自分の版")) : $0
                })
            } else {
                actions.append(("差分を見る", { [weak self] in self?.resolve(conflict, showingDiff: true) }))
            }
            actions.append(("ディスクの版を使う", { [weak self] in self?.finish(.disk, buffer) }))
            actions.append(("自分の版で上書き", { [weak self] in self?.finish(.mine, buffer) }))
        }
        actions.forEach { alert.addButton(withTitle: $0.0) }
        if showingDiff { alert.buttons.forEach { $0.keyEquivalent = "" } }
        alert.addButton(withTitle: "後で").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard actions.indices.contains(index) else { return }
            DispatchQueue.main.async(execute: actions[index].1)
        }
    }

    func finish(_ choice: ConflictChoice, _ buffer: Buffer) {
        switch choice {
        case .mine:
            do { try buffer.save(force: true) } catch { return showError(error) }
        case .disk:
            guard buffer.reloadFromDisk() else { return showMessage("ディスクの版を読み込めませんでした。") }
            Recovery.clear(buffer.url)
        }
        updateTitle()
        refreshGit()
    }
}
