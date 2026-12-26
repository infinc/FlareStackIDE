import Foundation

func refactorTransactionTests() {
    suite("リファクタリングのトランザクション") {
        let base = try temporaryFolder()
        let saved = RefactorTransaction.directory
        RefactorTransaction.directory = base.appendingPathComponent("journal")
        defer {
            RefactorTransaction.directory = saved
            RefactorTransaction.beforeStep = nil
            try? FileManager.default.removeItem(at: base)
        }
        let path = { (name: String) in base.appendingPathComponent(name).path }
        let read = { (name: String) in (try? Data(contentsOf: base.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) } }
        let write = { (name: String, old: String, new: String) in RefactorTransaction.Write(path: path(name), original: Data(old.utf8), data: Data(new.utf8), modified: Date(timeIntervalSince1970: 1_000_000)) }
        func reset() throws {
            RefactorTransaction.beforeStep = nil
            for name in ["d", "e", "b", "c", "z", "a"] { try? FileManager.default.removeItem(atPath: path(name)) }
            try writeFiles(["d/a": "A", "b": "B", "c": "C", "z": "Z"], in: base)
            for name in ["b", "c", "z"] { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000), .posixPermissions: 0o755], ofItemAtPath: path(name)) }
        }
        func make() -> RefactorTransaction {
            RefactorTransaction(title: "t", moves: [.init(from: path("d"), to: path("e"))], writes: [write("e/a", "A", "A2"), write("b", "B", "B2"), write("c", "C", "C2")])
        }
        func untouched(_ label: String) {
            check([read("d/a"), read("b"), read("c")], ["A", "B", "C"], label)
            check(!FileManager.default.fileExists(atPath: path("e")), label + "（移動先が残らない）")
        }
        func message(_ transaction: RefactorTransaction) -> String { do { try transaction.run(); return "" } catch { return error.localizedDescription } }
        let stashes = { ((try? FileManager.default.contentsOfDirectory(atPath: path("journal"))) ?? []).count }

        try reset()
        let done = make()
        try done.run()
        check([read("e/a"), read("b"), read("c")], ["A2", "B2", "C2"], "移動と書き換え")
        check(try FileManager.default.attributesOfItem(atPath: path("b"))[.posixPermissions] as? Int, 0o755, "権限を保つ")
        RefactorHistory.add(done, project: "p")
        _ = try RefactorHistory.undo(done, project: "p")
        untouched("元に戻す")
        check(try FileManager.default.attributesOfItem(atPath: path("b"))[.modificationDate] as? Date, Date(timeIntervalSince1970: 1_000_000), "更新日時も戻す")
        check(RefactorHistory.last("p") == nil, "戻したら履歴から消える")
        check(stashes(), 0, "一時保存を片付ける")

        try reset()
        var step = 0
        RefactorTransaction.beforeStep = { _ in step += 1; if step == 4 { throw RefactorFailure(message: "保存できない") } }
        check(message(make()).contains("すべて元に戻しました"), "3つ目の保存で失敗")
        untouched("失敗したら全部戻す")
        check(stashes(), 0, "戻せたら一時保存を消す")

        try reset()
        RefactorTransaction.beforeStep = { if $0 == path("c") { try Data("X".utf8).write(to: URL(fileURLWithPath: path("c"))) } }
        check(message(make()).contains("ほかのアプリ"), "途中の外部変更を見つける")
        check([read("d/a"), read("b"), read("c")], ["A", "B", "X"], "外部の変更は消さない")

        try reset()
        try Data("X".utf8).write(to: URL(fileURLWithPath: path("b")))
        check(message(make()).contains("何も変更していません"), "始める前の外部変更で止める")
        check(read("d/a"), "A", "止めたら移動もしない")

        try reset()
        try writeFiles(["e": "占有"], in: base)
        check(message(make()).contains("同じ名前"), "移動先が空いていない")
        check(read("e"), "占有", "上書きしない")

        try reset()
        step = 0
        RefactorTransaction.beforeStep = { _ in step += 1; if step >= 4 { throw RefactorFailure(message: "壊れた") } }
        let broken = message(make())
        check(broken.contains("一部を元に戻せませんでした") && broken.contains("元の内容"), "戻す途中の失敗を知らせる")
        check(stashes(), 1, "戻せなければ一時保存を残す")
        RefactorTransaction.beforeStep = nil
        let left = RefactorTransaction.interrupted()
        check(left.count, 1, "次の起動で見つける")
        check(RefactorTransaction.revert(left[0].journal, left[0].folder), [], "残りを戻す")
        untouched("落ちた後の復元")
        try FileManager.default.removeItem(at: left[0].folder)

        try reset()
        let edited = make()
        try edited.run()
        try Data("自分の編集".utf8).write(to: URL(fileURLWithPath: path("c")))
        do { _ = try RefactorHistory.undo(edited, project: "p"); check(false, "編集後は戻さない") } catch {
            check(error.localizedDescription.contains(path("c")), "変わったファイルを知らせる")
        }
        check([read("e/a"), read("b"), read("c")], ["A2", "B2", "自分の編集"], "半端に戻さない")
        check(RefactorTransaction.interrupted().count, 0, "成功したものは復元の対象にしない")

        try reset()
        try RefactorTransaction(title: "t", moves: [.init(from: path("z"), to: path("Z"))]).run()
        check(try FileManager.default.contentsOfDirectory(atPath: base.path).contains("Z"), "大文字と小文字だけの変更")
        try? FileManager.default.removeItem(atPath: path("Z"))
    }
}
