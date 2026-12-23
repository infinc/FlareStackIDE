import AppKit

private final class FakeAPI: URLProtocol {
    struct Response {
        var status = 200
        var headers: [String: String] = [:]
        var chunks: [Data] = []
        var failure: URLError?
        var hangs = false
    }

    static let lock = NSLock()
    static var responses: [Response] = []
    static var requests: [(request: URLRequest, body: [String: Any])] = []

    static func session(_ list: [Response]) -> URLSession {
        lock.withLock { responses = list; requests = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeAPI.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer[0..<count]) }
            stream.close()
        }
        let body = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        let response = Self.lock.withLock { () -> Response in
            Self.requests.append((request, body))
            return Self.responses.isEmpty ? Response(status: 418) : Self.responses.removeFirst()
        }
        if let failure = response.failure, response.chunks.isEmpty {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: nil, headerFields: response.headers.merging(["content-type": response.status == 200 ? "text/event-stream" : "application/json"]) { $1 })!,
                            cacheStoragePolicy: .notAllowed)
        for chunk in response.chunks { client?.urlProtocol(self, didLoad: chunk) }
        if response.hangs { return }
        guard let failure = response.failure else {
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        Thread.sleep(forTimeInterval: 0.2)
        client?.urlProtocol(self, didFailWithError: failure)
    }

    static func sse(_ events: [[String: Any]]) -> Data {
        events.map { "event: \($0["type"]!)\ndata: ".data(using: .utf8)! + (try! JSONSerialization.data(withJSONObject: $0)) + Data("\n\n".utf8) }.reduce(Data(), +)
    }

    static func events(_ blocks: [[String: Any]], stop: String, input: Int = 10, model: String = "claude-opus-5-6") -> [[String: Any]] {
        var list: [[String: Any]] = [["type": "message_start", "message": ["model": model, "usage": ["input_tokens": input, "output_tokens": 1]] as [String: Any]]]
        for (index, block) in blocks.enumerated() {
            var start = block
            var delta: [String: Any]?
            switch block["type"] as? String {
            case "text":
                start["text"] = ""
                delta = ["type": "text_delta", "text": block["text"]!]
            case "tool_use":
                start["input"] = [String: Any]()
                let raw = block["raw"] as? String ?? String(decoding: try! JSONSerialization.data(withJSONObject: block["input"]!), as: UTF8.self)
                start["raw"] = nil
                delta = ["type": "input_json_delta", "partial_json": raw]
            default: break
            }
            list.append(["type": "content_block_start", "index": index, "content_block": start])
            if let delta { list.append(["type": "content_block_delta", "index": index, "delta": delta]) }
            list.append(["type": "content_block_stop", "index": index])
        }
        list.append(["type": "message_delta", "delta": ["stop_reason": stop], "usage": ["output_tokens": 5]])
        list.append(["type": "message_stop"])
        return list
    }

    static func reply(_ blocks: [[String: Any]], stop: String = "tool_use", input: Int = 10) -> Response { Response(chunks: [sse(events(blocks, stop: stop, input: input))]) }
    static func say(_ text: String) -> Response { reply([["type": "text", "text": text]], stop: "end_turn") }
    static func call(_ id: String, _ name: String, _ input: [String: Any]) -> [String: Any] { ["type": "tool_use", "id": id, "name": name, "input": input] }
}

private func await_<T>(seconds: Double = 30, _ body: @escaping () async throws -> T) throws -> T {
    var result: Result<T, Error>?
    Task { @MainActor in
        do { result = .success(try await body()) } catch { result = .failure(error) }
    }
    let deadline = Date().addingTimeInterval(seconds)
    while result == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    guard let result else { throw AgentError(kind: .interrupted, message: "テストが時間切れになりました") }
    return try result.get()
}

private func kind(_ body: () throws -> Void) -> AgentFileError.Kind? {
    do { try body() } catch { return (error as? AgentFileError)?.kind }
    return nil
}

private func shell(_ command: String, _ folder: URL) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = folder
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
}

private func write(_ text: String, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func contents(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }
private func leftovers(_ folder: URL) -> Int {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(".flarestack-agent-") }.count
}

private func connection(_ kind: AgentProviderKind, _ capabilities: AgentCapabilities? = nil, limits: AgentLimits? = nil) -> AgentConnection {
    var full = kind.capabilities(model: kind == .claude ? "claude-opus-5-6" : "local")
    if kind == .claude { full.thinking = .adaptive; full.effort = true } else { full.toolUse = true }
    return AgentConnection(kind: kind, baseURL: URL(string: kind.defaultURL)!, model: kind == .claude ? "claude-opus-5-6" : "local",
                           capabilities: capabilities ?? full, limits: limits ?? AgentLimits(contextWindow: 200_000, maxOutput: 4096))
}

@MainActor
private final class Harness: AgentInterface, AgentHost {
    let folder: URL
    var agentProject: URL { folder }
    var entries: [AgentEntry] = []
    var streamed = ""
    var sends: [[AgentSendItem]] = []
    var editCards: [(paths: [String], command: String?)] = []
    var commands: [String] = []
    var saves = 0
    var reloaded: [URL] = []
    var saveError: String?
    var agentOpenFile: URL?
    var onSend: ([AgentSendItem]) -> AgentSendDecision = { AgentSendDecision(allowed: Set($0.map(\.name))) }
    var onEdits: ([AgentEdit], String?) -> AgentEditDecision = { edits, _ in .finish(Set(edits.map(\.relative))) }
    var onCommand: (String) -> Bool = { _ in true }
    var onStream: (() -> Void)?

    init(_ folder: URL) { self.folder = folder }
    func agentShow(_ entry: AgentEntry) { entries.append(entry) }
    func agentStream(_ text: String) { streamed += text; if !text.isEmpty { onStream?() } }
    func agentChanged() {}
    func agentConfirmSend(_ items: [AgentSendItem]) async -> AgentSendDecision { sends.append(items); return onSend(items) }
    func agentConfirmEdits(_ edits: [AgentEdit], beforeCommand command: String?) async -> AgentEditDecision {
        editCards.append((edits.map(\.relative), command))
        return onEdits(edits, command)
    }
    func agentConfirmCommand(_ command: String, reason: String) async -> Bool { commands.append(command); return onCommand(command) }
    func agentConfirmContinue() async -> Bool { false }
    func agentSaveAll() -> String? { saves += 1; return saveError }
    func agentReload(_ paths: [URL]) { reloaded += paths }

    var errors: [String] { entries.compactMap { if case .error(let text, _) = $0 { return text } else { return nil } } }
    var interrupted: [String] { entries.compactMap { if case .interrupted(let text) = $0 { return text } else { return nil } } }
    var retryOffered: Bool { entries.contains { if case .error(_, true) = $0 { return true } else { return false } } }

    func session(_ kind: AgentProviderKind, _ responses: [FakeAPI.Response], saves: Bool = true, limits: AgentLimits? = nil,
                 patterns: [String] = [], capabilities: AgentCapabilities? = nil) throws -> AgentSession {
        let urlSession = FakeAPI.session(responses)
        return try AgentSession(host: self, interface: self, connection: connection(kind, capabilities, limits: limits), key: "test-key", savesHistory: saves, patterns: { patterns }) {
            AgentClient(connection: $0, key: $1, session: urlSession, sleep: { _ in }, random: { 0 })
        }
    }

    func session(_ responses: [FakeAPI.Response], saves: Bool = true, limits: AgentLimits? = nil) throws -> AgentSession {
        try session(.ollama, responses, saves: saves, limits: limits)
    }

    func reopen(_ file: URL, _ responses: [FakeAPI.Response]) throws -> AgentSession {
        let urlSession = FakeAPI.session(responses)
        return try AgentSession(host: self, interface: self, saved: try AgentStore.load(file), key: "test-key", patterns: { [] }) {
            AgentClient(connection: $0, key: $1, session: urlSession, sleep: { _ in }, random: { 0 })
        }
    }
}

