import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

enum AgentEntry {
    case user(String)
    case assistant(String)
    case tool(String, failed: Bool)
    case info(String)
    case error(String, canRetry: Bool)
    case interrupted(String)
    case applied([AgentEdit])
    case commandChanges([AgentCommandChange])
}

struct AgentSendDecision {
    var allowed: Set<String>
    var unredacted: Set<String> = []
    var always = false
}

enum AgentEditDecision { case finish(Set<String>), abort }

struct AgentSendRecord {
    let date: Date
    let destination: String
    let name: String
    let lines: String
    let bytes: Int
    let redactions: Int
}

@MainActor
protocol AgentInterface: AnyObject {
    func agentShow(_ entry: AgentEntry)
    func agentStream(_ text: String)
    func agentChanged()
    func agentConfirmSend(_ items: [AgentSendItem]) async -> AgentSendDecision
    func agentConfirmEdits(_ edits: [AgentEdit], beforeCommand command: String?) async -> AgentEditDecision
    func agentConfirmCommand(_ command: String, reason: String) async -> Bool
    func agentConfirmContinue() async -> Bool
}

@MainActor
protocol AgentHost: AnyObject {
    var agentProject: URL { get }
    var agentOpenFile: URL? { get }
    func agentSaveAll() -> String?
    func agentReload(_ paths: [URL])
}

@MainActor
final class AgentSession {
    private(set) var messages: [[String: Any]] = []
    private(set) var running = false
    private(set) var status = ""
    private(set) var usage = AgentUsage()
    private(set) var sendLog: [AgentSendRecord] = []
    private(set) var canResume = false
    let store: AgentStore
    let root: AgentRoot
    let connection: AgentConnection
    private(set) var permission = AgentPermission.read
    private let client: AgentClient
    private let edits: AgentEdits
    private let runner: AgentToolRunner
    private var system: String
    private var tools: [[String: Any]]
    private var attaches: Bool
    private weak var interface: AgentInterface?
    private weak var host: AgentHost?
    private var notes: [String] = []
    private var started: Set<String> = []
    private var approved: Set<String> = []
    private var approvesAll = false
    private var lastUsage: AgentUsage?
    private var counted = 0
    private var task: Task<Void, Never>?
    private var command: AgentCommand?
    static let maxRounds = 50
    var commandTimeout = AgentCommand.timeout

    init(host: AgentHost, interface: AgentInterface, connection: AgentConnection, key: String?, savesHistory: Bool,
         patterns: @escaping () -> [String], makeClient: ((AgentConnection, String?) -> AgentClient)? = nil) throws {
        self.host = host
        self.interface = interface
        self.connection = connection
        root = try AgentRoot(host.agentProject)
        system = AgentToolbox.system(tools: connection.capabilities.toolUse)
        tools = connection.capabilities.toolUse ? AgentToolbox.definitions : []
        attaches = !connection.capabilities.toolUse
        edits = AgentEdits(root: root)
        runner = AgentToolRunner(root: root, edits: edits, patterns: patterns, contextWindow: connection.limits.contextWindow)
        client = makeClient?(connection, key) ?? AgentClient(connection: connection, key: key)
        let definitions = String(decoding: try JSONSerialization.data(withJSONObject: tools, options: [.sortedKeys]), as: UTF8.self)
        store = try AgentStore(header: AgentHeader(id: UUID().uuidString, created: Date(), project: root.path, connection: connection,
                                                   permission: "\(AgentPermission.read)", system: system, tools: definitions), saves: savesHistory)
    }

