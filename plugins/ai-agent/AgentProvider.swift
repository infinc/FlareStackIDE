import Foundation
import Security
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

enum AgentThinking: String, Codable { case none, adaptive, budget }

struct AgentCapabilities: Codable, Equatable {
    var streaming = true
    var toolUse = false
    var thinking = AgentThinking.none
    var effort = false
    var promptCaching = false
    var serverFallback = false
    var eagerToolInput = false
}

struct AgentLimits: Codable, Equatable {
    var contextWindow: Int
    var maxOutput: Int
}

enum AgentProviderKind: String, Codable, CaseIterable {
    case claude, ollama, lmstudio

    var title: String {
        switch self {
        case .claude: return "Claude API"
        case .ollama: return "Ollama"
        case .lmstudio: return "LM Studio"
        }
    }

    var defaultURL: String {
        switch self {
        case .claude: return "https://api.anthropic.com"
        case .ollama: return "http://localhost:11434"
        case .lmstudio: return "http://localhost:1234"
        }
    }

    var apiVersion: String { self == .claude ? "2026-10-21" : "2023-06-01" }
    var isLocal: Bool { self != .claude }
    var needsKey: Bool { self == .claude }
    var usesKey: Bool { self != .ollama }
    var defaultModel: String { self == .claude ? "claude-opus-5-6" : "" }
    var suggestedModels: [String] { self == .claude ? ["claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"] : [] }
    var defaultLimits: AgentLimits {
        self == .claude ? AgentLimits(contextWindow: 200_000, maxOutput: 16_000) : AgentLimits(contextWindow: 8192, maxOutput: 4096)
    }

    func capabilities(model: String) -> AgentCapabilities {
        guard self == .claude else { return AgentCapabilities() }
        let fallback = ["claude-fable-5", "claude-opus-5", "claude-sonnet-5-5", "claude-sonnet-5-6"].contains { model.hasPrefix($0) }
        return AgentCapabilities(toolUse: true, promptCaching: true, serverFallback: fallback, eagerToolInput: true)
    }
}

struct AgentModelDetails: Equatable {
    var capabilities: AgentCapabilities
    var limits: AgentLimits
    var modelMaximum: Int?
}

struct AgentConnection: Codable, Equatable {
    var kind: AgentProviderKind
    var baseURL: URL
    var model: String
    var capabilities: AgentCapabilities
    var limits: AgentLimits

    static func validate(_ text: String, kind: AgentProviderKind) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed), let host = url.host?.lowercased(), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        if kind == .claude { return trimmed == kind.defaultURL ? url : nil }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) else { return nil }
        return url
    }

    func endpoint(_ path: String) -> URL { baseURL.appendingPathComponent(path) }

    func headers(key: String?) -> [String: String] {
        var headers = ["content-type": "application/json", "anthropic-version": kind.apiVersion]
        if kind.usesKey, let key, !key.isEmpty { headers["x-api-key"] = key }
        if capabilities.serverFallback { headers["anthropic-beta"] = "server-side-fallback-2026-07-01" }
        return headers
    }
}

enum AgentKeychain {
    static var memory: [String: String]?

    private static func query(_ kind: AgentProviderKind) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "\(appName).ai-agent.\(kind.rawValue)",
         kSecAttrAccount as String: "api-key"]
    }

    static func key(_ kind: AgentProviderKind) -> String? {
        if let memory { return memory[kind.rawValue] }
        var search = query(kind)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String, for kind: AgentProviderKind) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if memory != nil {
            memory?[kind.rawValue] = key.isEmpty ? nil : key
            return true
        }
        SecItemDelete(query(kind) as CFDictionary)
        guard !key.isEmpty else { return true }
        var item = query(kind)
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

enum AgentSettings {
    static var defaults = UserDefaults.standard
    static let changed = Notification.Name("ai-agent.settingsChanged")
    private static func name(_ key: String) -> String { "Plugin.ai-agent.\(key)" }