private func run(_ session: AgentSession, _ text: String) async { await session.send(text); await session.waitUntilIdle() }

private func results(_ request: Int) -> [[String: Any]] {
    let messages = FakeAPI.requests[request].body["messages"] as? [[String: Any]] ?? []
    return (messages.last?["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "tool_result" }
}

private func requestText(_ request: Int) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: FakeAPI.requests[request].body, options: [.withoutEscapingSlashes])) ?? Data()
    return String(decoding: data, as: UTF8.self)
}

private func agentContextTests() {
    let limits = AgentLimits(contextWindow: 4096, maxOutput: 1024)
    func project(_ body: @escaping @MainActor (Harness, URL) async throws -> Void) throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("# Demo\n<img src=x>\nDemo は時計のアプリです。\n", folder.appendingPathComponent("README.md"))
        try write((1...400).map { "let filler\($0) = \($0)" }.joined(separator: "\n") + "\nfunc startAlarm() { ring() }\n", folder.appendingPathComponent("src/Alarm.swift"))
        try write("struct Other {}\n", folder.appendingPathComponent("src/Other.swift"))
        try write("TOKEN=topsecretvalue\n", folder.appendingPathComponent(".env"))
        try await_ { try await body(await Harness(folder), folder) }
    }
    suite("AI Agent: ツールのないモデル") {
        check(AgentQuery.terms("startAlarm の自動保存はどこ？"), ["startalarm", "自動保存"])
        check(AgentQuery.wantsOverview("このプロジェクトの概要を教えて") && !AgentQuery.wantsOverview("startAlarm の概要"))
        check(AgentQuery.named("Other.swift を見て", in: ["a/Another.swift", "a/Other.swift", "MyOther.swift"]), ["a/Other.swift"])
        try project { harness, folder in
            let session = try harness.session(.ollama, [FakeAPI.say("一"), FakeAPI.say("二"), FakeAPI.say("三"), FakeAPI.say("四")], limits: limits, capabilities: AgentCapabilities())
            await run(session, "このプロジェクトの概要を教えて")
            check(harness.errors, [])
            check(FakeAPI.requests[0].body["tools"] == nil)
            check(requestText(0).contains("時計のアプリ") && requestText(0).contains("src/Alarm.swift"), "README と一覧を付ける")
            check(!requestText(0).contains("<img") && !requestText(0).contains("topsecretvalue") && !requestText(0).contains(".env"))
            await run(session, "startAlarm は何をする？")
            check(requestText(1).contains("401\\tfunc startAlarm()"), "後ろの行でも該当箇所を付ける")
            let stored = String(decoding: try JSONSerialization.data(withJSONObject: await session.messages), as: UTF8.self)
            check(!stored.contains("時計のアプリ"), "添付は履歴に残さない")
            await run(session, "Other.swift を見て")
            check(requestText(2).contains("struct Other"))
            harness.agentOpenFile = folder.appendingPathComponent("src/Other.swift")
            await run(session, "このファイルを説明して")
            check(requestText(3).contains("struct Other"), "開いているファイル")
            check(harness.errors, [], "続けても文脈があふれない")
            let read = harness.entries.compactMap { if case .tool(let text, false) = $0 { return text } else { return nil } }
            check(read.contains("読み取り: README.md") && read.contains("読み取り: src/Alarm.swift"), "読んだファイルを出す")
            check(await session.sendLog.contains { $0.name == "README.md" }, "送信内容に残す")
        }
        try project { harness, folder in
            shell("git init -q", folder)
            try write("ARCHITECTURE.md\nprivate/\n", folder.appendingPathComponent(".gitignore"))
            try write("設計のメモ\n", folder.appendingPathComponent("ARCHITECTURE.md"))
            let session = try harness.session(.ollama, (0..<5).map { _ in FakeAPI.say("答") }, limits: AgentLimits(contextWindow: 8192, maxOutput: 1024), capabilities: AgentCapabilities())
            await run(session, "hi")
            check(!requestText(0).contains("README.md"), "挨拶には何も付けない")
            await run(session, "ARCHTECTURE.md はなんのファイルか、日本語で教えて")
            check(requestText(1).contains("設計のメモ") && requestText(1).contains("closest one is ARCHITECTURE.md"), "綴りの違いを補う")
            check(!requestText(1).contains("時計のアプリ"), "README で代用しない")
            check(harness.sends.map { $0.map(\.name) }, [["ARCHITECTURE.md"]], "Git の除外対象は確認してから読む")
            await run(session, "もっと詳しく")
            check(requestText(2).contains("設計のメモ"), "続きの質問は前のファイルを使う")
            check(harness.sends.count, 1, "許可したファイルは聞き直さない")
            await run(session, "Missing.swift を見て")
            check(requestText(3).contains("Missing.swift") && requestText(3).contains("was found in the project") && !requestText(3).contains("時計のアプリ"), "ないファイルはないと伝える")
            await run(session, "architecture について")
            check(requestText(4).contains("設計のメモ"), "拡張子なしの名前")
        }
        try project { harness, _ in
            let refused = FakeAPI.Response(status: 400, chunks: [Data(#"{"error":{"message":"local does not support tools"}}"#.utf8)])
            let session = try harness.session(.ollama, [refused, FakeAPI.say("一")], limits: AgentLimits(contextWindow: 8192, maxOutput: 1024))
            await run(session, "このプロジェクトの概要を教えて")
            check(FakeAPI.requests.count, 2)
            check(FakeAPI.requests[0].body["tools"] != nil && !requestText(0).contains("時計のアプリ"), "最初は今までどおりツールを渡す")
            check(FakeAPI.requests[1].body["tools"] == nil && requestText(1).contains("時計のアプリ"), "断られたら添付に切り替える")
            check(harness.errors, [])
        }
        try project { harness, _ in
            let session = try harness.session([FakeAPI.say("一")])
            await run(session, "このプロジェクトの概要を教えて")
            check(!requestText(0).contains("時計のアプリ"), "ツールが使えるモデルには添付しない")
        }
        try project { harness, folder in
            let key = "sk-ant-api03-" + String(repeating: "a1B2", count: 12)
            try write("let apiKey = \"\(key)\"\n", folder.appendingPathComponent("src/Key.swift"))
            harness.onSend = { _ in AgentSendDecision(allowed: []) }
            let session = try harness.session(.ollama, [FakeAPI.say("一")], limits: limits, capabilities: AgentCapabilities())
            await run(session, "Key.swift を見て")
            check(harness.sends.first?.map(\.name), ["src/Key.swift"], "伏せ字のあるファイルは確認する")
            check(!requestText(0).contains(key) && !requestText(0).contains("apiKey"), "断ったファイルは送らない")
        }
    }
}

func agentLiveTest(_ model: String, root: URL) throws {
    let requests = ProcessInfo.processInfo.environment["AGENT_PROMPTS"]?.components(separatedBy: "|") ?? ["このプロジェクトの概要を教えて"]
    let base = URL(string: AgentProviderKind.ollama.defaultURL)!
    try await_(seconds: 900) {
        let details = try await AgentDiscovery.details(kind: .ollama, baseURL: base, model: model, key: nil, session: AgentClient.defaultSession)
        print("上限: \(details.limits) ツール: \(details.capabilities.toolUse)")
        let harness = await Harness(root)
        let connection = AgentConnection(kind: .ollama, baseURL: base, model: model, capabilities: details.capabilities, limits: details.limits)
        let session = try await AgentSession(host: harness, interface: harness, connection: connection, key: nil, savesHistory: false, patterns: { [] })
        for text in requests {
            let start = Date(), before = await harness.entries.count
            await run(session, text)
            print("\n=== \(text)（\(Int(Date().timeIntervalSince(start))) 秒、入力 \(await session.usage.input)）")
            for entry in await harness.entries.dropFirst(before) { print(entry) }
        }
    }
}

func agentTests() {
    let defaults = UserDefaults(suiteName: "fs-agent-tests-\(UUID().uuidString)")!
    AgentSettings.defaults = defaults
    AgentKeychain.memory = [:]
    let store = FileManager.default.temporaryDirectory.appendingPathComponent("fs-agent-store-\(UUID().uuidString)")
    AgentStore.directoryOverride = store
    defer { try? FileManager.default.removeItem(at: store) }
    agentProviderTests()
    agentClientTests()
    agentSecretTests()
    agentFileTests()
    agentCommandTests()
    agentSessionTests()
    agentContextTests()
    agentPanelTests()
}

private func agentProviderTests() {
    suite("AI Agent: 接続先") {
        let tools = AgentToolbox.definitions
        func body(_ connection: AgentConnection) -> [String: Any] { AgentClient(connection: connection, key: nil).body(system: "s", tools: tools, messages: []) }
        let claude = body(connection(.claude))
        check(Set(claude.keys), ["model", "max_tokens", "stream", "system", "messages", "tools", "cache_control", "thinking", "output_config", "fallbacks"], "Claude")
        check((claude["tools"] as? [[String: Any]])?.allSatisfy { $0["eager_input_streaming"] as? Bool == true } == true, "eager")
        for kind in [AgentProviderKind.ollama, .lmstudio] {
            let local = body(connection(kind))
            check(Set(local.keys), ["model", "max_tokens", "stream", "system", "messages", "tools"], "\(kind) に非対応の項目を送らない")
            check((local["tools"] as? [[String: Any]])?.contains { $0["eager_input_streaming"] != nil } == false, "eager なし")
            check(body(connection(kind, AgentCapabilities()))["tools"] == nil, "ツール非対応")
            check(connection(kind).headers(key: "k")["anthropic-beta"] == nil, "beta なし")
        }
        check(connection(.claude).headers(key: "k")["x-api-key"], "k")
        check(connection(.claude).headers(key: "k")["anthropic-version"], "2026-10-21")
        check(connection(.ollama).headers(key: "k")["x-api-key"], nil, "Ollama にキーを送らない")
        check(connection(.lmstudio).headers(key: "k")["x-api-key"], "k")

        for bad in ["http://example.com", "http://192.168.0.2:1234", "http://localhost.evil.com", "http://user@localhost", "ftp://localhost", "http://localhost?x=1", ""] {
            check(AgentConnection.validate(bad, kind: .ollama) == nil, "拒否: \(bad)")
        }
        for good in ["http://localhost:11434", "http://127.0.0.1:1/", "http://[::1]:1234"] { check(AgentConnection.validate(good, kind: .lmstudio) != nil, "許可: \(good)") }
        check(AgentConnection.validate("http://localhost:1", kind: .claude) == nil, "Claude は固定")
    }
    suite("AI Agent: 上限") {
        let claude = AgentDiscovery.claude(["max_input_tokens": 1_000_000, "max_tokens": 128_000,
                                            "capabilities": ["thinking": ["types": ["adaptive": ["supported": true]]], "effort": ["supported": true]]], model: "claude-opus-5-6")
        check(claude.limits, AgentLimits(contextWindow: 1_000_000, maxOutput: 128_000))
        check(claude.capabilities.thinking, .adaptive)
        check(claude.capabilities.effort && claude.capabilities.serverFallback)
        let ollama = AgentDiscovery.ollama(["capabilities": ["completion", "tools"], "parameters": "stop \"x\"\nnum_ctx    32768", "model_info": ["llama.context_length": 131_072]])
        check(ollama.limits, AgentLimits(contextWindow: 32768, maxOutput: 4096))
        check(ollama.modelMaximum, 131_072)
        check(ollama.capabilities.toolUse)
        let plain = AgentDiscovery.ollama(["model_info": ["llama.context_length": 131_072]])
        check(plain.limits.contextWindow, 8192, "モデルの最大長は使わない")
        check(!plain.capabilities.toolUse, "不明なら非対応")
        let ps: [String: Any] = ["models": [["name": "other:latest", "context_length": 1], ["name": "llama3:latest", "context_length": 4096]]]
        check(AgentDiscovery.loadedContext(ps, model: "llama3"), 4096, "読み込み中の長さ")
        check(AgentDiscovery.loadedContext(ps, model: "missing"), nil)
        check(AgentDiscovery.ollama([:], loaded: 4096).limits, AgentLimits(contextWindow: 4096, maxOutput: 1024), "ツールなしは入力を広く取る")
        let studio = AgentDiscovery.lmstudio(["models": [["key": "m", "max_context_length": 100_000, "capabilities": ["trained_for_tool_use": true],
                                                          "loaded_instances": [["id": "m", "config": ["context_length": 6000]]]] as [String: Any]]], model: "m")
        check(studio.limits, AgentLimits(contextWindow: 6000, maxOutput: 3000))
        check(studio.capabilities.toolUse)
        check(AgentDiscovery.lmstudio([:], model: "m").limits, AgentLimits(contextWindow: 8192, maxOutput: 2048))
        AgentSettings.set("20000", "context.ollama")
        AgentSettings.set("1000", "output.ollama")
        check(AgentSettings.apply(ollama, kind: .ollama).limits, AgentLimits(contextWindow: 20000, maxOutput: 1000), "手動の上限")
        AgentSettings.set(nil, "context.ollama")
        AgentSettings.set(nil, "output.ollama")
        check(AgentSettings.confirmsSend(.claude) && !AgentSettings.confirmsSend(.ollama), "送信確認の既定")
    }
}

private func agentClientTests() {
    suite("AI Agent: SSE") {
        let events = FakeAPI.events([["type": "thinking", "thinking": "", "signature": "sig"], ["type": "text", "text": "日本語🙂"],
                                     FakeAPI.call("a", "read_file", ["path": "あ.txt"])], stop: "tool_use")
        var parser = AgentSSE(), reply = AgentReply(), text = ""
        for byte in Data(": ping\r\n\r\n".utf8) + FakeAPI.sse(events) { if let event = try parser.feed(byte) { text += try reply.apply(event) ?? "" } }
        check(text, "日本語🙂", "1バイトずつでも壊れない")
        check(reply.complete)
        check(reply.replayable.count, 3)
        check(reply.replayable[0]["thinking"] as? String, "", "空の thinking も残す")
        check(reply.replayable[0]["signature"] as? String, "sig")
        check(reply.calls.first?.input["path"] as? String, "あ.txt")
        check(reply.usage.output, 5)

        var broken = AgentReply()
        for event in FakeAPI.events([["type": "tool_use", "id": "x", "name": "read_file", "raw": "{\"path\": \"a"]], stop: "tool_use") { _ = try broken.apply(event) }
        check(broken.calls.first?.invalid, "{\"path\": \"a")
        check(AgentToolbox.invalid(broken.calls[0])?.contains("INVALID_JSON") == true)

        var fallback = AgentReply()
        for event in FakeAPI.events([["type": "thinking", "thinking": "a"], ["type": "text", "text": "前"], FakeAPI.call("old", "read_file", ["path": "a"]),
                                     ["type": "fallback"], ["type": "thinking", "thinking": "b"], FakeAPI.call("new", "read_file", ["path": "b"])], stop: "tool_use") { _ = try fallback.apply(event) }
        check(fallback.calls.map(\.id), ["new"], "fallback より前のツールは実行しない")
        check(fallback.replayable.compactMap { $0["type"] as? String }, ["text", "fallback", "thinking", "tool_use"])
    }
    suite("AI Agent: 再試行") {
        check(AgentClient.delay(attempt: 0, retryAfter: nil, random: 0.5), 1.5)
        check(AgentClient.delay(attempt: 1, retryAfter: 10, random: 0.5), 10)
        check(AgentClient.delay(attempt: 0, retryAfter: 61, random: 0), nil)
        func send(_ responses: [FakeAPI.Response]) -> (reply: AgentReply?, error: AgentError?, waits: [Double], partial: String) {
            var waits: [Double] = [], partial = ""
            let client = AgentClient(connection: connection(.claude), key: "k", session: FakeAPI.session(responses), sleep: { waits.append($0) }, random: { 0 })
            do {
                let reply = try await_ { try await client.send(system: "s", tools: [], messages: [], onText: { partial += $0 }, onRetry: { _, _ in }) }
                return (reply, nil, waits, partial)
            } catch { return (nil, error as? AgentError, waits, partial) }
        }
        let ok = send([.init(status: 429, headers: ["retry-after": "7"]), .init(failure: URLError(.cannotConnectToHost)), FakeAPI.say("はい")])
        check(ok.reply?.text, "はい")
        check(ok.waits, [7, 2])
        check(send([.init(status: 529), .init(status: 529), .init(status: 529), FakeAPI.say("x")]).error?.kind, .http(529), "最大2回")
        check(FakeAPI.requests.count, 3)
        let auth = send([.init(status: 401, chunks: [Data(#"{"error":{"message":"bad"}}"#.utf8)]), FakeAPI.say("x")])
        check(auth.error?.kind, .http(401))
        check(FakeAPI.requests.count, 1, "401 は再試行しない")
        let events = FakeAPI.events([["type": "text", "text": "途中"]], stop: "end_turn")
        let cut = send([.init(chunks: [FakeAPI.sse(Array(events.prefix(3)))], failure: URLError(.networkConnectionLost)), FakeAPI.say("x")])
        check(cut.error?.kind, .interrupted)
        check(FakeAPI.requests.count, 1, "受信後は再試行しない")
        let ended = send([.init(chunks: [FakeAPI.sse(Array(events.dropLast()))]), FakeAPI.say("x")])
        check(ended.error?.kind, .interrupted, "message_stop がなければ未完")
        check(ended.partial, "途中")
        let failed = send([.init(chunks: [FakeAPI.sse(Array(events.prefix(1)) + [["type": "error", "error": ["message": "overloaded"]]])]), FakeAPI.say("x")])
        check(failed.error?.kind, .interrupted)
        check(FakeAPI.requests.count, 1)
    }
}

private func agentSecretTests() {
    suite("AI Agent: 秘密情報") {
        let digits = "Ab3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3z"
        for secret in ["sk-ant-" + "api03-\(digits)", "sk-" + "proj-\(digits)", "AKIA" + "IOSFODNN7ABCDEFG", "ghp" + "_\(digits)", "xoxb" + "-1234567890-abcdef",
                       "AIza" + digits, "eyJhbGciOiJI." + "eyJzdWIiOiIx.c2lnbmF0dXJl"] {
            let result = AgentSecrets.redact("a \(secret) b")
            check(!result.text.contains(secret) && result.count > 0, "検出: \(secret.prefix(6))")
        }
        let block = "x\n-----BEGIN RSA " + "PRIVATE KEY-----\r\nabc\r\ndef\r\n-----END RSA " + "PRIVATE KEY-----\ny"
        let hidden = AgentSecrets.redact(block)
        check(!hidden.text.contains("abc"))
        check(hidden.text.components(separatedBy: "\n").count, block.components(separatedBy: "\n").count, "行数を保つ")
        check(AgentSecrets.redact("postgres://user:p4ssw0rd@host/db").text, "postgres://user:[伏せ字:接続文字列]@host/db")
        check(AgentSecrets.redact("let apiKey: String = \"\(digits)\"").count, 1)
        check(AgentSecrets.redact("DB_PASSWORD=\(digits)").count, 1)
        for safe in ["let token = nextToken()", "password: String", "key = \"title\"", "let secret = \"$SECRET_VALUE_1\"", "tokenCount = 1234"] {
            check(AgentSecrets.redact(safe).count, 0, "誤検出しない: \(safe)")
        }
        for path in [".env", ".env.local", "a/.ENV", "prod.env", "certs/a.pem", ".git/config", "x/id_rsa", ".aws/credentials"] { check(AgentSecrets.blocked(path, patterns: []), path) }
        for path in ["a.swift", "environment.ts", "src/keys.swift"] { check(!AgentSecrets.blocked(path, patterns: []), path) }
        check(AgentSecrets.blocked("private/x/a.txt", patterns: ["private/"]))
        check(AgentSecrets.blocked("src/a.LOG", patterns: ["*.log"]))
        check(!AgentSecrets.blocked("src/private.txt", patterns: ["private/"]))
    }
}

private func call(_ name: String, _ input: [String: Any], id: String = "t") -> AgentToolCall { AgentToolCall(id: id, name: name, input: input, invalid: nil) }
private func text(_ output: AgentToolOutput) -> String { output.chunks.map(\.text).joined(separator: "\n") }

private func agentFileTests() {
    suite("AI Agent: ファイルの反映") {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = try AgentRoot(folder)
        let file = folder.appendingPathComponent("a.txt")
        func edit(_ old: String, _ new: String, _ path: String = "a.txt") throws -> AgentEdit {
            let edits = AgentEdits(root: root)
            try edits.replace(path, old: old, new: new)
            return edits.drafts[0]
        }
        try write("one two", file)
        chmod(file.path, 0o755)
        setxattr(file.path, "fs.test", "v", 1, 0, 0)
        let first = try edit("two", "2")
        try root.apply(first)
        check(contents(file), "one 2")
        var info = stat()
        stat(file.path, &info)
        check(info.st_mode & 0o777, 0o755, "権限を保つ")
        check(getxattr(file.path, "fs.test", nil, 0, 0, 0), 1, "拡張属性を保つ")
        try root.revert(first)
        check(contents(file), "one two", "取り消し")

        let stale = try edit("one", "1")
        try write("changed", file)
        check(kind { try root.apply(stale) }, .changed)
        check(contents(file), "changed")

        let raced = try edit("changed", "x")
        root.beforeSwap = { try? write("other", file) }
        check(kind { try root.apply(raced) }, .changed, "照合の後の変更")
        check(contents(file), "other")
        let replaced = try edit("other", "x")
        root.beforeSwap = { try? FileManager.default.removeItem(at: file); try? write("newfile", file) }
        check(kind { try root.apply(replaced) }, .changed, "ファイルの差し替え")
        check(contents(file), "newfile")
        let outside = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: outside) }
        try write("outside", outside.appendingPathComponent("a.txt"))
        let linked = try edit("newfile", "x")
        root.beforeSwap = {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside.appendingPathComponent("a.txt"))
        }
        check(kind { try root.apply(linked) } != nil, "リンクへの差し替え")
        check(contents(outside.appendingPathComponent("a.txt")), "outside")
        try FileManager.default.removeItem(at: file)

        root.beforeSwap = nil
        try write("sub", folder.appendingPathComponent("d/a.txt"))
        let nested = try edit("sub", "x", "d/a.txt")
        root.beforeSwap = {
            try? FileManager.default.moveItem(at: folder.appendingPathComponent("d"), to: folder.appendingPathComponent("moved"))
            try? FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("d"), withDestinationURL: outside)
        }
        check(kind { try root.apply(nested) }, .moved, "親フォルダの差し替え")
        check(contents(outside.appendingPathComponent("a.txt")), "outside")
        check(contents(folder.appendingPathComponent("moved/a.txt")), "sub")
        root.beforeSwap = nil
        check(kind { _ = try root.resolve("d/a.txt") }, .outside, "外へのリンク")
        check(kind { _ = try root.read("d/a.txt") }, .outside)

        let edits = AgentEdits(root: root)
        try edits.create("new/deep/b.txt", content: "b\n")
        try edits.create("c.txt", content: "mine")
        try write("theirs", folder.appendingPathComponent("c.txt"))
        let outcome = edits.finish(accepting: ["new/deep/b.txt", "c.txt"])
        check(outcome.applied.map(\.relative), ["new/deep/b.txt"])
        check(outcome.failed.map(\.edit.relative), ["c.txt"], "新規の衝突")
        check(contents(folder.appendingPathComponent("c.txt")), "theirs")
        try write("edited", folder.appendingPathComponent("new/deep/b.txt"))
        check(kind { try root.revert(outcome.applied[0]) }, .changed, "変わった新規ファイルは消さない")
        check(leftovers(folder) + leftovers(folder.appendingPathComponent("moved")), 0, "一時ファイルを残さない")

        let sjis = TextFormat(encoding: .shiftJIS, lineEnding: .crlf)
        let data = try TextFile.encode("日本語です。これは文字コードの確認です。\n二行目\n", format: sjis)
        try data.write(to: file)
        try root.apply(try edit("二行目", "三行目"))
        check(try Data(contentsOf: file), try TextFile.encode("日本語です。これは文字コードの確認です。\n三行目\n", format: sjis), "Shift_JIS と CRLF を保つ")
        try write("a\r\nb\n", file)
        try root.apply(try edit("a", "x"))
        check(contents(file), "x\r\nb\n", "混在した改行を変えない")
        try write("aa aa", file)
        check(kind { _ = try edit("aa", "x") }, .conflict, "複数の一致")
        check(kind { _ = try edit("zz", "x") }, .missing)

        for bad in ["../x", "/etc/passwd", "a/../../x", "a\0b"] { check(kind { _ = try root.resolve(bad) }, .outside, "拒否") }
        check(try root.resolve(root.path + "/a.txt"), "a.txt")

        let swapped = folder.path + "-old"
        try FileManager.default.moveItem(atPath: folder.path, toPath: swapped)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        check(kind { close(try root.open()) }, .moved, "ルートの差し替え")
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(atPath: swapped, toPath: folder.path)
    }
    suite("AI Agent: ツール") {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        shell("git init -q", folder)
        try write("ignored.txt\n", folder.appendingPathComponent(".gitignore"))
        try write("needle", folder.appendingPathComponent("ignored.txt"))
        try write("needle", folder.appendingPathComponent(".env"))
        try write("needle", folder.appendingPathComponent("skip/a.txt"))
        let secret = "Ab3dE5fG7hJ9kL1mN3pQ5rS7"
        try write("line1\napiKey = \"\(secret)\"\nneedle here\n", folder.appendingPathComponent("src/main.txt"))
        try Data([0, 1, 2, 3, 0, 0]).write(to: folder.appendingPathComponent("bin.dat"))
        try write(String(repeating: "x", count: 1_000_001), folder.appendingPathComponent("big.txt"))
        let root = try AgentRoot(folder), edits = AgentEdits(root: root)
        let runner = AgentToolRunner(root: root, edits: edits, patterns: { ["skip/"] }, contextWindow: 200_000)

        check(text(runner.run(call("list_files", [:]))).components(separatedBy: "\n"), [".gitignore", "big.txt", "bin.dat", "src/main.txt"])
        let found = runner.run(call("search", ["query": "needle"]))
        check(text(found), "src/main.txt:3: needle here", "除外したファイルを検索しない")
        check(text(runner.run(call("search", ["query": secret]))), "No matches.", "秘密の値で探れない")
        for path in [".env", "ignored.txt", "skip/a.txt", "bin.dat", "big.txt", "none.txt", "../x"] { check(runner.run(call("read_file", ["path": path])).isError, "読めない: \(path)") }
        let read = runner.run(call("read_file", ["path": "src/main.txt"]))
        check(!text(read).contains(secret))
        check(read.chunks[0].item?.redactions, 1)
        check(read.chunks[0].raw?.contains(secret) == true)
        check(text(runner.run(call("read_file", ["path": "src/main.txt", "start_line": 3, "end_line": 3]))), "3\tneedle here")
        check(runner.run(call("edit_file", ["path": "src/main.txt", "old_string": "apiKey = \"[伏せ字:値]\"", "new_string": "x"])).isError, "伏せ字を含む編集")
        check(runner.run(call("create_file", ["path": ".env.new", "content": "x"])).isError)
        check(runner.run(call("create_file", ["path": ".git/hooks/pre-commit", "content": "x"])).isError)
        check(!runner.run(call("edit_file", ["path": "src/main.txt", "old_string": "line1", "new_string": "draft"])).isError)
        check(text(runner.run(call("read_file", ["path": "src/main.txt", "end_line": 1]))).hasPrefix("1\tdraft"), "下書きを読む")
        check(text(runner.run(call("search", ["query": "draft"]))), "src/main.txt:1: draft")
        check(contents(folder.appendingPathComponent("src/main.txt"))?.hasPrefix("line1"), true, "承認まで書かない")

        check(AgentToolbox.invalid(call("read_file", ["path": 1])) != nil)
        check(AgentToolbox.invalid(call("read_file", [:])) != nil)
        check(AgentToolbox.invalid(call("read_file", ["path": "a", "extra": "b"])) != nil)
        check(AgentToolbox.invalid(call("search", ["query": "a", "regex": 1])) != nil)
        check(AgentToolbox.invalid(call("read_file", ["path": "a", "start_line": true])) != nil)
        check(AgentToolbox.invalid(call("read_file", ["path": "a", "start_line": 1])), nil)
        check(AgentToolbox.invalid(call("delete_file", ["path": "a"])) != nil)
    }
}

private func agentCommandTests() {
    suite("AI Agent: コマンド") {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = try AgentRoot(folder)
        let environment = AgentCommand.environment(path: "/usr/bin:/bin", base: ["HOME": folder.path, "SECRET_TOKEN": "x", "LC_ALL": "C", "ZDOTDIR": folder.path])
        check(Set(environment.keys), ["HOME", "LC_ALL", "PATH", "TERM", "NO_COLOR"])
        for name in [".zshenv", ".zshrc", ".zprofile"] { try write("echo LOADED\n", folder.appendingPathComponent(name)) }
        let plain = try AgentCommand().run("pwd -P; echo err >&2; echo \"[$SECRET_TOKEN]\"; cat; exit 3", root: root, environment: environment)
        check(plain.output, "\(root.path)\nerr\n[]\n", "初期化ファイル・環境変数・入力を渡さない")
        check(plain.status, 3)

        func alive(_ file: String) -> Bool {
            guard let pid = contents(folder.appendingPathComponent(file)).flatMap({ pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) else { return true }
            let deadline = Date().addingTimeInterval(2)
            while kill(pid, 0) == 0, Date() < deadline { usleep(20_000) }
            return kill(pid, 0) == 0
        }
        var began = Date()
        let timed = try AgentCommand().run("(sleep 60 & echo $! > child; wait) & wait", root: root, environment: environment, timeout: 0.5)
        check(timed.timedOut)
        check(!alive("child"), "孫プロセスも止める")
        check(Date().timeIntervalSince(began) < 5)
        let stubborn = try AgentCommand().run("trap '' TERM; echo $$ > stubborn; while true; do sleep 0.1; done", root: root, environment: environment, timeout: 0.3)
        check(stubborn.timedOut)
        check(!alive("stubborn"), "SIGTERM を無視しても止める")
        began = Date()
        let background = try AgentCommand().run("sleep 60 & echo $! > back; echo done", root: root, environment: environment)
        check(background.output, "done\n")
        check(!alive("back"), "残った処理を止める")
        check(Date().timeIntervalSince(began) < 5)
        let cancelled = AgentCommand()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { cancelled.cancel() }
        check(try cancelled.run("sleep 60", root: root, environment: environment).stopped)
        let long = try AgentCommand().run("echo START; yes 0123456789 | head -n 100000; echo END", root: root, environment: environment)
        check(long.output.hasPrefix("START") && long.output.hasSuffix("END\n") && long.output.contains("omitted") && long.output.utf8.count < 40_000, "長い出力")

        try write("before", folder.appendingPathComponent("m.txt"))
        try write("gone", folder.appendingPathComponent("d.txt"))
        try Data([0, 1]).write(to: folder.appendingPathComponent("b.bin"))
        let before = AgentSnapshot.take(root)
        _ = try AgentCommand().run("echo after > m.txt; rm d.txt; echo new > c.txt; printf 'zzz' > b.bin; mkdir -p node_modules; echo x > node_modules/x", root: root, environment: environment)
        let changes = AgentCommandChange.between(before, AgentSnapshot.take(root, previous: before))
        check(changes.map { "\($0.kind.rawValue) \($0.relative) \($0.undoable)" }, ["変更 b.bin false", "作成 c.txt true", "削除 d.txt true", "変更 m.txt true"])
        try changes[3].undo(root)
        try changes[2].undo(root)
        check(contents(folder.appendingPathComponent("m.txt")), "before")
        check(contents(folder.appendingPathComponent("d.txt")), "gone")
        try write("later", folder.appendingPathComponent("c.txt"))
        check(kind { try changes[1].undo(root) }, .changed, "後から変わったら戻さない")

        let moved = folder.path + "-old"
        try FileManager.default.moveItem(atPath: folder.path, toPath: moved)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        check(kind { _ = try AgentCommand().run("touch ran", root: root, environment: environment) }, .moved, "作業フォルダの差し替え")
        check(contents(folder.appendingPathComponent("ran")), nil)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(atPath: moved, toPath: folder.path)
    }
}

private func agentSessionTests() {
    func project(_ body: @escaping @MainActor (Harness, URL) async throws -> Void) throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("hello world\n", folder.appendingPathComponent("a.txt"))
        try await_ { try await body(await Harness(folder), folder) }
    }
    suite("AI Agent: 権限と編集") {
        for permission in AgentPermission.allCases {
            try project { harness, folder in
                let session = try harness.session([FakeAPI.reply([
                    FakeAPI.call("1", "read_file", ["path": "a.txt"]), FakeAPI.call("2", "edit_file", ["path": "a.txt", "old_string": "world", "new_string": "there"]),
                    FakeAPI.call("3", "create_file", ["path": "b.txt", "content": "b"]), FakeAPI.call("4", "run_command", ["command": "cat a.txt; echo hi > made.txt", "reason": "r"]),
                ]), FakeAPI.say("done")])
                session.setPermission(permission)
                await run(session, "やって")
                check(FakeAPI.requests.count, 2)
                let errors = results(1).map { $0["is_error"] as? Bool ?? false }
                check(results(1).map { $0["tool_use_id"] as? String }, ["1", "2", "3", "4"], "全部を1つの返事で返す")
                check(errors, [false, permission == .read, permission == .read, permission != .command], "\(permission)")
                let refusals = harness.entries.filter { if case .info(let text) = $0 { return text.contains("権限が必要です") } else { return false } }.count
                check(refusals, permission == .read ? 3 : permission == .write ? 1 : 0, "断った理由を出す")
                check(harness.commands.count, permission == .command ? 1 : 0)
                check(contents(folder.appendingPathComponent("a.txt")), permission == .read ? "hello world\n" : "hello there\n")
                check(contents(folder.appendingPathComponent("made.txt")) != nil, permission == .command)
                if permission == .command {
                    check(harness.editCards.first?.command != nil, "コマンドの前に編集案を決める")
                    check((results(1)[3]["content"] as? String)?.contains("hello there") == true, "ディスク上の反映後の状態で動く")
                    check((results(1)[3]["content"] as? String)?.contains("A made.txt") == true)
                }
                let first = FakeAPI.requests[0].body["tools"] as? NSArray, second = FakeAPI.requests[1].body["tools"] as? NSArray
                check(first, second, "ツール一覧は変わらない")
            }
        }
        try project { harness, folder in
            let session = try harness.session([FakeAPI.reply([FakeAPI.call("1", "edit_file", ["path": "a.txt", "old_string": "world", "new_string": "x"]),
                                                              FakeAPI.call("2", "run_command", ["command": "touch ran", "reason": "r"])]), FakeAPI.say("done"), FakeAPI.say("ok")])
            session.setPermission(.command)
            harness.onEdits = { _, command in command == nil ? .finish([]) : .abort }
            await run(session, "やって")
            check(harness.commands, [], "編集案が残る間は実行しない")
            check(contents(folder.appendingPathComponent("ran")), nil)
            check(contents(folder.appendingPathComponent("a.txt")), "hello world\n", "却下")
            await run(session, "次")
            check(requestText(2).contains("Rejected by the user"), "却下を次の送信で伝える")
        }
        try project { harness, folder in
            let session = try harness.session([FakeAPI.reply([FakeAPI.call("1", "edit_file", ["path": "a.txt", "old_string": "world", "new_string": "x"]),
                                                              FakeAPI.call("2", "create_file", ["path": "b.txt", "content": "b"])]), FakeAPI.say("done")])
            session.setPermission(.write)
            harness.onEdits = { _, _ in .finish(["a.txt"]) }
            await run(session, "やって")
            check(contents(folder.appendingPathComponent("a.txt")), "hello x\n", "一部だけ反映")
            check(contents(folder.appendingPathComponent("b.txt")), nil)
            check(harness.reloaded.map(\.lastPathComponent), ["a.txt"])
            let applied = harness.entries.compactMap { entry -> [AgentEdit]? in if case .applied(let edits) = entry { return edits } else { return nil } }
            check(session.undo(applied[0]), [])
            check(contents(folder.appendingPathComponent("a.txt")), "hello world\n")
        }
    }
    suite("AI Agent: 送信の確認") {
        try project { harness, folder in
            let secret = "Ab3dE5fG7hJ9kL1mN3pQ5rS7"
            try write("token = \"\(secret)\"\n", folder.appendingPathComponent("s.txt"))
            try write("private body", folder.appendingPathComponent("p.txt"))
            let session = try harness.session(.claude, [
                FakeAPI.reply([FakeAPI.call("1", "read_file", ["path": "a.txt"]), FakeAPI.call("2", "read_file", ["path": "p.txt"]), FakeAPI.call("3", "read_file", ["path": "s.txt"])]),
                FakeAPI.reply([FakeAPI.call("4", "search", ["query": "private|hello", "regex": true])]), FakeAPI.say("done")])
            harness.onSend = { AgentSendDecision(allowed: Set($0.map(\.name)).subtracting(["p.txt"])) }
            await run(session, "読んで sk-ant-" + "api03-\(secret)")
            check(harness.sends.count, 2)
            check(harness.sends[0].map(\.name), ["a.txt", "p.txt", "s.txt"], "まとめて1枚")
            check(harness.sends[1].map(\.name), ["p.txt"], "許可済みは聞かない")
            for index in FakeAPI.requests.indices {
                check(!requestText(index).contains("private body"), "許可していない内容を送らない")
                check(!requestText(index).contains(secret), "秘密の値を送らない")
            }
            check(requestText(1).contains("hello world"))
            check(session.sendLog.contains { $0.name == "a.txt" } && !session.sendLog.contains { $0.name == "p.txt" }, "送信記録")
            check((contents(session.store.file!) ?? secret).contains(secret), false, "履歴にも残さない")
            check((contents(session.store.file!) ?? "test-key").contains("test-key"), false, "キーを保存しない")
        }
        try project { harness, folder in
            let value = "Ab3dE5fG7hJ9kL1mN3pQ5rS7"
            try write("token = \"\(value)\"\n", folder.appendingPathComponent("s.txt"))
            let session = try harness.session(.ollama, [FakeAPI.reply([FakeAPI.call("1", "read_file", ["path": "s.txt"])]), FakeAPI.say("done")])
            harness.onSend = { AgentSendDecision(allowed: Set($0.map(\.name)), unredacted: ["s.txt"]) }
            await run(session, "読んで")
            check(requestText(1).contains(value), "誤検出を解除")
        }
    }
    suite("AI Agent: 中断と再送") {
        try project { harness, folder in
            let command = FakeAPI.reply([FakeAPI.call("1", "run_command", ["command": "echo x >> count.txt", "reason": "r"])])
            let session = try harness.session([command, .init(status: 500), .init(status: 500), .init(status: 500), FakeAPI.say("done")])
            session.setPermission(.command)
            await run(session, "やって")
            check(harness.retryOffered)
            check(session.canResume)
            session.resume()
            await session.waitUntilIdle()
            check(contents(folder.appendingPathComponent("count.txt")), "x\n", "ツールは1回だけ")
            check(FakeAPI.requests.count, 5)
            check((FakeAPI.requests[1].body["messages"] as? NSArray), (FakeAPI.requests[4].body["messages"] as? NSArray), "同じ内容を送り直す")
        }
        try project { harness, folder in
            let events = FakeAPI.events([["type": "text", "text": "途中の文"], FakeAPI.call("1", "run_command", ["command": "touch ran", "reason": "r"])], stop: "tool_use")
            let session = try harness.session([.init(chunks: [FakeAPI.sse(Array(events.dropLast(1)))], failure: URLError(.networkConnectionLost)), FakeAPI.say("done")])
            session.setPermission(.command)
            await run(session, "やって")
            check(harness.commands, [], "未完の応答のツールは実行しない")
            check(harness.interrupted, ["途中の文"])
            session.resume()
            await session.waitUntilIdle()
            check(!requestText(1).contains("途中の文"), "途中の応答を送らない")
        }
        for reason in ["refusal", "max_tokens", "schema_enforcement_failed"] {
            try project { harness, _ in
                let session = try harness.session([FakeAPI.reply([FakeAPI.call("1", "run_command", ["command": "touch ran", "reason": "r"])], stop: reason)])
                session.setPermission(.command)
                await run(session, "やって")
                check(harness.commands, [], "\(reason) では実行しない")
                check(harness.errors.count, 1)
                check(session.messages.count, 1, "\(reason) を履歴に入れない")
            }
        }
        try project { harness, _ in
            let session = try harness.session([FakeAPI.reply([["type": "tool_use", "id": "1", "name": "read_file", "raw": "{\"path\""]]), FakeAPI.say("done")])
            await run(session, "やって")
            check(results(1).first?["is_error"] as? Bool, true, "不正な JSON")
            check((results(1).first?["content"] as? String)?.contains("INVALID_JSON"), true)
        }
        try project { harness, folder in
            let session = try harness.session([FakeAPI.reply([FakeAPI.call("1", "run_command", ["command": "touch began; sleep 30", "reason": "r"]),
                                                              FakeAPI.call("2", "run_command", ["command": "touch second", "reason": "r"])]), FakeAPI.say("done")])
            session.setPermission(.command)
            session.send("やって")
            while contents(folder.appendingPathComponent("began")) == nil { try await Task.sleep(nanoseconds: 20_000_000) }
            session.stop()
            await session.waitUntilIdle()
            check(harness.commands.count, 1)
            check(contents(folder.appendingPathComponent("second")), nil)
            let last = session.messages.last?["content"] as? [[String: Any]] ?? []
            check(last.compactMap { $0["tool_use_id"] as? String }, ["1", "2"], "止めても結果をそろえる")
        }
        try project { harness, _ in
            let events = FakeAPI.events([["type": "text", "text": "長い"]], stop: "end_turn")
            let session = try harness.session([.init(chunks: [FakeAPI.sse(Array(events.prefix(3)))], hangs: true)])
            harness.onStream = { [weak session] in session?.stop() }
            await run(session, "やって")
            check(!session.running)
            check(harness.interrupted, ["長い"], "応答中の停止")
        }
        try project { harness, _ in
            let session = try harness.session([FakeAPI.say("x")], limits: AgentLimits(contextWindow: 5000, maxOutput: 4000))
            await run(session, String(repeating: "長い文章", count: 500))
            check(FakeAPI.requests.count, 0, "上限を超えるなら送らない")
            check(harness.errors.count, 1)
        }
        try project { harness, _ in
            harness.saveError = "保存できません"
            let session = try harness.session([FakeAPI.say("x")])
            await run(session, "やって")
            check(FakeAPI.requests.count, 0, "保存に失敗したら送らない")
        }
    }
    suite("AI Agent: 保存と再開") {
        try project { harness, folder in
            let session = try harness.session([FakeAPI.reply([FakeAPI.call("1", "run_command", ["command": "echo x >> count.txt", "reason": "r"]),
                                                              FakeAPI.call("2", "read_file", ["path": "a.txt"]),
                                                              FakeAPI.call("3", "edit_file", ["path": "a.txt", "old_string": "world", "new_string": "x"])]), FakeAPI.say("done"), FakeAPI.say("次")])
            session.setPermission(.command)
            await run(session, "最初の質問")
            await run(session, "二つ目")
            let file = session.store.file!
            var info = stat()
            stat(file.path, &info)
            check(info.st_mode & 0o777, 0o600)
            stat(file.deletingLastPathComponent().path, &info)
            check(info.st_mode & 0o777, 0o700)
            check(AgentStore.list(session.root.path).map(\.title), ["最初の質問"])

            let lines = (contents(file) ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }
            let copy = file.deletingLastPathComponent().appendingPathComponent("copy.jsonl")
            for count in 1...lines.count {
                try Data((lines.prefix(count).joined(separator: "\n") + "\n{\"type\":\"mess").utf8).write(to: copy)
                let before = contents(folder.appendingPathComponent("count.txt"))
                let commands = harness.commands.count
                let again = try harness.reopen(copy, [FakeAPI.say("続き")])
                check(again.permission, .read, "読み取りから始まる")
                await run(again, "続けて")
                check(FakeAPI.requests.count, 1, "\(count) 行目で終了しても再開できる")
                check(harness.commands.count, commands)
                check(contents(folder.appendingPathComponent("count.txt")), before, "再実行しない")
                let messages = FakeAPI.requests.first?.body["messages"] as? [[String: Any]] ?? []
                for (index, message) in messages.enumerated() where message["role"] as? String == "assistant" {
                    let uses = (message["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "tool_use" }.compactMap { $0["id"] as? String }
                    let next = index + 1 < messages.count ? messages[index + 1]["content"] as? [[String: Any]] ?? [] : []
                    check(next.compactMap { $0["tool_use_id"] as? String }, uses, "ツールの結果がそろう")
                }
                check(FakeAPI.requests.first?.body["system"] as? String, AgentToolbox.system(tools: true))
            }
            try Data("こわれた".utf8).write(to: copy)
            check((try? AgentStore.load(copy)) == nil, "壊れたファイル")
            try AgentStore.deleteAll(project: session.root.path)
            check(AgentStore.list(session.root.path).count, 0)
        }
        try project { harness, _ in
            let session = try harness.session([FakeAPI.say("x")], saves: false)
            await run(session, "やって")
            check(session.store.file == nil && AgentStore.list(session.root.path).isEmpty, "保存しない")
        }
        try project { harness, _ in
            for _ in 0..<(AgentStore.maxConversations + 3) { _ = try harness.session([]) }
            check(AgentStore.list(try AgentRoot(harness.folder).path).count, AgentStore.maxConversations)
        }
    }
}

@MainActor
private func buttons(_ view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }

@MainActor
private func snapshot(_ editor: EditorWindowController, _ name: String) {
    guard let folder = ProcessInfo.processInfo.environment["AGENT_SNAPSHOTS"], let view = editor.window?.contentView else { return }
    for (mode, appearance, fill) in [("dark", NSAppearance.Name.darkAqua, NSColor(white: 0.15, alpha: 1)), ("light", .aqua, NSColor(white: 0.95, alpha: 1))] {
        editor.window?.appearance = NSAppearance(named: appearance)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        view.layoutSubtreeIfNeeded()
        let area = NSRect(x: 0, y: 0, width: 330, height: view.bounds.height)
        guard let image = view.bitmapImageRepForCachingDisplay(in: area) else { return }
        view.cacheDisplay(in: area, to: image)
        let output = NSImage(size: area.size, flipped: false) { rect in
            fill.setFill()
            rect.fill()
            return image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        guard let tiff = output.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(mode).png"))
    }
}

private func agentPanelTests() {
    NativePlugins.enabled = false
    _ = NSApplication.shared
    let saved = [EditorWindowController.upperKey, EditorWindowController.lowerKey].map { ($0, UserDefaults.standard.object(forKey: $0)) }
    defer { saved.forEach { UserDefaults.standard.set($0.1, forKey: $0.0) } }
    suite("AI Agent: 画面") {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("hello world\n", folder.appendingPathComponent("a.txt"))
        try await_ { @MainActor in
            @MainActor func until(_ label: String, _ condition: () -> Bool) async {
                for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
                check(condition(), label)
            }
            @MainActor func press(_ panel: AgentPanel, _ title: String) { buttons(panel).last { $0.title == title }?.performClick(nil) }

            saved.forEach { UserDefaults.standard.removeObject(forKey: $0.0) }
            AgentSettings.set("claude", "provider")
            let editor = EditorWindowController(project: Project(name: "t", path: folder.path))
            editor.window?.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 760), display: false)
            editor.open(folder.appendingPathComponent("a.txt"))
            let addon = AgentAddon(editor: editor)
            check(addon.button.superview === editor.upperColumn, "大タブの上のグループに付く")
            check(addon.feed == nil, "開くまで作らない")
            addon.toggle()
            let panel = addon.panel!
            check(addon.feed?.isHidden, false)
            check(addon.feed?.superview === editor.leftPane, "左側に開く")
            check(buttons(panel).contains { $0.title == "設定を開く" }, "未設定なら設定へ案内")
            panel.input.string = "x"
            panel.textDidChange(Notification(name: NSText.didChangeNotification))
            check(!panel.sendButton.isEnabled, "未設定なら送れない")
            snapshot(editor, "setup")

            AgentSettings.set("local", "model.ollama")
            AgentSettings.set("ollama", "provider")
            check(panel.sendButton.isEnabled)
            panel.input.string = " \n"
            panel.textDidChange(Notification(name: NSText.didChangeNotification))
            check(!panel.sendButton.isEnabled, "空欄は送れない")

            let long = "line\n" + String(repeating: "x", count: 10)
            let urlSession = FakeAPI.session([
                FakeAPI.reply([["type": "text", "text": "調べて直します。"], FakeAPI.call("1", "edit_file", ["path": "a.txt", "old_string": "world", "new_string": "there"]),
                               FakeAPI.call("2", "create_file", ["path": "docs/とても長い名前のファイルです-long-file-name.md", "content": long]),
                               FakeAPI.call("3", "run_command", ["command": "echo made > made.txt", "reason": "テストを動かして確かめます。"])]),
                FakeAPI.say("## 終わりました\n- `a.txt` を直しました\n- **確認** も済みです"),
                .init(chunks: [FakeAPI.sse(Array(FakeAPI.events([["type": "text", "text": "長い応答"]], stop: "end_turn").prefix(3)))], hangs: true)])
            AgentPanel.makeClient = { AgentClient(connection: $0, key: $1, session: urlSession, sleep: { _ in }) }
            AgentPanel.discover = { kind, _, _, _ in
                AgentModelDetails(capabilities: AgentCapabilities(toolUse: true), limits: AgentLimits(contextWindow: 32_000, maxOutput: 4096), modelMaximum: nil)
            }
            check(panel.permissionButton.title, "権限: 読み取り")
            panel.apply(.command)
            check(panel.permissionButton.title, "権限: コマンド実行")

            let keyInput = AgentInput(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
            var sent = 0
            keyInput.onSend = { sent += 1 }
            func press(_ flags: NSEvent.ModifierFlags) {
                keyInput.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                                        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
            }
            press(.shift)
            check(sent, 1, "⇧Return で送る")
            press([])
            check(sent, 1, "Return は改行")

            panel.input.string = ""
            panel.input.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: 0, length: 0))
            panel.submit()
            check(!panel.busy && FakeAPI.requests.isEmpty, "変換中は送らない")
            panel.input.unmarkText()
            panel.input.string = "あいさつを直して"
            panel.textDidChange(Notification(name: NSText.didChangeNotification))
            panel.submit()
            check(panel.input.string.isEmpty || panel.busy)
            await until("編集案のカード") { buttons(panel).contains { $0.title == "反映して続ける" } }
            check(panel.sendButton.toolTip, "停止", "応答中は停止になる")
            check(buttons(panel).filter { $0.title == "差分" }.map(\.state), [.on, .on], "差分は最初から開いている")
            try await Task.sleep(nanoseconds: 100_000_000)
            snapshot(editor, "edits")
            check(contents(folder.appendingPathComponent("a.txt")), "hello world\n")
            press(panel, "反映して続ける")
            await until("コマンドのカード") { buttons(panel).contains { $0.title == "このコマンドを実行" } }
            check(contents(folder.appendingPathComponent("a.txt")), "hello there\n")
            check(editor.textView.string, "hello there\n", "開いているファイルも変わる")
            snapshot(editor, "command")
            addon.toggle()
            check(addon.feed?.isHidden, true)
            check(panel.busy, "閉じても承認待ちのまま")
            addon.toggle()
            press(panel, "このコマンドを実行")
            await until("終わる") { !panel.busy }
            snapshot(editor, "done")
            check(panel.sendButton.toolTip != "停止")
            check(contents(folder.appendingPathComponent("made.txt")), "made\n")
            press(panel, "元に戻す")
            check(contents(folder.appendingPathComponent("made.txt")), nil, "コマンドの変更を戻す")

            panel.input.string = "次"
            panel.submit()
            await until("応答中") { panel.session?.status == "応答中" }
            panel.sendButton.performClick(nil)
            await until("停止") { !panel.busy }
            let file = panel.session!.store.file!
            panel.newConversation()
            check(panel.session == nil)
            check(panel.permissionButton.title, "権限: 読み取り", "新しい会話は読み取りから")
            panel.open(file)
            check(panel.session?.permission, .read)
            check(buttons(panel).contains { $0.title == "再試行" }, "途中の会話を続けられる")
            snapshot(editor, "reopened")

            let sends = AgentCards.send([AgentSendItem(source: .file, name: "Sources/とても長いフォルダ/long-file-name-example.swift", lines: "1–200", bytes: 5300, redactions: 2),
                                         AgentSendItem(source: .file, name: "a.txt", lines: "1–1", bytes: 12, redactions: 0)], destination: "Claude API · claude-opus-5-6") { _ in }
            panel.newConversation()
            (panel.cards.first?.superview as? AgentColumn)?.add(sends)
            snapshot(editor, "send")
            if let folder = ProcessInfo.processInfo.environment["AGENT_SNAPSHOTS"] {
                for kind in ["claude", "lmstudio"] {
                    AgentSettings.set(kind, "provider")
                    let view = PluginSettingsHost(AgentSettingsView())
                    view.layoutSubtreeIfNeeded()
                    view.frame.size = view.fittingSize
                    view.layoutSubtreeIfNeeded()
                    print("settings", kind, view.frame.size)
                    if let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: image)
                        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("settings-\(kind).png"))
                    }
                }
            }
            addon.detach()
            check(addon.button.superview == nil && addon.feed == nil, "外すとボタンとフィードも消える")
            check(editor.leftPane.isHidden, "左側も閉じる")
            editor.window?.close()
            AgentPanel.makeClient = nil
        }
    }
}

private final class PluginSettingsHost: NSView {
    init(_ content: NSView) {
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: 600))
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo: topAnchor, constant: 20), content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
                                     content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24), content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20)])
    }

    required init?(coder: NSCoder) { fatalError() }
}
