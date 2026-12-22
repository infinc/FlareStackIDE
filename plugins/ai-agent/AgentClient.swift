import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class AgentNoRedirect: NSObject, URLSessionTaskDelegate {
    static let shared = AgentNoRedirect()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct AgentError: LocalizedError, Equatable {
    enum Kind: Equatable { case network, http(Int), badResponse, interrupted, contextFull, setup, storage, cancelled }
    let kind: Kind
    let message: String
    var retryable = false
    var retryAfter: Double?
    var errorDescription: String? { message }

    static let badResponse = AgentError(kind: .badResponse, message: "応答を読み取れませんでした。")

    static func network(_ error: URLError) -> AgentError {
        switch error.code {
        case .cancelled: return AgentError(kind: .cancelled, message: "停止しました。")
        case .appTransportSecurityRequiresSecureConnection:
            return AgentError(kind: .network, message: "この版の本体ではローカルの AI に接続できません。\(appName) を最新版に更新してください。")
        case .cannotConnectToHost, .cannotFindHost:
            return AgentError(kind: .network, message: "接続先が見つかりません。接続先のソフトが起動しているか確認してください。", retryable: true)
        default:
            return AgentError(kind: .network, message: "通信に失敗しました。\(error.localizedDescription)", retryable: true)
        }
    }

    static func http(_ status: Int, _ data: Data, retryAfter: Double? = nil) -> AgentError {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = ((json?["error"] as? [String: Any])?["message"] as? String) ?? (json?["error"] as? String) ?? ""
        let head: String
        switch status {
        case 401, 403: head = "認証に失敗しました。API キーを確認してください。"
        case 404: head = "モデルか接続先が見つかりません。"
        case 429: head = "利用の上限に達しました。しばらく待ってから送ってください。"
        case 529: head = "接続先が混み合っています。"
        case 500...: head = "接続先でエラーが起きました。"
        default: head = "要求を受け付けてもらえませんでした。"
        }
        let safe = AgentSecrets.redact(String(detail.prefix(500))).text
        return AgentError(kind: .http(status), message: "\(head)（\(status)）" + (safe.isEmpty ? "" : "\n\(safe)"),
                          retryable: status == 429 || status >= 500, retryAfter: retryAfter)
    }
}

struct AgentSSE {
    private var line = Data()
    private var data: [String] = []

    mutating func feed(_ byte: UInt8) throws -> [String: Any]? {
        guard byte == 10 else {
            line.append(byte)
            return nil
        }
        if line.last == 13 { line.removeLast() }
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            guard !data.isEmpty else { return nil }
            let text = data.joined(separator: "\n")
            data = []
            guard text != "[DONE]" else { return nil }
            guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw AgentError.badResponse }
            return json
        }
        guard line.starts(with: Data("data:".utf8)) else { return nil }
        var value = line.dropFirst(5)
        if value.first == 32 { value = value.dropFirst() }
        data.append(String(decoding: value, as: UTF8.self))
        return nil
    }
}

struct AgentUsage: Codable, Equatable {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var context: Int { input + output + cacheRead + cacheWrite }

    mutating func merge(_ json: [String: Any]) {
        if let value = json["input_tokens"] as? Int { input = value }
        if let value = json["output_tokens"] as? Int { output = value }
        if let value = json["cache_read_input_tokens"] as? Int { cacheRead = value }
        if let value = json["cache_creation_input_tokens"] as? Int { cacheWrite = value }
    }

    static func + (a: AgentUsage, b: AgentUsage) -> AgentUsage {
        AgentUsage(input: a.input + b.input, output: a.output + b.output, cacheRead: a.cacheRead + b.cacheRead, cacheWrite: a.cacheWrite + b.cacheWrite)
    }
}

struct AgentToolCall {
    let id: String
    let name: String
    let input: [String: Any]
    let invalid: String?
}

struct AgentReply {
    var model = ""
    var content: [[String: Any]] = []
    var stopReason: String?
    var usage = AgentUsage()
    var invalid: [String: String] = [:]
    var complete = false
    private var partials: [Int: String] = [:]
    private var growing: [Int: [String: String]] = [:]

    var text: String { content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n\n") }

    var replayable: [[String: Any]] {
        guard let boundary = content.lastIndex(where: { $0["type"] as? String == "fallback" }) else { return content }
        let dropped: Set<String> = ["thinking", "redacted_thinking", "tool_use"]
        return content.enumerated().filter { $0.offset >= boundary || !dropped.contains($0.element["type"] as? String ?? "") }.map(\.element)
    }

    var calls: [AgentToolCall] {
        replayable.filter { $0["type"] as? String == "tool_use" }.compactMap { block in
            guard let id = block["id"] as? String, let name = block["name"] as? String else { return nil }
            return AgentToolCall(id: id, name: name, input: block["input"] as? [String: Any] ?? [:], invalid: invalid[id])
        }
    }

    mutating func apply(_ event: [String: Any]) throws -> String? {
        let index = event["index"] as? Int ?? -1
        switch event["type"] as? String {
        case "message_start":
            let message = event["message"] as? [String: Any] ?? [:]
            model = message["model"] as? String ?? ""
            if let usage = message["usage"] as? [String: Any] { self.usage.merge(usage) }
        case "content_block_start":
            guard index == content.count, let block = event["content_block"] as? [String: Any] else { throw AgentError.badResponse }
            content.append(block)
            if block["type"] as? String == "text" { return block["text"] as? String }
        case "content_block_delta":
            guard content.indices.contains(index), let delta = event["delta"] as? [String: Any] else { throw AgentError.badResponse }
            func add(_ key: String) -> String {
                let piece = delta[key] as? String ?? ""
                growing[index, default: [:]][key, default: ""] += piece
                return piece
            }
            switch delta["type"] as? String {
            case "text_delta": return add("text")
            case "thinking_delta": _ = add("thinking")
            case "signature_delta": _ = add("signature")
            case "input_json_delta": partials[index, default: ""] += delta["partial_json"] as? String ?? ""
            default: break
            }
        case "content_block_stop":
            guard content.indices.contains(index) else { throw AgentError.badResponse }
            for (key, text) in growing.removeValue(forKey: index) ?? [:] { content[index][key] = (content[index][key] as? String ?? "") + text }
            if let raw = partials.removeValue(forKey: index), !raw.isEmpty {
                if let input = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] {
                    content[index]["input"] = input
                } else {
                    content[index]["input"] = [String: Any]()
                    if let id = content[index]["id"] as? String { invalid[id] = raw }
                }
            }
        case "message_delta":
            if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
            if let usage = event["usage"] as? [String: Any] { self.usage.merge(usage) }
        case "message_stop": complete = true
        case "error":
            let detail = (event["error"] as? [String: Any])?["message"] as? String ?? ""
            throw AgentError(kind: .interrupted, message: "応答の途中でエラーが起きました。\n" + AgentSecrets.redact(String(detail.prefix(500))).text)
        default: break
        }
        return nil
    }
}