    init(host: AgentHost, interface: AgentInterface, saved: AgentStore.Saved, key: String?, patterns: @escaping () -> [String],
         makeClient: ((AgentConnection, String?) -> AgentClient)? = nil) throws {
        self.host = host
        self.interface = interface
        store = saved.store
        connection = saved.store.header.connection
        root = try AgentRoot(host.agentProject)
        guard root.path == saved.store.header.project else { throw AgentError(kind: .storage, message: "別のプロジェクトの会話です。") }
        guard AgentConnection.validate(connection.baseURL.absoluteString, kind: connection.kind) != nil else {
            throw AgentError(kind: .storage, message: "会話の接続先が正しくありません。")
        }
        system = connection.capabilities.toolUse ? saved.store.header.system : AgentToolbox.system(tools: false)
        tools = (try JSONSerialization.jsonObject(with: Data(saved.store.header.tools.utf8))) as? [[String: Any]] ?? []
        attaches = !connection.capabilities.toolUse
        edits = AgentEdits(root: root)
        runner = AgentToolRunner(root: root, edits: edits, patterns: patterns, contextWindow: connection.limits.contextWindow)
        client = makeClient?(connection, key) ?? AgentClient(connection: connection, key: key)
        messages = saved.messages
        started = saved.started
        notes = saved.notes
        usage = saved.usage
        approved = saved.approved
        approvesAll = saved.approvesAll
        canResume = messages.last?["role"] as? String == "user"
        if !saved.discardedDrafts.isEmpty { try addNote("Pending edits discarded because the app quit, not applied: " + saved.discardedDrafts.joined(separator: ", ")) }
        for event in saved.events where event["type"] as? String == "send" {
            sendLog.append(AgentSendRecord(date: Self.date(event), destination: event["destination"] as? String ?? "", name: event["name"] as? String ?? "",
                                           lines: event["lines"] as? String ?? "", bytes: event["bytes"] as? Int ?? 0, redactions: event["redactions"] as? Int ?? 0))
        }
    }