    private static func text(_ key: String) -> String? { defaults.string(forKey: name(key)).flatMap { $0.isEmpty ? nil : $0 } }
    static func set(_ value: Any?, _ key: String) {
        defaults.set(value, forKey: name(key))
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static var kind: AgentProviderKind { text("provider").flatMap(AgentProviderKind.init) ?? .claude }
    static func url(_ kind: AgentProviderKind) -> String { kind == .claude ? kind.defaultURL : text("url.\(kind.rawValue)") ?? kind.defaultURL }
    static func model(_ kind: AgentProviderKind) -> String { text("model.\(kind.rawValue)") ?? kind.defaultModel }
    static func context(_ kind: AgentProviderKind) -> Int? { text("context.\(kind.rawValue)").flatMap(Int.init).flatMap { $0 >= 1024 ? $0 : nil } }
    static func output(_ kind: AgentProviderKind) -> Int? { text("output.\(kind.rawValue)").flatMap(Int.init).flatMap { $0 >= 256 ? $0 : nil } }
    static var excluded: [String] {
        (text("exclude") ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    static func confirmsSend(_ kind: AgentProviderKind) -> Bool {
        defaults.object(forKey: name("confirm.\(kind.rawValue)")) as? Bool ?? !kind.isLocal
    }
    static var keyVersion: Int {
        get { defaults.integer(forKey: name("keyVersion")) }
        set { set(newValue, "keyVersion") }
    }
    static var savesHistory: Bool { defaults.object(forKey: name("history")) as? Bool ?? true }

    static func consented(_ project: String) -> Bool { (defaults.stringArray(forKey: name("consent")) ?? []).contains(project) }
    static func consent(_ project: String) {
        let list = defaults.stringArray(forKey: name("consent")) ?? []
        if !list.contains(project) { defaults.set(list + [project], forKey: name("consent")) }
    }

    static func apply(_ details: AgentModelDetails, kind: AgentProviderKind) -> AgentModelDetails {
        var details = details
        if let context = context(kind) { details.limits.contextWindow = context }
        if let output = output(kind) { details.limits.maxOutput = output }
        return details
    }
}

enum AgentDiscovery {
    static func models(kind: AgentProviderKind, baseURL: URL, key: String?, session: URLSession) async throws -> [String] {
        let probe = AgentConnection(kind: kind, baseURL: baseURL, model: "", capabilities: AgentCapabilities(), limits: kind.defaultLimits)
        let json = try await object(probe, "v1/models", key: key, session: session)
        return ((json["data"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
    }

    static func details(kind: AgentProviderKind, baseURL: URL, model: String, key: String?, session: URLSession) async throws -> AgentModelDetails {
        let probe = AgentConnection(kind: kind, baseURL: baseURL, model: model, capabilities: AgentCapabilities(), limits: kind.defaultLimits)
        switch kind {
        case .claude:
            return claude(try await object(probe, "v1/models/\(model)", key: key, session: session), model: model)
        case .ollama:
            let shown = try await object(probe, "api/show", key: nil, session: session, body: ["model": model])
            let details = ollama(shown)
            guard !details.capabilities.toolUse else { return details }
            _ = try? await object(probe, "api/generate", key: nil, session: session, body: ["model": model], timeout: 180)
            try Task.checkCancellation()
            return ollama(shown, loaded: loadedContext(try? await object(probe, "api/ps", key: nil, session: session), model: model))
        case .lmstudio:
            return lmstudio(try await object(probe, "api/v1/models", key: key, session: session), model: model)
        }
    }

    static func claude(_ json: [String: Any], model: String) -> AgentModelDetails {
        var capabilities = AgentProviderKind.claude.capabilities(model: model)
        let listed = json["capabilities"] as? [String: Any]
        func supported(_ value: Any?) -> Bool { (value as? [String: Any])?["supported"] as? Bool ?? false }
        let types = (listed?["thinking"] as? [String: Any])?["types"] as? [String: Any]
        capabilities.thinking = supported(types?["adaptive"]) ? .adaptive : .none
        capabilities.effort = supported(listed?["effort"])
        var limits = AgentProviderKind.claude.defaultLimits
        if let input = json["max_input_tokens"] as? Int, input > 0 { limits.contextWindow = input }
        if let output = json["max_tokens"] as? Int, output > 0 { limits.maxOutput = output }
        return AgentModelDetails(capabilities: capabilities, limits: limits, modelMaximum: limits.contextWindow)
    }

    static func loadedContext(_ json: [String: Any]?, model: String) -> Int? {
        let models = json?["models"] as? [[String: Any]] ?? []
        let names = [model, model + ":latest"]
        return models.first { names.contains($0["name"] as? String ?? "") || names.contains($0["model"] as? String ?? "") }?["context_length"] as? Int
    }

    static func ollama(_ json: [String: Any], loaded: Int? = nil) -> AgentModelDetails {
        let listed = Set(json["capabilities"] as? [String] ?? [])
        var capabilities = AgentCapabilities()
        capabilities.toolUse = listed.contains("tools")
        capabilities.thinking = listed.contains("thinking") ? .budget : .none
        var limits = AgentProviderKind.ollama.defaultLimits
        for line in (json["parameters"] as? String ?? "").components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count == 2, parts[0] == "num_ctx", let value = Int(parts[1]), value > 0 { limits.contextWindow = value }
        }
        if let loaded, loaded > 0 { limits.contextWindow = loaded }
        limits.maxOutput = min(limits.maxOutput, max(256, limits.contextWindow / (capabilities.toolUse ? 2 : 4)))
        let maximum = (json["model_info"] as? [String: Any])?.first { $0.key.hasSuffix(".context_length") }?.value as? Int
        return AgentModelDetails(capabilities: capabilities, limits: limits, modelMaximum: maximum)
    }

    static func lmstudio(_ json: [String: Any], model: String) -> AgentModelDetails {
        let models = (json["models"] as? [[String: Any]]) ?? (json["data"] as? [[String: Any]]) ?? []
        var loaded: Int?
        let entry = models.first { item in
            if [item["key"], item["id"]].contains(where: { $0 as? String == model }) { return true }
            return ((item["loaded_instances"] as? [[String: Any]]) ?? []).contains { $0["id"] as? String == model }
        }
        let instances = entry?["loaded_instances"] as? [[String: Any]] ?? []
        let instance = instances.first { $0["id"] as? String == model } ?? instances.first
        loaded = (instance?["config"] as? [String: Any])?["context_length"] as? Int
        var capabilities = AgentCapabilities()
        capabilities.toolUse = (entry?["capabilities"] as? [String: Any])?["trained_for_tool_use"] as? Bool ?? false
        var limits = AgentProviderKind.lmstudio.defaultLimits
        if let loaded, loaded > 0 { limits.contextWindow = loaded }
        limits.maxOutput = min(limits.maxOutput, max(256, limits.contextWindow / (capabilities.toolUse ? 2 : 4)))
        return AgentModelDetails(capabilities: capabilities, limits: limits, modelMaximum: entry?["max_context_length"] as? Int)
    }

    private static func object(_ connection: AgentConnection, _ path: String, key: String?, session: URLSession,
                               body: [String: Any]? = nil, timeout: Double = 20) async throws -> [String: Any] {
        var request = URLRequest(url: connection.endpoint(path), timeoutInterval: timeout)
        connection.headers(key: key).forEach { request.setValue($1, forHTTPHeaderField: $0) }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (data, response) = try await session.data(for: request, delegate: AgentNoRedirect.shared)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw AgentError.http(status, data) }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AgentError.badResponse }
            return json
        } catch let error as URLError { throw AgentError.network(error) }
    }
}
