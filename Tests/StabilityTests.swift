import Foundation

func stabilityTests() {
    suite("JS プラグインの無限ループを止める") {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try "function highlight(text, ext, name) { while (true) {} }".write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        guard let highlighter = Highlighter(folder: folder, name: "loop") else { return check(false, "Highlighter を作れない") }
        let started = Date()
        let spans = highlighter.spans("let a = 1", file: URL(fileURLWithPath: "/tmp/a.js"))
        check(spans.isEmpty, "止められた色付けは空")
        check(Date().timeIntervalSince(started) < ScriptTimeLimit.seconds + 5, "時間上限で戻ってくる")
    }

    suite("C API プラグインの遅い処理を数える") {
        let id = "watchdog-\(UUID().uuidString.prefix(6))"
        check(!CAPIWatchdog.record(id, elapsed: 0.1), "速い処理は数えない")
        check(!CAPIWatchdog.record(id, elapsed: 2), "1回目は止めない")
        check(!CAPIWatchdog.record(id, elapsed: 2), "2回目は止めない")
        check(CAPIWatchdog.record(id, elapsed: 2), "3回目で止める")
        check(CAPIWatchdog.strikeCount(id), 3, "遅い回数")
        var ran = false
        CAPIWatchdog.run(id) { ran = true }
        check(ran, "速い処理は実行される")
    }

    suite("保存に失敗した本文を退避する") {
        let work = try temporaryFolder()
        let recovery = try temporaryFolder()
        Recovery.directoryOverride = recovery
        defer {
            Recovery.directoryOverride = nil
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: work.path)
            try? FileManager.default.removeItem(at: work)
            try? FileManager.default.removeItem(at: recovery)
        }
        let file = work.appendingPathComponent("note.txt")
        try "before".write(to: file, atomically: true, encoding: .utf8)
        let buffer = Buffer(url: file)
        buffer.text = "after edit"
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: work.path)
        var failed = false
        do { try buffer.save() } catch { failed = true }
        check(failed, "書けない場所への保存は失敗する")
        let pending = Recovery.pending()
        check(pending.count, 1, "退避が1件できる")
        check(pending.first.flatMap { try? String(contentsOf: $0.text, encoding: .utf8) }, "after edit", "本文がそのまま残る")
        check(pending.first?.entry.path, file.standardizedFileURL.path, "元のパスを覚える")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: work.path)
        try buffer.save()
        check(Recovery.pending().count, 0, "保存できたら退避を消す")
        check(try String(contentsOf: file, encoding: .utf8), "after edit", "保存された")
    }

    suite("ローカル履歴の容量上限と破損の修復") {
        let project = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: project) }
        let fm = FileManager.default
        func write(_ folder: String, _ name: String, bytes: Int) throws -> URL {
            let dir = project.appendingPathComponent(folder)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(name)
            try Data(repeating: 65, count: bytes).write(to: url)
            return url
        }
        let oldA = try write("a", "20250101-000000-000.snap", bytes: 400)
        let newA = try write("a", "20260101-000000-000.snap", bytes: 400)
        let oldB = try write("b", "20250201-000000-000.snap", bytes: 400)
        let newB = try write("b", "20260201-000000-000.snap", bytes: 400)
        let empty = try write("a", "20260301-000000-000.snap", bytes: 0)
        let broken = try write("a", "garbage.snap", bytes: 10)
        let orphan = try write("c", "readme.txt", bytes: 5)
        let removed = LocalHistory.prune(project, limit: 1000)
        check(!fm.fileExists(atPath: empty.path), "空のスナップショットを消す")
        check(!fm.fileExists(atPath: broken.path), "名前が壊れたスナップショットを消す")
        check(!fm.fileExists(atPath: orphan.deletingLastPathComponent().path), "スナップショットのないフォルダを消す")
        check(!fm.fileExists(atPath: oldA.path) && !fm.fileExists(atPath: oldB.path), "上限を超えた分は古いものから消す")
        check(fm.fileExists(atPath: newA.path) && fm.fileExists(atPath: newB.path), "各ファイルの最新は残す")
        check(removed >= 4, "消した数を返す")
        check(LocalHistory.prune(project, limit: 1), 0, "最新だけなら上限が小さくても消さない")
    }

    suite("生成物のフォルダの変化を監視から外す") {
        check(FileWatcher.isIgnored("/p/node_modules/x/index.js"), "node_modules の中")
        check(FileWatcher.isIgnored("/p/web/node_modules"), "node_modules 自体")
        check(FileWatcher.isIgnored("/p/.build/debug/a.o"), ".build の中")
        check(!FileWatcher.isIgnored("/p/src/node_modules_notes.md"), "名前が似ているだけのファイルは対象")
        check(!FileWatcher.isIgnored("/p/build/index.html"), "build は一般的な名前なので外さない")
        check(!FileWatcher.isIgnored("/p/.git/index"), ".git は git の状態更新に使う")
    }

    suite("検索でバイナリを読まずに飛ばす") {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("needle in text\n".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try Data([0, 1, 2] + Array("needle".utf8)).write(to: folder.appendingPathComponent("blob.dat"))
        try Data("needle".utf8).write(to: folder.appendingPathComponent("image.png"))
        check(ProjectSearch.looksBinary(folder.appendingPathComponent("image.png")), "拡張子でバイナリと判断")
        check(ProjectSearch.looksBinary(folder.appendingPathComponent("blob.dat")), "先頭の 0 でバイナリと判断")
        check(!ProjectSearch.looksBinary(folder.appendingPathComponent("a.txt")), "テキストは読む")
        let hits = ProjectSearch.run("needle", in: folder, cancelled: { false }).filter { $0.line != nil }
        check(hits.map { $0.relative }, ["a.txt"], "本文の検索はテキストだけ")
    }

    suite("診断情報") {
        let text = Diagnostics.report()
        check(text.contains(appName), "アプリ名を含む")
        check(text.contains("macOS"), "OS を含む")
        check(text.contains("Plugins:"), "プラグインの一覧を含む")
        check(!text.contains(NSHomeDirectory()), "ホームのパスを含まない")
    }

    suite("カタログの巻き戻しを防ぐ") {
        let saved = PluginTrust.allowUnsigned
        PluginTrust.allowUnsigned = true
        defer { PluginTrust.allowUnsigned = saved }
        let index = Data("[]".utf8)
        func meta(_ sequence: Int, hash: String? = nil) -> Data {
            Data("{\"sequence\": \(sequence), \"indexSha256\": \"\(hash ?? PluginTrust.sha256(index))\"}".utf8)
        }
        check(PluginStore.catalogFreshness(index: index, meta: nil, signature: nil, stored: nil).error == nil, "発行情報のない配布元は、初めてなら受け入れる")
        check(PluginStore.catalogFreshness(index: index, meta: nil, signature: nil, stored: 5).error != nil, "一度見た配布元で発行情報が消えたら断る")
        check(PluginStore.catalogFreshness(index: index, meta: meta(10), signature: nil, stored: 5).sequence, 10, "新しい連番は受け入れる")
        check(PluginStore.catalogFreshness(index: index, meta: meta(5), signature: nil, stored: 5).error == nil, "同じ連番は受け入れる")
        check(PluginStore.catalogFreshness(index: index, meta: meta(4), signature: nil, stored: 5).error != nil, "古い連番は断る")
        check(PluginStore.catalogFreshness(index: index, meta: meta(9, hash: "0"), signature: nil, stored: nil).error != nil, "一覧と合わない発行情報は断る")
        PluginTrust.allowUnsigned = false
        check(PluginStore.catalogFreshness(index: index, meta: meta(9), signature: nil, stored: nil).error != nil, "署名のない発行情報は断る")
    }

    suite("依存し合うプラグインの更新を一緒に戻す") {
        let requires: [String: [String]] = ["bookmarks": ["lines"], "code-folding": ["lines"], "emmet": []]
        let lookup: (String) -> [String] = { requires[$0] ?? [] }
        let groups = PluginStore.dependencyGroups(["bookmarks", "lines", "emmet", "code-folding"], requires: lookup)
        check(groups, [["bookmarks", "code-folding", "lines"], ["emmet"]], "requires でつながるものを1組にする")
        check(Set(PluginStore.groupsToRevert(["lines": true, "bookmarks": false, "emmet": true], requires: lookup)), ["lines"], "失敗した組の成功分だけ戻す")
        check(PluginStore.groupsToRevert(["lines": true, "bookmarks": true, "emmet": false], requires: lookup), [], "独立したプラグインの失敗では戻さない")
        check(PluginStore.groupsToRevert(["lines": true, "bookmarks": true], requires: lookup), [], "全部成功なら戻さない")
    }

    suite("アップデート後に起動できなければ前の版へ戻す") {
        let work = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        let fm = FileManager.default
        func scenario(name: String, opener: String) throws -> (app: String, restored: Bool) {
            let root = work.appendingPathComponent(name)
            let app = root.appendingPathComponent("Test.app")
            let backup = root.appendingPathComponent("backup/Test.app")
            let marker = root.appendingPathComponent("healthy")
            let restored = root.appendingPathComponent("restored")
            try fm.createDirectory(at: app, withIntermediateDirectories: true)
            try fm.createDirectory(at: backup, withIntermediateDirectories: true)
            try "new".write(to: app.appendingPathComponent("version"), atomically: true, encoding: .utf8)
            try "old".write(to: backup.appendingPathComponent("version"), atomically: true, encoding: .utf8)
            let open = root.appendingPathComponent("open.sh")
            try opener.replacingOccurrences(of: "MARKER", with: marker.path).write(to: open, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: open.path)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", Updater.verifyScript, "verify", app.path, backup.path, marker.path, "999999", restored.path]
            process.environment = ["FLARESTACK_OPEN": open.path, "FLARESTACK_VERIFY_SECONDS": "2", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            try process.run()
            process.waitUntilExit()
            return ((try? String(contentsOf: app.appendingPathComponent("version"), encoding: .utf8)) ?? "", fm.fileExists(atPath: restored.path))
        }
        let failed = try scenario(name: "failed", opener: "#!/bin/sh\nexit 0\n")
        check(failed.app, "old", "起動して安定しなければ前の版に戻す")
        check(failed.restored, "戻したことを次の起動に知らせる")
        let healthy = try scenario(name: "healthy", opener: "#!/bin/sh\n: > MARKER\n")
        check(healthy.app, "new", "安定して動けば新しい版のまま")
        check(!healthy.restored, "戻していない")
    }
}
