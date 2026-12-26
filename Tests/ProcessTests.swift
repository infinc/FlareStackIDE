import AppKit

private enum OldGit {
    static func watchdog(_ process: Process, after seconds: TimeInterval) -> DispatchWorkItem {
        let item = DispatchWorkItem { [weak process] in if let process, process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }

    static func launch(_ args: [String], in dir: URL, merged: Bool) -> (process: Process, data: Data)? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-optional-locks", "-c", "core.quotePath=false"] + args
        process.currentDirectoryURL = dir
        process.standardOutput = pipe
        process.standardError = merged ? pipe : FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let guardian = watchdog(process, after: 60)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guardian.cancel()
        return (process, data)
    }

    static func run(_ args: [String], in dir: URL) -> String? {
        guard let (process, data) = launch(args, in: dir, merged: false), process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    static func execute(_ args: [String], in dir: URL) -> (ok: Bool, output: String) {
        guard let (process, data) = launch(args, in: dir, merged: true) else { return (false, "") }
        return (process.terminationReason == .exit && process.terminationStatus == 0,
                (String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

private func shell(_ script: String, _ change: (inout ProcessSpec) -> Void = { _ in }) -> ProcessSpec {
    var spec = ProcessSpec(title: "試験", path: "/bin/sh", arguments: ["-c", script])
    change(&spec)
    return spec
}

private func until(_ seconds: TimeInterval = 5, _ done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return done()
}

private func running(_ file: URL) -> ProcessIdentity? {
    (try? String(contentsOf: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.flatMap { ProcessIdentity($0) }
}

func processTests() {
    _ = NSApplication.shared
    let center = ProcessCenter(), grace = ProcessCenter.grace
    ProcessCenter.grace = 0.4
    defer { ProcessCenter.grace = grace }

    suite("プロセス: 終わり方と出力") {
        let both = center.run(shell("printf out; printf err >&2; exit 3"))
        check(both.end, .exit(3))
        check([both.output, both.errors].map { String(decoding: $0, as: UTF8.self) }, ["out", "err"], "別々に読む")
        check(String(decoding: center.run(shell("printf a; printf b >&2") { $0.errors = .merged }).output, as: UTF8.self), "ab", "まとめて読む")
        check(center.run(shell("kill -KILL $$")).end, .signal(SIGKILL))
        guard case .failed(let reason) = center.run(ProcessSpec(title: "x", path: "/no/such", arguments: [])).end else { return check(false, "起動失敗") }
        check(reason.contains("/no/such"), "起動失敗の理由")
        let start = Date()
        check(center.run(shell("sleep 30") { $0.timeout = 0.2 }).end, .timedOut)
        check(Date().timeIntervalSince(start) < 3, "時間切れで止める")
        let big = center.run(shell("head -c 3000000 /dev/zero | tr '\\0' a & head -c 3000000 /dev/zero | tr '\\0' b >&2; wait"))
        check([big.output.count, big.errors.count], [3_000_000, 3_000_000], "大量の stdout と stderr")
        let held = Date(), leaked = center.run(shell("sleep 4 & printf done"))
        check(leaked.end, .exit(0))
        check(String(decoding: leaked.output, as: UTF8.self), "done")
        check(Date().timeIntervalSince(held) < 3, "孫がパイプを持っていても1秒で打ち切る")
        check(center.run(shell("cat; printf \"$A\"; pwd") { $0.environment = ["A": "日本"]; $0.directory = URL(fileURLWithPath: "/usr") }).output, Data("日本/usr\n".utf8), "環境と場所")
        for _ in 0..<60 { check(center.run(shell("exit 7")).end, .exit(7), "すぐ終わる処理") }
    }

    suite("プロセス: 停止") {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let child = dir.appendingPathComponent("child"), other = dir.appendingPathComponent("other")
        var ends: [ProcessEnd] = []
        let stubborn = center.start(shell("trap '' TERM; echo $$ > '\(child.path)'; while :; do sleep 0.1; done")) { ends.append($0.end) }
        check(until { running(child) != nil })
        let identity = running(child)
        stubborn.stop()
        stubborn.stop()
        check(until { !ends.isEmpty })
        check(ends, [.stopped], "SIGTERM を無視しても止まり、1回だけ届く")
        check(identity?.alive, false)

        try? FileManager.default.removeItem(at: child)
        ends = []
        let script = "import os,time\npid=os.fork()\nif pid==0:\n  os.setsid()\n  open('\(other.path)','w').write(str(os.getpid()))\n  time.sleep(60)\nopen('\(child.path)','w').write(str(os.getpid()))\ntime.sleep(60)"
        let parent = center.start(ProcessSpec(title: "孫", path: "/usr/bin/python3", arguments: ["-c", script])) { ends.append($0.end) }
        check(until(15) { running(child) != nil && running(other) != nil }, "起動")
        let grandchild = running(other)
        parent.stop()
        check(until { !ends.isEmpty })
        check(ends, [.stopped])
        check(grandchild?.alive, false, "別のグループの孫も止める")

        for round in 0..<30 {
            var results: [ProcessEnd] = []
            let item = center.start(shell("sleep 0.0\(round % 5)")) { results.append($0.end) }
            usleep(UInt32(round % 7) * 4000)
            item.stop()
            _ = until { !results.isEmpty }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            check(results.count == 1 && (results[0] == .stopped || results[0] == .exit(0)), "停止と終了が重なっても1回 \(results)")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        let id = center.track("登録", pid: process.processIdentifier, command: "sleep 30", kind: .user)
        check(center.snapshots.first { $0.id == id }?.state, .running)
        center.stop(id)
        process.waitUntilExit()
        check(until { center.snapshots.first { $0.id == id }?.state == .ended(.stopped) }, "登録だけの処理を止める")
        let quick = Process()
        quick.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try quick.run()
        let gone = center.track("登録", pid: quick.processIdentifier, command: "true")
        quick.waitUntilExit()
        check(until { center.snapshots.first { $0.id == gone }?.ended != nil }, "終了に気づく")
        var asked = 0
        let remote = center.track("離れた処理", command: "x", quit: .stop, stop: { asked += 1 })
        center.stop(remote)
        check(until { asked == 1 })
        center.finish(remote)
        check(until { center.snapshots.first { $0.id == remote }?.state == .ended(.stopped) })
    }

    suite("プロセス: ログ") {
        var log = ProcessLog()
        let text = "日本語の行\n二行目"
        for byte in Data(text.utf8) { log.append(Data([byte])) }
        log.finish()
        check(log.text, text, "文字の途中で切れても戻る")
        var stream = UTF8Stream()
        check(Data("a日😀".utf8).map { stream.take(Data([$0])) }.joined() + stream.finish(), "a日😀")

        let secrets = ["https://user:hunter2@example.com/x", "Authorization: Basic aHVudGVyMg==", "AUTHORIZATION: bearer hunter2", "--password hunter2 x",
                       "token=hunter2", "ghp_hunter2hunter2hunter2", "mail hunter2@example.com", "-----BEGIN RSA PRIVATE KEY-----hunter2"]
        for secret in secrets { check(!LogRedactor.redact(secret).contains("hunter2"), "伏せ字: \(secret)") }
        check(LogRedactor.redact("Compiling main.swift (3/10)"), "Compiling main.swift (3/10)", "普通の行は変えない")
        var key = ProcessLog()
        key.append(Data("before\n-----BEGIN OPENSSH PRIVATE KEY-----\nhunter2\nhunter2\n-----END OPENSSH PRIVATE KEY-----\nafter\n".utf8))
        check(!key.text.contains("hunter2") && key.lines.first == "before" && key.lines.last == "after", "秘密鍵の途中の行")

        for offset in stride(from: 8192 - 60, through: 8192 + 40, by: 5) {
            var long = ProcessLog()
            let line = String(repeating: "x", count: offset) + " token=hunter2hunter2 " + String(repeating: "y ", count: 6000)
            for start in stride(from: 0, to: line.utf8.count, by: 1000) { long.append(Data(Array(line.utf8)[start..<min(start + 1000, line.utf8.count)])) }
            long.finish()
            check(!long.text.contains("hunter2"), "境目の秘密 \(offset)")
        }
        var endless = ProcessLog()
        endless.append(Data(("token=" + String(repeating: "hunter2", count: 5000) + " end\n").utf8))
        check(!endless.text.contains("hunter2"), "長い秘密")
        var skipped = ProcessLog()
        skipped.append(Data(("-----BEGIN PRIVATE KEY-----\n" + String(repeating: "hunter2\n", count: 40_000) + "-----END PRIVATE KEY-----\nok\n").utf8))
        check(!skipped.text.contains("hunter2") && skipped.lines.last == "ok", "飛ばした部分の秘密鍵")
        var many = ProcessLog()
        for index in 0..<20_000 { many.append(Data("line \(index)\n".utf8)) }
        check(many.size <= ProcessLog.limit && many.lines.last == "line 19999", "1つ 64KB")

        let item = center.start(shell("echo password=hunter2; echo 日本; echo err >&2 # token=hunter2")) { _ in }
        check(until { center.log(item.id).contains("err") })
        check(!center.log(item.id).contains("hunter2") && center.log(item.id).contains("日本"), "一覧のログ")
        check(!item.command.contains("hunter2"), "引数も伏せ字")
        let quiet = center.run(shell("echo secret-file") { $0.logsOutput = false })
        check(quiet.output, Data("secret-file\n".utf8))
        check(!center.snapshots.contains { center.log($0.id).contains("secret-file") }, "本文を出すコマンドは残さない")
        for _ in 0..<70 { _ = center.run(shell("head -c 90000 /dev/zero | tr '\\0' 'a' | fold -w 80")) }
        check(center.snapshots.filter { $0.ended != nil }.count, ProcessCenter.endedLimit, "終了済みは50件")
        check(until { center.logSize <= ProcessCenter.logLimit }, "全体の上限")
    }

    suite("プロセス: Git の移行前との比較") {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for args in [["init", "-q", "-b", "main"], ["config", "user.name", "t"], ["config", "user.email", "t@example.invalid"]] { check(Git.execute(args, in: dir).ok) }
        try writeFiles(["日本 語.txt": "あ\n", "big.txt": String(repeating: "0123456789\n", count: 60_000)], in: dir)
        check(Git.execute(["add", "."], in: dir).ok)
        check(Git.execute(["commit", "-qm", "最初"], in: dir).ok)
        try writeFiles(["日本 語.txt": "い\n", "new": "n"], in: dir)
        try Data([0xFF, 0xFE, 0x41, 0x0A]).write(to: dir.appendingPathComponent("bin"))
        check(Git.execute(["add", "bin"], in: dir).ok)
        for args in [["status", "--porcelain"], ["show", "HEAD:big.txt"], ["show", "HEAD:none"], ["diff"], ["log", "--format=%s"], ["branch", "--format=%(refname:short)"],
                     ["ls-files", "-z"], ["show", ":bin"], ["nope"], ["rev-parse", "--show-toplevel"], []] {
            check(Git.run(args, in: dir), OldGit.run(args, in: dir), "run \(args)")
            let new = Git.execute(args, in: dir), old = OldGit.execute(args, in: dir)
            check(new.ok, old.ok, "execute \(args)")
            check(new.output, old.output, "execute の出力 \(args)")
        }
        let missing = dir.appendingPathComponent("missing")
        check(Git.run(["status"], in: missing) == nil && !Git.execute(["status"], in: missing).ok, "フォルダがない")
        do { _ = try run("/usr/bin/false", ["a"]); check(false) } catch { check((error as NSError).code, 1, "Updater.run の失敗") }
        check(try run("/bin/echo", ["日本"]), "日本\n")
        let group = DispatchGroup()
        for _ in 0..<40 { DispatchQueue.global().async(group: group) { check(Git.run(["log", "--format=%s"], in: dir), "最初\n") } }
        check(group.wait(timeout: .now() + 30) == .success, "同時に実行")
        let target = try temporaryFolder().appendingPathComponent("clone")
        var finished: [Error?] = [], steps = 0
        let clone = GitClone(CloneRequest(remote: dir.path, name: "clone", destination: target, token: nil), progress: { _, _ in steps += 1 }, completion: { finished.append($0) })
        check(until(20) { !finished.isEmpty })
        check(finished.count == 1 && finished[0] == nil && steps > 0, "クローン")
        let failed = GitClone(CloneRequest(remote: "/no/such/repo", name: "x", destination: target.appendingPathComponent("x"), token: nil), progress: { _, _ in }, completion: { finished.append($0) })
        check(until(20) { finished.count == 2 })
        check(finished.last??.localizedDescription.contains("/no/such/repo") == true, "クローンの失敗")
        withExtendedLifetime((clone, failed)) {}
    }

    suite("プロセス: アプリの終了") {
        let quitting = ProcessCenter()
        check(!quitting.needsQuitWait)
        var ends: [String: ProcessEnd] = [:]
        for (name, policy, script) in [("stop", ProcessQuit.stop, "sleep 60"), ("wait", .wait, "sleep 0.8"), ("stubborn", .stop, "trap '' TERM; while :; do sleep 0.1; done"),
                                       ("leave", .leave, "sleep 5")] {
            quitting.start(shell(script) { $0.quit = policy }) { ends[name] = $0.end }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check(quitting.needsQuitWait)
        let start = Date()
        var done = false
        quitting.quit { done = true }
        check(until { done })
        check(Date().timeIntervalSince(start) < 3.3, "3秒以内")
        check(ends["stop"], .stopped)
        check(ends["stubborn"], .stopped)
        check(ends["wait"], .exit(0), "書き込みは終わるまで待つ")
        check(ends["leave"] == nil, "続ける処理は止めない")
        let held = ProcessCenter()
        held.start(shell("trap '' TERM; while :; do sleep 0.1; done") { $0.quit = .wait }) { _ in }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        done = false
        let second = Date()
        held.quit { done = true }
        check(until { done } && Date().timeIntervalSince(second) < 3.5, "残っていても3秒で終える")
        held.snapshots.first?.pid.map { _ = kill($0, SIGKILL) }
        let nested = ProcessCenter()
        nested.start(shell("sleep 60") { $0.quit = .stop }) { _ in }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        var inside: Bool?
        DispatchQueue.main.async {
            var finished = false
            nested.quit { finished = true }
            let limit = Date().addingTimeInterval(5)
            while !finished, Date() < limit { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
            inside = finished
        }
        check(until { inside != nil } && inside == true, "メインキューの処理の中から終了しても完了を受け取る")
        quitting.snapshots.filter { $0.ended == nil }.forEach { quitting.stop($0.id) }
        let update = ProcessCenter()
        update.start(shell("sleep 0.3") { $0.title = "ditto"; $0.quit = .critical }) { _ in }
        check(update.criticalTitles, ["ditto"])
        done = false
        update.whenIdle([.critical]) { done = true }
        check(until { done } && update.criticalTitles.isEmpty, "置き換えを待つ")
    }

    suite("プロセス: 一覧の画面") {
        let item = ProcessCenter.shared.start(shell("echo hello; sleep 60") { $0.kind = .user; $0.title = "一覧の試験" }) { _ in }
        let view = ProcessListView()
        check(until { view.reload(); return view.rows.contains { $0.id == item.id } })
        guard let table = subviews(of: NSTableView.self, in: view).first, let stop = subviews(of: NSButton.self, in: view).first(where: { $0.title == L("停止") }),
              let row = view.rows.firstIndex(where: { $0.id == item.id }) else { return check(false, "一覧がない") }
        table.selectRowIndexes([row], byExtendingSelection: false)
        check(stop.isEnabled)
        defer { ProcessListView.confirm = nil }
        ProcessListView.confirm = { _ in false }
        stop.performClick(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(ProcessCenter.shared.snapshots.first { $0.id == item.id }?.state, .running, "断ったら続ける")
        ProcessListView.confirm = { _ in true }
        stop.performClick(nil)
        check(until { ProcessCenter.shared.snapshots.first { $0.id == item.id }?.state == .ended(.stopped) }, "一覧から止める")
        check(until { !stop.isEnabled }, "止めた後は押せない")
    }
}
