import AppKit
import JavaScriptCore

private var devOutput: String { getenv("FSDEV_OUT").map { String(cString: $0) } ?? "" }

private final class FakeGitHub: URLProtocol {
    static var requests: [(method: String, path: String, json: [String: Any])] = []
    static var existingBranch = false
    static var status = 200

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer[0..<count])
            }
        }
        let path = request.url!.path, method = request.httpMethod ?? "GET"
        Self.requests.append((method, path + (request.url!.query.map { "?" + $0 } ?? ""), (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
        let sha = String(repeating: "a", count: 40)
        var status = Self.status
        var value: Any = [:] as [String: Any]
        switch (method, path) {
        case (_, "/user"): value = ["login": "maker"]
        case ("POST", "/repos/infinc/FlareStackIDE/forks"): value = ["full_name": "maker/FlareStackIDE"]
        case ("GET", let p) where p.hasSuffix("/heads/main"): value = ["object": ["sha": sha]]
        case ("GET", let p) where p.contains("/git/ref/heads/plugin/"):
            if Self.existingBranch { value = ["object": ["sha": "b" + sha.dropFirst()]] } else { status = 404 }
        case ("GET", let p) where p.contains("/git/commits/"): value = ["tree": ["sha": "tree"]]
        case ("GET", let p) where p.contains("/git/trees/"):
            value = ["truncated": false, "tree": [["path": "plugins/demo/old.js", "type": "blob"], ["path": "plugins/demo/plugin.sig", "type": "blob"], ["path": "README.md", "type": "blob"]]]
        case ("GET", let p) where p.hasSuffix("/pulls"): value = [] as [Any]
        case ("POST", let p) where p.hasSuffix("/pulls"): value = ["html_url": "https://github.com/infinc/FlareStackIDE/pull/7"]
        default: value = ["sha": "made"]
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: value))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func pump(_ seconds: TimeInterval = 15, until done: () -> Bool) {
    let limit = Date().addingTimeInterval(seconds)
    while !done(), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

private func describe(_ outcome: PluginDev.Outcome?) -> String {
    switch outcome {
    case .applied?: return "applied"
    case .restartNeeded?: return "restart"
    case .cancelled?: return "cancelled"
    case .failed(let message)?: return "failed: \(message)"
    case nil: return "none"
    }
}

private func write(_ folder: URL, _ files: [String: String]) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
}

private func native(_ value: String, unload: String? = "return 0", load: String = "return 0") -> String {
    """
    import Foundation
    @_cdecl("flarestack_plugin_load_c")
    public func pluginLoad(_ version: Int32) -> Int32 {
        Host.registerCommand("go", "go") { _ in
            setenv("FSDEV_OUT", "\(value)", 1)
            Host.log("ping \(value)")
        }
        \(load)
    }
    \(unload.map { "@_cdecl(\"flarestack_plugin_unload_c\")\npublic func pluginUnload() -> Int32 { setenv(\"FSDEV_UNLOADED\", \"\(value)\", 1); \($0) }" } ?? "")
    """
}

private func manifest(_ id: String, version: String = "1.0", native: Bool = true, permissions: [String] = [], extra: String = "") -> String {
    let list = permissions.map { "\"\($0)\"" }.joined(separator: ", ")
    return """
    {
      "id": "\(id)",
      "name": "Demo \(id)",
      "version": "\(version)",
      "author": "tester",
      "symbol": "star",
      "summary": "test",
      "fileExtensions": \(native ? "[]" : "[\"demo\"]"),
      "category": "編集",
    \(native ? "  \"abi\": \"c\",\n  \"hostAPI\": 1,\n" : "")\(extra)  "permissions": [\(list)],
      "files": [\(native ? "\"plugin.dylib\"" : "\"main.js\""), "README.md"]
    }

    """
}

private let readme = "# Demo\n\n## 更新履歴\n\n### v1.0\n\n- 初版\n"

private func files(_ values: [String: String]) -> [PluginLint.File] { values.map { PluginLint.File(path: $0.key, data: Data($0.value.utf8)) } }

func pluginDevTests(root: URL) {
    let kit = root.appendingPathComponent("plugins/plugin-dev")
    let saved = PluginStore.directoryOverride
    guard let base = try? temporaryFolder() else { return check(false, "一時フォルダ") }
    let store = base.appendingPathComponent("Plugins")
    try? FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    PluginStore.directoryOverride = store
    let enabled = NativePlugins.enabled
    NativePlugins.enabled = true
    defer {
        NativePlugins.enabled = enabled
        PluginStore.directoryOverride = saved
        try? FileManager.default.removeItem(at: base)
    }
    var asked: [String] = []

    func apply(_ folder: URL, scope: PluginDev.Scope? = .folder) throws -> PluginDev.Outcome? {
        let output = try DevBuilder.build(folder, kit: kit)
        defer { DevBuilder.discard(output) }
        var result: PluginDev.Outcome?
        PluginDev.apply(source: folder, built: output.folder, sourceDigest: output.digest, confirm: { asked.append($0.reason); return scope }) { result = $0 }
        pump { result != nil }
        return result
    }
    func go(_ id: String) -> Int {
        let commands = HostAPI.commands.filter { $0.plugin == id }
        commands.forEach { command in CAPIWatchdog.run(id) { command.callback(command.context) } }
        return commands.count
    }

    suite("Plugin Dev: C API の入れ替え") {
        let source = base.appendingPathComponent("swap")
        try write(source, ["plugin.json": manifest("dev-swap"), "README.md": readme, "Plugin.swift": native("1")])
        check(describe(try apply(source)), "applied", "世代1")
        check(asked.count, 1, "初回は確認する")
        check(go("dev-swap"), 1, "コマンドが登録される")
        check(devOutput, "1", "世代1が動く")
        check(PluginDevLog.entries.contains { $0.text == "ping 1" }, "開発版のログが届く")
        check(String(data: try Data(contentsOf: source.appendingPathComponent("plugin.json")), encoding: .utf8)?.contains("\"hostAPI\": 6") == true, "hostAPI を自動で書く")
        guard let old = HostAPI.commands.first(where: { $0.plugin == "dev-swap" }), let image = HostAPI.image("dev-swap") else { return }

        try write(source, ["Plugin.swift": native("2")])
        check(describe(try apply(source)), "applied", "同じ版のまま世代2へ")
        check(asked.count, 1, "フォルダを許可したので聞かない")
        check(String(cString: getenv("FSDEV_UNLOADED")), "1", "世代1の unload を呼ぶ")
        check(go("dev-swap"), 1, "コマンドは1つだけ")
        check(devOutput, "2", "世代2が動く")
        check(HostAPI.state(image) == .unloaded, "世代1は終了")
        let logs = PluginDevLog.entries.count
        old.callback(old.context)
        check(PluginDevLog.entries.count, logs, "終了した世代からの呼び出しは断る")

        let current = HostAPI.image("dev-swap")!
        let limit = PluginDevReload.drainLimit
        PluginDevReload.drainLimit = 0.3
        defer { PluginDevReload.drainLimit = limit }
        check(HostAPI.enter(current), "処理中にする")
        try write(source, ["Plugin.swift": native("3")])
        check(describe(try apply(source)).hasPrefix("failed"), "処理が終わらなければ中止")
        check(HostAPI.state(current) == .active, "旧世代の受付を再開")
        check(go("dev-swap"), 1, "旧世代のコマンドが残る")
        check(devOutput, "2", "旧世代が動く")
        PluginDevReload.drainLimit = 5
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { HostAPI.leave(current) }
        check(describe(try apply(source)), "applied", "処理が終わるのを待ってから入れ替える")
        _ = go("dev-swap")
        check(devOutput, "3", "世代3が動く")

        let piped = HostAPI.image("dev-swap")!
        check(HostAPI.enter(piped), "パイプの開始")
        let entry = WorkerPipes.Entry(callback: { _, _, _, _ in }, context: nil, image: piped)
        entry.deliver(WorkerPipes.message, Data("a".utf8), value: 1)
        entry.queue.sync {}
        check(HostAPI.running(piped), 1, "パイプが開いている間は待つ")
        entry.deliver(WorkerPipes.exited)
        entry.deliver(WorkerPipes.exited)
        entry.queue.sync {}
        check(HostAPI.running(piped), 0, "パイプの終了で1回だけ減る")

        try write(source, ["Plugin.swift": "let broken: Int = \"x\"\n" + native("4")])
        var failure: DevBuilder.Failure?
        do { _ = try apply(source) } catch { failure = error as? DevBuilder.Failure }
        check(failure?.diagnostics.first?.line, 1, "コンパイルエラーの行")
        _ = go("dev-swap")
        check(devOutput, "3", "コンパイルに失敗しても前の版が動く")

        var detached: PluginDev.Outcome?
        PluginDev.detach("dev-swap") { detached = $0 }
        pump { detached != nil }
        check(describe(detached), "applied", "開発版を外す")
        check(go("dev-swap"), 0, "登録が消える")
        check(!PluginStore.isInstalled("dev-swap"), "公開版がなければ何も残らない")
    }

    suite("Plugin Dev: 入れ替えられない場合") {
        let plain = base.appendingPathComponent("plain")
        try write(plain, ["plugin.json": manifest("dev-plain"), "README.md": readme, "Plugin.swift": native("p1", unload: nil)])
        check(describe(try apply(plain)), "applied", "unload なしでも最初は読める")
        try write(plain, ["Plugin.swift": native("p2", unload: nil)])
        check(describe(try apply(plain)), "restart", "unload がなければ再起動を案内")
        _ = go("dev-plain")
        check(devOutput, "p1", "旧世代が動き続ける")

        let stuck = base.appendingPathComponent("stuck")
        try write(stuck, ["plugin.json": manifest("dev-stuck"), "README.md": readme, "Plugin.swift": native("s1", unload: "return 3")])
        check(describe(try apply(stuck)), "applied")
        try write(stuck, ["Plugin.swift": native("s2")])
        check(describe(try apply(stuck)), "restart", "unload が失敗したら再起動")
        check(go("dev-stuck"), 0, "止まったまま")

        let broken = base.appendingPathComponent("broken")
        try write(broken, ["plugin.json": manifest("dev-broken"), "README.md": readme, "Plugin.swift": native("b1")])
        check(describe(try apply(broken)), "applied")
        try write(broken, ["Plugin.swift": native("b2", load: "return 9")])
        check(describe(try apply(broken)), "restart", "新しい世代の load が失敗")
        check(go("dev-broken"), 0, "失敗した世代の登録は残らない")
    }

    suite("Plugin Dev: 信頼とキャッシュ") {
        let source = base.appendingPathComponent("script")
        let script = { (n: Int) in "function palette() { return [\"#FF0000\"]; }\nfunction highlight() { return [0, \(n), 0]; }\n" }
        let published = store.appendingPathComponent("dev-script")
        try write(published, ["plugin.json": manifest("dev-script", version: "0.9", native: false), "main.js": script(1), "README.md": readme])
        PluginStore.developmentChanged()
        check(PluginStore.installed("dev-script")?.version, "0.9", "公開版")
        try write(source, ["plugin.json": manifest("dev-script", native: false), "main.js": script(2), "README.md": readme])
        asked = []
        check(describe(try apply(source, scope: nil)), "cancelled", "断れば読み込まない")
        check(PluginStore.installed("dev-script")?.version, "0.9", "断ったら公開版のまま")
        check(describe(try apply(source, scope: .build)), "applied")
        check(PluginStore.installed("dev-script")?.version, "1.0", "開発版が優先")
        check(PluginStore.installedIDs.contains("dev-script"), "一覧に出る")
        let file = URL(fileURLWithPath: "/a.demo")
        let length = { Highlighter(folder: PluginStore.folder("dev-script"), name: "x")?.spans("abcdef", file: file).first?.range.length }
        check(length(), 2, "開発版の内容")
        let first = PluginStore.revision("dev-script")
        check(describe(try apply(source, scope: .build)), "applied")
        check(asked.count, 2, "同じビルドは聞かない")
        try write(source, ["main.js": script(3)])
        check(describe(try apply(source, scope: .build)), "applied")
        check(asked.count, 3, "「このビルドだけ」は内容が変わると聞く")
        check(length(), 3, "同じ版でも新しい内容になる")
        check(first != PluginStore.revision("dev-script"), "世代で識別が変わる")
        check(!PluginStore.hasUpdate("dev-script"), "自動更新の対象にしない")

        check(describe(try apply(source, scope: .folder)), "applied")
        try write(source, ["main.js": script(4)])
        check(describe(try apply(source, scope: .folder)), "applied")
        let count = asked.count
        let record = PluginDev.storedRecord("dev-script")!
        try write(source, ["main.js": script(5)])
        check(describe(try apply(source, scope: .folder)), "applied")
        check(PluginDev.storedRecord("dev-script")!.generation > record.generation, "世代が進む")
        let before = asked.count
        try write(source, ["plugin.json": manifest("dev-script", native: false, permissions: ["network"])])
        check(describe(try apply(source, scope: .folder)), "applied")
        check(asked.count, before + 1, "権限が増えたら聞く")
        check(before >= count, "記録")
        let moved = base.appendingPathComponent("moved")
        try FileManager.default.copyItem(at: source, to: moved)
        check(describe(try apply(moved, scope: .folder)), "applied")
        check(asked.count, before + 2, "フォルダが違えば聞く")

        let attributes = try FileManager.default.attributesOfItem(atPath: store.appendingPathComponent(".dev/trust.json").path)
        check((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "記録は本人だけが読める")
        check(PluginTrust.allowUnsigned || PluginTrust.verifyInstalled(published, info: PluginStore.installed("dev-script")!, files: ["main.js"]) != nil,
              "通常の未署名プラグインは今までどおり断る")

        let live = PluginStore.folder("dev-script")
        try Data(script(6).utf8).write(to: live.appendingPathComponent("main.js"))
        PluginDev.reset()
        PluginStore.developmentChanged()
        check(!PluginDev.isActive("dev-script"), "成果物だけ変わったものは読み込まない")
        check(PluginStore.installed("dev-script")?.version, "0.9", "公開版に戻る")

        check(describe(try apply(source, scope: .folder)), "applied")
        let generation = "\(PluginDev.storedRecord("dev-script")!.generation)"
        PluginDev.cleanUp()
        let left = try FileManager.default.contentsOfDirectory(atPath: store.appendingPathComponent(".dev").path).filter { Int($0) != nil }
        check(left.contains(generation), "使っている世代は残す")
        check(left.count <= 4, "古い世代を消す")
        var detached: PluginDev.Outcome?
        PluginDev.detach("dev-script") { detached = $0 }
        pump { detached != nil }
        check(PluginStore.installed("dev-script")?.version, "0.9", "外すと公開版に戻る")
        check(length(), 1, "公開版の内容")
        check(FileManager.default.fileExists(atPath: source.appendingPathComponent("main.js").path), "作者のフォルダは消さない")

        let context = JSContext()!
        PluginDev.prepare(context, folder: store.appendingPathComponent(".dev/1/Plugins/x"))
        context.evaluateScript("console.log('hello', 3)")
        check(PluginDevLog.entries.last?.text, "hello 3", "開発版の console はログに出る")
        let normal = JSContext()!
        PluginDev.prepare(normal, folder: published)
        normal.evaluateScript("console.log('from published')")
        check(!PluginDevLog.entries.contains { $0.text == "from published" }, "公開版の console はログに出ない")
    }

    suite("Plugin Dev: 検証") {
        for template in DevTemplate.allCases {
            let report = PluginLint.check(template.files(id: "demo-x", name: "デモ \"x\"", author: "me").map { PluginLint.File(path: $0.path, data: Data($0.text.utf8)) })
            check(report.errors.map(\.message), [], "雛形 \(template)")
            check(report.warnings.map(\.message), [], "雛形の警告 \(template)")
            if template == .native { check(report.requirement?.version, 1, "雛形は最小の版") }
        }
        check(DevTemplate.suggestedID("My Plugin 2!"), "my-plugin-2", "名前から id")

        let functions = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }.flatMap { url -> [String] in
                let text = try String(contentsOf: url, encoding: .utf8)
                return text.components(separatedBy: "@_cdecl(\"flarestack_host_").dropFirst().map { String($0.prefix { $0 != "\"" }) }
            }
        check(Set(functions), Set(PluginLint.symbols.keys), "対応表が本体の関数と一致")
        check(Set(HostAPI.events), Set(PluginLint.events.keys), "対応表が本体のイベントと一致")
        check(PluginLint.symbols.values.max(), Int(HostAPI.version), "対応表の最新が本体の版と一致")
        let kitText = try ["PluginKit/CAPI/FlareStackHost.swift", "PluginKit/CAPI6/FlareStackHost6.swift"].map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }.joined()
        let names = try NSRegularExpression(pattern: #"\n    static (?:func|var) (\w+)"#).matches(in: kitText, range: NSRange(location: 0, length: (kitText as NSString).length))
            .map { (kitText as NSString).substring(with: $0.range(at: 1)) }
        check(Set(names).subtracting(["function"]).subtracting(["decode", "encode"]), Set(PluginLint.members.keys), "対応表が Host の関数と一致")
        for name in ["FlareStackHost", "FlareStackHost6"] {
            let source = root.appendingPathComponent("PluginKit/\(name.hasSuffix("6") ? "CAPI6" : "CAPI")/\(name).swift")
            check(try Data(contentsOf: kit.appendingPathComponent("\(name).swift.txt")), try Data(contentsOf: source), "\(name) の写しが最新")
        }

        func requirement(_ code: String) -> PluginLint.Requirement? {
            PluginLint.check(files(["plugin.json": manifest("demo"), "README.md": readme, "Plugin.swift": "@_cdecl(\"flarestack_plugin_load_c\")\nfunc load() {}\n" + code])).requirement
        }
        check(requirement("// Host.log(\"x\")\nlet a = \"Host.log\"\nfunc f() { Host.toast(\"a\") }")?.version, 1, "コメントと文字列は数えない")
        check(requirement("func f() { print(\"\\(Host.selectedLines)\") }")?.version, 5, "文字列の中の式は数える")
        check(requirement("\nfunc f() { Host.setRangeMarks([], color: \"\") }")?.line, 4, "原因の行")
        check(requirement("func f() { Host.onEvent(\"terminal_selection\") { _, _ in } }")?.version, 3, "イベントの版")
        check(requirement("func f() { Host.function(\"pipe_start\", as: Int.self) }")?.version, 3, "直接の呼び出し")

        func errors(_ changes: [String: String]) -> [String] {
            var values = ["plugin.json": manifest("demo"), "README.md": readme, "Plugin.swift": native("1").replacingOccurrences(of: "Host.log(\"ping 1\")", with: "")]
            values.merge(changes) { $1 }
            return PluginLint.check(files(values.filter { !$0.value.isEmpty })).errors.map(\.message)
        }
        check(errors([:]), [], "正しいプラグイン")
        let bad: [(String, [String: String], String)] = [
            ("動的なイベント名", ["More.swift": "let n = \"file_opened\"\nfunc g() { Host.onEvent(n) { _, _ in } }"], "イベント名"),
            ("Host の別名", ["More.swift": "typealias H = Host"], "Host は"),
            ("存在しない関数", ["More.swift": "func g() { Host.fly() }"], "Host.fly"),
            ("低い hostAPI", ["More.swift": "func g() { Host.log(\"x\") }"], "低すぎます"),
            ("apiVersion", ["plugin.json": manifest("demo", extra: "  \"apiVersion\": 11,\n")], "apiVersion"),
            ("重複したキー", ["plugin.json": manifest("demo", extra: "  \"hostAPI\": 1,\n")], "2回"),
            ("知らない権限", ["plugin.json": manifest("demo", permissions: ["root"])], "知らない権限"),
            ("id の形式", ["plugin.json": manifest("Demo")], "id は"),
            ("版の形式", ["plugin.json": manifest("demo", version: "1")], "version は"),
            ("更新履歴", ["README.md": "# x\n"], "更新履歴"),
            ("README なし", ["README.md": ""], "README.md がありません"),
            ("入口なし", ["Plugin.swift": "let a = 1"], "flarestack_plugin_load_c"),
            ("向きを変える文字", ["More.swift": "let a = \"\u{202E}\""], "不可視文字"),
            ("NUL", ["More.swift": "a\0b"], "UTF-8 のテキスト"),
            ("大文字と小文字", ["plugin.swift": "let z = 1"], "大文字と小文字"),
            ("下のフォルダの Swift", ["sub/A.swift": "let z = 1"], "直下"),
            ("上のフォルダ", ["../x.md": "x"], "ファイル名"),
            ("使えない種類", ["run.sh": "echo"], "種類"),
            ("大きすぎる", ["big.txt": String(repeating: "a", count: PluginLint.maxFileSize + 1)], "大きすぎます"),
        ]
        for (label, change, expected) in bad { check(errors(change).contains { $0.contains(expected) }, "\(label) を検出: \(errors(change))") }
        let console = PluginLint.check(files(["plugin.json": manifest("demo", native: false), "README.md": readme, "main.js": "function render() { return `${console.log(1)}`; }"]))
        check(console.errors.map(\.message).contains { $0.contains("console") }, "console を検出")
        let quiet = PluginLint.check(files(["plugin.json": manifest("demo", native: false), "README.md": readme, "main.js": "// console.log\nfunction render() { return 'console' + /console/.source; }"]))
        check(quiet.errors.map(\.message), [], "コメント・文字列・正規表現の console は数えない")
        let warned = PluginLint.check(files(["plugin.json": manifest("demo"), "README.md": readme, "Plugin.swift": native("1", unload: nil).replacingOccurrences(of: "Host.log(\"ping 1\")", with: "_ = FileManager.default")]))
        check(warned.errors.map(\.message), [], "警告だけでは止めない")
        check(warned.warnings.count, 2, "権限と unload の警告")
        let taken = PluginLint.check(files(["plugin.json": manifest("demo", native: false), "README.md": readme, "main.js": "function render() {}"]), published: ["demo": "1.0"])
        check(taken.errors.contains { $0.message.contains("公開済み") }, "公開済みの版")

        let folder = base.appendingPathComponent("links")
        try write(folder, ["plugin.json": manifest("demo"), "README.md": readme])
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("a.md").path, withDestinationPath: "README.md")
        check(PluginLint.collect(folder).issues.count, 1, "シンボリックリンクを検出")
        check(PluginLint.availability(4), "v1.4.4 以降で使えます", "使える本体")
        check(PluginLint.availability(6), "v1.5.0 以降で使えます", "v1.5.0 の hostAPI")
        check(PluginLint.availability(7), "未公開の本体が必要です", "未公開")
        check(PluginLint.digest(files(["plugin.json": "{\"id\": \"a\", \"hashes\": {}}"])), PluginLint.digest(files(["plugin.json": "{\"id\":\"a\"}"])), "hashes は数えない")
        check(PluginLint.settingHostAPI("{\n  \"abi\": \"c\",\n  \"id\": \"a\"\n}", 3).contains("\"hostAPI\": 3,"), "hostAPI を足す")
    }

    suite("Plugin Dev: 一覧と画面") {
        let items = CAPIFeedList.parse(#"[{"title":"a","detail":"b","path":"/x","line":3},{"title":"c"},{"detail":"no"}]"#)
        check(items?.count, 2, "title のないものは飛ばす")
        check(items?.first?.line, 3, "行")
        check(CAPIFeedList.parse("{}") == nil, "一覧でない JSON")
        let list = CAPIFeedList()
        var picked = ""
        list.items = items ?? []
        list.pick = { picked = $0.title }
        list.select(1)
        check(picked, "c", "押した行")

        let source = base.appendingPathComponent("script")
        let editor = EditorWindowController(project: Project(name: "t", path: source.path))
        let installed = store.appendingPathComponent("plugin-dev")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        for name in ["FlareStackHost.swift.txt", "FlareStackHost6.swift.txt"] {
            try FileManager.default.copyItem(at: kit.appendingPathComponent(name), to: installed.appendingPathComponent(name))
        }
        let panel = DevPanel(editor: editor)
        check(panel.commands.count, 4, "コマンド")
        check(DevPanel.pluginFolder(file: source.appendingPathComponent("main.js"), project: nil)?.lastPathComponent, "script", "開いたファイルから探す")
        check(DevPanel.pluginFolder(file: nil, project: base) == nil, "plugin.json がない")
        panel.commands.first { $0.id == "plugin-dev.check" }?.perform()
        pump { panel.rows.contains { $0.message == PluginLint.notice } }
        check(panel.rows.contains { $0.message == PluginLint.notice }, "安全を保証しないことを表示")
        let broken = base.appendingPathComponent("uncompilable")
        try write(broken, ["plugin.json": manifest("dev-uncompilable"), "README.md": readme, "Plugin.swift": native("x").replacingOccurrences(of: "Host.log(\"ping x\")", with: "") + "let bad: Int = \"x\"\n"])
        check(PluginLint.check(PluginLint.collect(broken).files).errors.map(\.message), [], "静的な検査は通る")
        let second = EditorWindowController(project: Project(name: "b", path: broken.path))
        let failing = DevPanel(editor: second)
        failing.commands.first { $0.id == "plugin-dev.check" }?.perform()
        pump { !failing.rows.isEmpty }
        check(failing.rows.contains { $0.error && $0.file.hasSuffix("Plugin.swift") }, "検証でコンパイルエラーを見つける")
        check(!failing.rows.contains { $0.message == PluginLint.notice }, "コンパイルできなければ申請できると出さない")
        if let index = failing.rows.firstIndex(where: { $0.error && !$0.file.isEmpty }) {
            failing.openRow(index)
            pump(5) { second.fileURL?.lastPathComponent == "Plugin.swift" }
        }
        check(second.fileURL?.lastPathComponent, "Plugin.swift", "エラーの行を押すとファイルを開く")
        failing.detach()
        second.window?.close()
        panel.detach()
        editor.window?.close()
    }

    suite("Plugin Dev: 申請") {
        let sources = files(["plugin.json": manifest("demo", native: false), "README.md": readme, "main.js": "function render() {}", "plugin.sig": "sig"])
        let submission = try DevSubmission(files: sources)
        check(submission.files.contains { $0.path == "plugin.sig" }, false, "署名は送らない")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeGitHub.self]
        let client = DevSubmit(token: "t", session: URLSession(configuration: config), wait: 1_000_000)
        check(FakeGitHub.requests.count, 0, "押すまで何も送らない")
        func submit() -> Result<URL, Error>? {
            FakeGitHub.requests = []
            var result: Result<URL, Error>?
            Task.detached {
                let value: Result<URL, Error>
                do { value = .success(try await client.submit(submission, account: try await client.account()) { _ in }) } catch { value = .failure(error) }
                DispatchQueue.main.async { result = value }
            }
            pump { result != nil }
            return result
        }
        check((try? submit()?.get())?.absoluteString, "https://github.com/infinc/FlareStackIDE/pull/7", "PR の URL")
        let writes = FakeGitHub.requests.filter { $0.method != "GET" }
        check(writes.filter { !$0.path.hasPrefix("/repos/maker/") }.map(\.path), ["/repos/infinc/FlareStackIDE/forks", "/repos/infinc/FlareStackIDE/pulls"], "本家へはフォークと PR だけ")
        let tree = writes.first { $0.path.hasSuffix("/git/trees") }?.json["tree"] as? [[String: Any]] ?? []
        check(tree.compactMap { $0["path"] as? String }.sorted(), ["plugins/demo/README.md", "plugins/demo/main.js", "plugins/demo/old.js", "plugins/demo/plugin.json"], "プラグインのフォルダだけ")
        check(tree.first { $0["path"] as? String == "plugins/demo/old.js" }?["sha"] is NSNull, "消したファイルを反映")
        check(writes.first { $0.path.hasSuffix("/git/refs") }?.json["ref"] as? String, "refs/heads/plugin/demo", "ブランチ名")
        check(writes.last?.json["head"] as? String, "maker:plugin/demo", "PR の取得元")
        FakeGitHub.existingBranch = true
        _ = submit()
        let update = FakeGitHub.requests.first { $0.method == "PATCH" && $0.path.contains("/git/refs/") }
        check(update?.json["force"] as? Bool, false, "既存のブランチを強制で上書きしない")
        FakeGitHub.status = 401
        if case .failure(let error)? = submit() { check(error.localizedDescription, "トークンが無効です", "認証エラー") } else { check(false, "認証エラー") }
        FakeGitHub.status = 200
    }
}