    private static func date(_ event: [String: Any]) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (event["at"] as? String).flatMap(formatter.date) ?? .distantPast
    }

    func setPermission(_ value: AgentPermission) {
        guard value != permission else { return }
        permission = value
        try? store.append("permission", ["value": "\(value)"])
        interface?.agentChanged()
    }

    func send(_ text: String, context: (name: String, text: String)? = nil) {
        guard !running else { return }
        running = true
        task = Task { await self.begin(text, context) }
    }

    func resume() {
        guard !running, canResume else { return }
        running = true
        task = Task { await self.work() }
    }

    func stop() {
        command?.cancel()
        task?.cancel()
    }

    func waitUntilIdle() async { await task?.value }

    private func setStatus(_ text: String) {
        status = text
        interface?.agentChanged()
    }

    private func addNote(_ text: String) throws {
        notes.append(text)
        try store.append("note", ["text": text])
    }

    private func appendMessage(_ role: String, _ content: [[String: Any]]) throws {
        try store.append("message", ["role": role, "content": content])
        messages.append(["role": role, "content": content])
    }

    private func log(_ item: AgentSendItem) throws {
        let record = AgentSendRecord(date: Date(), destination: "\(connection.kind.title) · \(connection.model)", name: item.name, lines: item.lines,
                                     bytes: item.bytes, redactions: item.redactions)
        try store.append("send", ["destination": record.destination, "name": record.name, "lines": record.lines, "bytes": record.bytes, "redactions": record.redactions])
        sendLog.append(record)
    }

    private var hasOpenCalls: Bool {
        guard let last = messages.last, last["role"] as? String == "assistant" else { return false }
        return (last["content"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "tool_use" }
    }

    private func begin(_ text: String, _ context: (name: String, text: String)?) async {
        do {
            guard !hasOpenCalls else { throw AgentError(kind: .storage, message: "途中の操作の結果を保存できなかったため、この会話は続けられません。新しい会話を始めてください。") }
            let prompt = AgentSecrets.redact(text)
            interface?.agentShow(.user(prompt.text))
            try store.append("prompt", ["text": prompt.text])
            var hidden = prompt.count
            var content: [[String: Any]] = notes.map { ["type": "text", "text": "[FlareStackIDE] " + $0] }
            if let context {
                let selection = AgentSecrets.redact(context.text)
                hidden += selection.count
                content.append(["type": "text", "text": "Selected in \(context.name):\n```\n\(selection.text)\n```"])
                try log(AgentSendItem(source: .file, name: context.name, lines: L("選択範囲"), bytes: selection.text.utf8.count, redactions: selection.count))
            }
            content.append(["type": "text", "text": prompt.text])
            try log(AgentSendItem(source: .command, name: L("メッセージ"), lines: "", bytes: prompt.text.utf8.count, redactions: prompt.count))
            if hidden > 0 { interface?.agentShow(.info("秘密情報らしい値を \(hidden) か所伏せて送ります。")) }
            try appendMessage("user", content)
            notes = []
        } catch {
            fail(error)
            running = false
            setStatus("")
            return
        }
        await work()
    }

    private func fail(_ error: Error) {
        let failure = error as? AgentError
        if failure?.kind == .cancelled { interface?.agentShow(.info("停止しました。")) } else {
            interface?.agentShow(.error(error.localizedDescription, canRetry: canResume && failure?.kind != .contextFull))
        }
        try? store.append(failure?.kind == .cancelled ? "stopped" : "error", ["message": error.localizedDescription])
    }

    private func work() async {
        canResume = false
        do { try await loop() } catch {
            canResume = messages.last?["role"] as? String == "user"
            fail(error)
        }
        await settle()
        running = false
        setStatus("")
    }

    private func settle() async {
        guard !edits.isEmpty else { return }
        setStatus("編集案の承認待ち")
        let decision = await interface?.agentConfirmEdits(edits.drafts, beforeCommand: nil) ?? .abort
        var accepted: Set<String> = []
        if case .finish(let paths) = decision { accepted = paths }
        do { try addNote(try finishEdits(accepted).note) } catch { interface?.agentShow(.error(error.localizedDescription, canRetry: false)) }
    }

    private func finishEdits(_ accepted: Set<String>) throws -> AgentEdits.Outcome {
        if !accepted.isEmpty, let error = host?.agentSaveAll() {
            let drafts = edits.drafts
            edits.discard()
            try store.append("edits", ["failed": drafts.map(\.relative)])
            interface?.agentShow(.error("開いているファイルを保存できないため、反映しませんでした。\n\(error)", canRetry: false))
            return AgentEdits.Outcome(failed: drafts.map { ($0, error) })
        }
        let outcome = edits.finish(accepting: accepted)
        for edit in outcome.applied { record(edit.relative, edit.proposedContent, previous: edit.original) }
        host?.agentReload(outcome.applied.map { hostURL($0.relative) })
        if !outcome.applied.isEmpty { interface?.agentShow(.applied(outcome.applied)) }
        if !outcome.rejected.isEmpty { interface?.agentShow(.info("\(outcome.rejected.count) ファイルの編集案を却下しました。")) }
        for item in outcome.failed { interface?.agentShow(.error("\(item.edit.relative): \(item.message)", canRetry: false)) }
        try store.append("edits", ["applied": outcome.applied.map(\.relative), "rejected": outcome.rejected.map(\.relative),
                                   "failed": outcome.failed.map(\.edit.relative)])
        return outcome
    }

    private func hostURL(_ relative: String) -> URL { (host?.agentProject ?? root.url).appendingPathComponent(relative) }

    private func record(_ relative: String, _ data: Data, previous: Data?) {
        LocalHistory.record(hostURL(relative), data: data, merge: false, previous: previous)
    }

    func undo(_ applied: [AgentEdit]) -> [String] {
        undo(applied.map { edit in (edit.relative, edit.original, { try self.root.revert(edit) }) })
    }

    func undo(_ changes: [AgentCommandChange]) -> [String] {
        undo(changes.filter(\.undoable).map { change in (change.relative, change.before, { try change.undo(self.root) }) })
    }

    private func undo(_ items: [(path: String, original: Data?, perform: () throws -> Void)]) -> [String] {
        if let error = host?.agentSaveAll() { return [error] }
        var done: [String] = [], failures: [String] = []
        for item in items {
            do {
                try item.perform()
                done.append(item.path)
                if let original = item.original { record(item.path, original, previous: nil) }
            } catch { failures.append("\(item.path): \(error.localizedDescription)") }
        }
        host?.agentReload(done.map(hostURL))
        if !done.isEmpty {
            try? store.append("undo", ["paths": done])
            try? addNote("Undone by the user: " + done.joined(separator: ", "))
        }
        return failures
    }

    nonisolated private static func tokens(_ value: Any) -> Int {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) else { return 0 }
        var ascii = 0, wide = 0
        for scalar in String(decoding: data, as: UTF8.self).unicodeScalars { if scalar.isASCII { ascii += 1 } else { wide += 1 } }
        return ascii / 3 + wide * 3 / 2 + 1
    }

    private func attachProject() async throws -> [[String: Any]] {
        guard attaches, let last = messages.last, last["role"] as? String == "user",
              let content = last["content"] as? [[String: Any]], let prompt = content.last?["text"] as? String else { return messages }
        let limit = connection.limits.contextWindow - connection.limits.maxOutput
        let budget = limit - Self.tokens([system, tools, messages] as [Any]) - 200
        guard budget >= 300 else {
            interface?.agentShow(.info("文脈の空きが少ないため、ファイルを付けずに送ります。新しい会話を始めると、また読めます。"))
            return messages
        }
        setStatus("ファイルを調べています")
        let earlier = messages.dropLast().last { $0["role"] as? String == "user" }?["content"] as? [[String: Any]]
        let previous = earlier?.last?["text"] as? String, open = openPath, runner = self.runner
        var found = await Task.detached(priority: .userInitiated) {
            runner.gather(prompt, previous: previous, open: open, budget: budget) { Self.tokens($0) }
        }.value
        try Task.checkCancellation()
        try await review(&found)
        try Task.checkCancellation()
        func outgoing() -> [[String: Any]] {
            var blocks: [[String: Any]] = found.map { source in
                let title = source.call.name == "list_files" ? "Project files" : "File: \(source.call.input["path"] as? String ?? "")"
                return ["type": "text", "text": "\(title)\n```\n\(source.output.chunks.map(\.text).joined(separator: "\n"))\n```"]
            }
            blocks += content.dropLast()
            let japanese = prompt.range(of: "[\\p{Hiragana}\\p{Katakana}]", options: .regularExpression) != nil
            blocks.append(["type": "text", "text": "Request:\n" + prompt + (japanese ? "\n\n" + #"必ず日本語だけで答えてください。(Answer only in Japanese.)"# : "")])
            return messages.dropLast() + [["role": "user", "content": blocks]]
        }
        while !found.isEmpty, Self.tokens([system, tools, outgoing()] as [Any]) > limit { found.removeLast() }
        guard !found.isEmpty else { return outgoing() }
        for item in found.flatMap({ $0.output.chunks }).compactMap(\.item) { try log(item) }
        let shown = found.map { (Self.describe($0.call), $0.output.isError || ($0.call.name == "read_file" && $0.output.chunks.allSatisfy { $0.item == nil })) }
        try store.append("attached", ["items": shown.filter { !$0.1 }.map(\.0)])
        for (text, failed) in shown { interface?.agentShow(.tool(text, failed: failed)) }
        return outgoing()
    }

    private func switchToAttaching(after error: Error) -> Bool {
        guard !attaches, connection.kind.isLocal, let error = error as? AgentError, case .http(let status) = error.kind, status == 400,
              error.message.lowercased().contains("does not support tools"),
              !messages.contains(where: { ($0["content"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "tool_use" } }) else { return false }
        attaches = true
        system = AgentToolbox.system(tools: false)
        tools = []
        lastUsage = nil
        interface?.agentShow(.info(AgentToolbox.withoutTools))
        return true
    }

    private var openPath: String? {
        guard let host, let path = host.agentOpenFile?.standardizedFileURL.path else { return nil }
        let base = host.agentProject.standardizedFileURL.path + "/"
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }

    private func checkContext(_ messages: [[String: Any]]) throws {
        let estimate: Int
        if let lastUsage, counted <= messages.count {
            estimate = lastUsage.context + Self.tokens(Array(messages[counted...]))
        } else {
            estimate = Self.tokens([system, tools, messages] as [Any])
        }
        guard estimate + connection.limits.maxOutput <= connection.limits.contextWindow else {
            throw AgentError(kind: .contextFull, message: "文脈の上限に達するため、送りませんでした（入力の見積もり \(estimate) ＋ 出力の上限 \(connection.limits.maxOutput) ＞ \(connection.limits.contextWindow)）。新しい会話を始めるか、設定で上限を見直してください。")
        }
    }

    private func loop() async throws {
        var round = 0
        while true {
            if round > 0, round % Self.maxRounds == 0 {
                setStatus("続行の確認待ち")
                guard await interface?.agentConfirmContinue() == true else { throw AgentError(kind: .cancelled, message: "停止しました。") }
            }
            round += 1
            if let error = host?.agentSaveAll() { throw AgentError(kind: .setup, message: "開いているファイルを保存できません。\n\(error)") }
            try Task.checkCancellation()
            let outgoing = try await attachProject()
            try checkContext(outgoing)
            setStatus("考え中")
            var partial = ""
            let reply: AgentReply
            do {
                reply = try await client.send(system: system, tools: tools, messages: outgoing, onText: { [weak self] text in
                    self?.received(text) { partial += $0 }
                }, onRetry: { [weak self] attempt, reason in self?.retrying(attempt, reason) })
            } catch {
                interface?.agentStream("")
                if switchToAttaching(after: error) { continue }
                if !partial.isEmpty { interface?.agentShow(.interrupted(partial)) }
                throw error
            }
            interface?.agentStream("")
            usage = usage + reply.usage
            try store.append("usage", ["input": reply.usage.input, "output": reply.usage.output, "cache_read": reply.usage.cacheRead,
                                       "cache_write": reply.usage.cacheWrite, "model": reply.model, "stop_reason": reply.stopReason ?? ""])
            if connection.kind == .claude, !reply.model.isEmpty, !reply.model.hasPrefix(connection.model) {
                interface?.agentShow(.info("\(connection.model) の代わりに \(reply.model) が応答しました。"))
            }
            let calls = reply.calls
            if reply.stopReason == "tool_use", !calls.isEmpty {
                guard Set(calls.map(\.id)).count == calls.count else { throw AgentError.badResponse }
                if !reply.text.isEmpty { interface?.agentShow(.assistant(reply.text)) }
                try appendMessage("assistant", reply.replayable)
                lastUsage = reply.usage
                counted = messages.count
                let results = try await execute(calls)
                try appendMessage("user", results)
                try Task.checkCancellation()
                continue
            }
            let known = ["end_turn", "stop_sequence", "max_tokens"].contains(reply.stopReason ?? "")
            if known, calls.isEmpty, !reply.text.isEmpty {
                interface?.agentShow(.assistant(reply.text))
                try appendMessage("assistant", reply.replayable)
                if !attaches {
                    lastUsage = reply.usage
                    counted = messages.count
                }
                if reply.stopReason == "max_tokens" { interface?.agentShow(.info("出力の上限に達したため、途中で終わっています。")) }
                return
            }
            if !reply.text.isEmpty { interface?.agentShow(.interrupted(reply.text)) }
            switch reply.stopReason {
            case "refusal": throw AgentError(kind: .interrupted, message: "安全のための確認により、AI が応答を止めました。")
            case "max_tokens": throw AgentError(kind: .interrupted, message: "出力の上限に達したため、途中の操作は実行していません。設定で出力の上限を上げてください。")
            case "model_context_window_exceeded": throw AgentError(kind: .contextFull, message: "文脈の上限に達しました。新しい会話を始めてください。")
            case "end_turn" where calls.isEmpty: throw AgentError(kind: .interrupted, message: "AI の応答が空でした。")
            default: throw AgentError(kind: .interrupted, message: "応答を最後まで受け取れなかったため、操作は実行していません（\(reply.stopReason ?? "—")）。")
            }
        }
    }

    private func received(_ text: String, _ add: (String) -> Void) {
        add(text)
        if status != "応答中" { setStatus("応答中") }
        interface?.agentStream(text)
    }

    private func retrying(_ attempt: Int, _ reason: String) {
        try? store.append("retry", ["attempt": attempt, "reason": reason])
        setStatus("再試行を待っています（\(attempt)/\(AgentClient.maxRetries)）")
    }

    private static func result(_ id: String, _ text: String, error: Bool) -> [String: Any] {
        var block: [String: Any] = ["type": "tool_result", "tool_use_id": id, "content": text]
        if error { block["is_error"] = true }
        return block
    }

    private func execute(_ calls: [AgentToolCall]) async throws -> [[String: Any]] {
        var outputs: [(call: AgentToolCall, output: AgentToolOutput)] = []
        for call in calls {
            if Task.isCancelled {
                outputs.append((call, .error("The user stopped this turn. Not run.")))
                continue
            }
            guard !started.contains(call.id) else {
                outputs.append((call, .error("This call already ran and was not run again.")))
                continue
            }
            try store.append("tool_start", ["id": call.id, "name": call.name])
            started.insert(call.id)
            let needed = AgentToolbox.permission(for: call.name), refused = (needed?.rawValue ?? 0) > permission.rawValue
            let output = await perform(call)
            outputs.append((call, output))
            interface?.agentShow(.tool(Self.describe(call), failed: output.isError))
            if refused, let needed {
                interface?.agentShow(.info("「\(L(needed.title))」の権限が必要です。入力欄の左下のボタンで変えられます。"))
            } else if output.isError, let reason = output.chunks.first?.text.components(separatedBy: .newlines).first, !reason.isEmpty {
                interface?.agentShow(.info(String(reason.prefix(200))))
            }
        }
        try await review(&outputs)
        return try outputs.map { call, output in
            let text = output.chunks.map(\.text).joined(separator: "\n")
            let block = Self.result(call.id, text.isEmpty ? "(empty)" : text, error: output.isError)
            for item in output.chunks.compactMap(\.item) { try log(item) }
            try store.append("tool_end", ["id": call.id, "result": block])
            return block
        }
    }

    private func review(_ outputs: inout [(call: AgentToolCall, output: AgentToolOutput)]) async throws {
        var waiting: [String: AgentSendItem] = [:]
        var order: [String] = []
        for item in outputs.flatMap({ $0.output.chunks }).compactMap(\.item) where item.source == .file {
            let needs = (AgentSettings.confirmsSend(connection.kind) && !approvesAll && !approved.contains(item.name))
                || ((item.redactions > 0 || item.ignored) && !approved.contains(item.name))
            guard needs else { continue }
            if let old = waiting[item.name] {
                waiting[item.name] = AgentSendItem(source: .file, name: item.name, lines: old.lines + ", " + item.lines, bytes: old.bytes + item.bytes,
                                                   redactions: old.redactions + item.redactions, ignored: old.ignored || item.ignored)
            } else {
                waiting[item.name] = item
                order.append(item.name)
            }
        }
        guard !waiting.isEmpty else { return }
        var decision = AgentSendDecision(allowed: [])
        if !Task.isCancelled {
            setStatus("送信の確認待ち")
            decision = await interface?.agentConfirmSend(order.compactMap { waiting[$0] }) ?? decision
        }
        if Task.isCancelled { decision = AgentSendDecision(allowed: []) }
        approved.formUnion(decision.allowed)
        approvesAll = approvesAll || decision.always
        runner.unredacted.formUnion(decision.unredacted.intersection(decision.allowed))
        try store.append("send_decision", ["allowed": decision.allowed.sorted(), "refused": order.filter { !decision.allowed.contains($0) },
                                           "unredacted": decision.unredacted.sorted(), "all": decision.always])
        for i in outputs.indices {
            for j in outputs[i].output.chunks.indices {
                guard let item = outputs[i].output.chunks[j].item, waiting[item.name] != nil else { continue }
                if !decision.allowed.contains(item.name) {
                    outputs[i].output.chunks[j] = AgentChunk(text: "\(item.name): the user did not allow sending this file.")
                } else if decision.unredacted.contains(item.name), let raw = outputs[i].output.chunks[j].raw {
                    outputs[i].output.chunks[j] = AgentChunk(item: AgentSendItem(source: .file, name: item.name, lines: item.lines, bytes: raw.utf8.count, redactions: 0), text: raw)
                }
            }
        }
    }

    static func describe(_ call: AgentToolCall) -> String {
        let path = call.input["path"] as? String ?? ""
        switch call.name {
        case "list_files": return "一覧: \(path.isEmpty ? "/" : path)"
        case "search": return "検索: \(call.input["query"] as? String ?? "")"
        case "read_file": return "読み取り: \(path)"
        case "edit_file": return "編集案: \(path)"
        case "create_file": return "新規の案: \(path)"
        case "run_command": return "コマンド: \(call.input["command"] as? String ?? "")"
        default: return call.name
        }
    }

    private func perform(_ call: AgentToolCall) async -> AgentToolOutput {
        guard let needed = AgentToolbox.permission(for: call.name) else { return .error("Unknown tool: \(call.name)") }
        if let problem = AgentToolbox.invalid(call) { return .error(problem) }
        guard permission.rawValue >= needed.rawValue else {
            return .error("Refused: the current permission is \"\(permission)\" and this tool needs \"\(needed)\". The user can change it with the permission button.")
        }
        if call.name == "run_command" { return await runCommand(call.input["command"] as? String ?? "", reason: call.input["reason"] as? String ?? "") }
        setStatus("ファイルを調べています")
        let runner = self.runner
        let output = await Task.detached(priority: .userInitiated) { runner.run(call) }.value
        if needed == .write, !output.isError, let path = call.input["path"] as? String, let relative = try? root.resolve(path) {
            do { try store.append("draft", ["path": relative]) } catch {
                interface?.agentShow(.error(error.localizedDescription, canRetry: false))
            }
        }
        return output
    }

    private func runCommand(_ text: String, reason: String) async -> AgentToolOutput {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !text.contains("\0") else { return .error("Empty command.") }
        var prefix = ""
        do {
            if !edits.isEmpty {
                setStatus("編集案の承認待ち")
                guard case .finish(let accepted)? = await interface?.agentConfirmEdits(edits.drafts, beforeCommand: text) else {
                    return .error("Not run: the user has not decided on the pending edits, which are still pending.")
                }
                let outcome = try finishEdits(accepted)
                prefix = outcome.note + "\n"
                guard outcome.failed.isEmpty else { return .error("Not run, because some edits could not be applied.\n" + outcome.note) }
            }
            setStatus("コマンドの承認待ち")
            let accepted = await interface?.agentConfirmCommand(text, reason: reason) ?? false
            try store.append("command", ["command": AgentSecrets.redact(text).text, "approved": accepted])
            guard accepted, !Task.isCancelled else { return .error(prefix + "Not run: the user declined this command.") }
            guard permission == .command else { return .error(prefix + "Not run: the user lowered the permission.") }
            guard edits.isEmpty else { return .error(prefix + "Not run: there are pending edits.") }
            if let error = host?.agentSaveAll() { return .error(prefix + "Not run: open files could not be saved. \(error)") }
            setStatus("コマンドを実行中")
            let command = AgentCommand()
            self.command = command
            defer { self.command = nil }
            let root = self.root, timeout = commandTimeout
            let (result, changes) = try await Task.detached(priority: .userInitiated) { () throws -> (AgentCommand.Result, [AgentCommandChange]) in
                let before = AgentSnapshot.take(root)
                let result = try command.run(text, root: root, environment: AgentCommand.environment(path: LoginShell.path), timeout: timeout)
                return (result, AgentCommandChange.between(before, AgentSnapshot.take(root, previous: before)))
            }.value
            for change in changes { if let after = change.after { record(change.relative, after, previous: change.before) } }
            if !changes.isEmpty {
                host?.agentReload(changes.map { hostURL($0.relative) })
                interface?.agentShow(.commandChanges(changes))
                try store.append("command_changes", ["paths": changes.map { "\($0.kind.rawValue): \($0.relative)" }])
            }
            let output = AgentSecrets.redact(result.output)
            var body = prefix
            if result.timedOut { body += "Stopped: the time limit was reached.\n" }
            if result.stopped { body += "Stopped by the user.\n" }
            body += "Exit code: \(result.status)\n" + output.text
            if !changes.isEmpty {
                body += "\nFiles changed while it ran:\n" + changes.prefix(100).map { "\($0.kind == .created ? "A" : $0.kind == .deleted ? "D" : "M") \($0.relative)" }.joined(separator: "\n")
                if changes.count > 100 { body += "\n(\(changes.count - 100) more)" }
            }
            let item = AgentSendItem(source: .command, name: "$ " + AgentSecrets.redact(String(text.prefix(200))).text, lines: "", bytes: body.utf8.count, redactions: output.count)
            return AgentToolOutput(chunks: [AgentChunk(item: item, text: body)], isError: result.status != 0)
        } catch { return .error(prefix + error.localizedDescription) }
    }
}