final class AgentClient {
    let connection: AgentConnection
    private let key: String?
    private let session: URLSession
    private let sleep: (Double) async throws -> Void
    private let random: () -> Double
    static let maxRetries = 2

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 300
        configuration.timeoutIntervalForResource = 3600
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    init(connection: AgentConnection, key: String?, session: URLSession = AgentClient.defaultSession,
         sleep: @escaping (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
         random: @escaping () -> Double = { Double.random(in: 0...1) }) {
        self.connection = connection
        self.key = key
        self.session = session
        self.sleep = sleep
        self.random = random
    }

    func body(system: String, tools: [[String: Any]], messages: [[String: Any]]) -> [String: Any] {
        let can = connection.capabilities
        var body: [String: Any] = ["model": connection.model, "max_tokens": connection.limits.maxOutput, "stream": can.streaming,
                                   "system": system, "messages": messages]
        if can.toolUse, !tools.isEmpty {
            body["tools"] = can.eagerToolInput ? tools.map { $0.merging(["eager_input_streaming": true]) { $1 } } : tools
        }
        if can.promptCaching { body["cache_control"] = ["type": "ephemeral"] }
        switch can.thinking {
        case .none: break
        case .adaptive: body["thinking"] = ["type": "adaptive", "display": "summarized"]
        case .budget: body["thinking"] = ["type": "enabled", "budget_tokens": max(1024, connection.limits.maxOutput / 2)] as [String: Any]
        }
        if can.effort { body["output_config"] = ["effort": "medium"] }
        if can.serverFallback { body["fallbacks"] = "default" }
        return body
    }

    static func delay(attempt: Int, retryAfter: Double?, random: Double) -> Double? {
        if let retryAfter, retryAfter > 60 { return nil }
        return max(retryAfter ?? 0, min(pow(2, Double(attempt)), 30) + random)
    }

    func send(system: String, tools: [[String: Any]], messages: [[String: Any]],
              onText: @escaping (String) async -> Void, onRetry: @escaping (Int, String) async -> Void) async throws -> AgentReply {
        var request = URLRequest(url: connection.endpoint("v1/messages"))
        request.httpMethod = "POST"
        connection.headers(key: key).forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body(system: system, tools: tools, messages: messages), options: [.sortedKeys])
        var attempt = 0
        while true {
            var started = false
            do {
                return try await stream(request, onText: onText) { started = true }
            } catch {
                let failure: AgentError
                if error is CancellationError || Task.isCancelled { throw AgentError(kind: .cancelled, message: "停止しました。") }
                if let error = error as? AgentError { failure = error } else if let error = error as? URLError { failure = .network(error) } else { throw error }
                if started {
                    throw failure.kind == .interrupted ? failure : AgentError(kind: .interrupted, message: "応答の途中で接続が切れました。\n\(failure.message)")
                }
                guard failure.retryable, attempt < Self.maxRetries,
                      let wait = Self.delay(attempt: attempt, retryAfter: failure.retryAfter, random: random()) else { throw failure }
                attempt += 1
                await onRetry(attempt, failure.message)
                do { try await sleep(wait) } catch { throw AgentError(kind: .cancelled, message: "停止しました。") }
            }
        }
    }

    private func stream(_ request: URLRequest, onText: (String) async -> Void, started: () -> Void) async throws -> AgentReply {
        let (bytes, response) = try await session.bytes(for: request, delegate: AgentNoRedirect.shared)
        guard let http = response as? HTTPURLResponse else { throw AgentError.badResponse }
        guard http.statusCode == 200 else {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count >= 65_536 { break }
            }
            throw AgentError.http(http.statusCode, data, retryAfter: http.value(forHTTPHeaderField: "retry-after").flatMap(Double.init))
        }
        started()
        return try await withTaskCancellationHandler {
            var parser = AgentSSE()
            var reply = AgentReply()
            for try await byte in bytes {
                guard let event = try parser.feed(byte) else { continue }
                if let text = try reply.apply(event), !text.isEmpty { await onText(text) }
                if reply.complete { return reply }
            }
            throw AgentError(kind: .interrupted, message: "応答が途中で終わりました。")
        } onCancel: { bytes.task.cancel() }
    }
}
