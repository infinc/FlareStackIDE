import Foundation

struct DevSubmission {
    static let owner = "infinc"
    static let repository = "FlareStackIDE"

    let id: String
    let name: String
    let version: String
    let summary: String
    let permissions: [String]
    let files: [PluginLint.File]

    var branch: String { "plugin/\(id)" }
    var title: String { "プラグイン: \(name) v\(version)" }
    var body: String {
        """
        ## \(name) v\(version)

        \(summary)

        - id: `\(id)`
        - 権限: \(permissions.isEmpty ? "なし" : permissions.joined(separator: ", "))
        - ソース: `plugins/\(id)/`（\(files.count) ファイル）
        """
    }

    init(files: [PluginLint.File]) throws {
        guard let index = files.firstIndex(where: { $0.path == "plugin.json" }),
              let manifest = (try? JSONSerialization.jsonObject(with: files[index].data)) as? [String: Any],
              let id = manifest["id"] as? String, PluginLint.isValidID(id) else { throw DevSubmit.failure("plugin.json を読めません") }
        self.id = id
        name = manifest["name"] as? String ?? id
        version = manifest["version"] as? String ?? ""
        summary = manifest["summary"] as? String ?? ""
        permissions = manifest["permissions"] as? [String] ?? []
        self.files = files.filter { !PluginLint.generated.contains($0.path) }
    }

    var preview: String {
        files.map { "===== \($0.path)（\($0.data.count) バイト） =====\n" + String(decoding: $0.data, as: UTF8.self) }.joined(separator: "\n\n")
    }
}

final class DevSubmit {
    private let token: String
    private let session: URLSession
    private let wait: UInt64

    init(token: String, session: URLSession = .shared, wait: UInt64 = 2_000_000_000) {
        self.token = token
        self.session = session
        self.wait = wait
    }

    static func failure(_ message: String, code: Int = 1) -> NSError {
        NSError(domain: "PluginDev", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func call(_ method: String, _ path: String, _ json: [String: Any]? = nil) async throws -> Any {
        guard let url = URL(string: "https://api.github.com" + path) else { throw Self.failure("URL を作れません") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let detail = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["message"] as? String ?? ""
            let message = status == 401 ? "トークンが無効です" : status == 403 ? "GitHub の権限が足りません（repo の権限が必要です）" : "GitHub API エラー (\(status)) \(detail)"
            throw Self.failure(message, code: status)
        }
        return data.isEmpty ? [:] as [String: Any] : try JSONSerialization.jsonObject(with: data)
    }

    private func object(_ method: String, _ path: String, _ json: [String: Any]? = nil) async throws -> [String: Any] {
        guard let value = try await call(method, path, json) as? [String: Any] else { throw Self.failure("GitHub の応答を読めません") }
        return value
    }

    private func optional(_ path: String) async throws -> [String: Any]? {
        do { return try await object("GET", path) } catch let error as NSError where error.code == 404 { return nil }
    }

    private func string(_ value: [String: Any], _ keys: String...) throws -> String {
        var current: Any? = value
        for key in keys { current = (current as? [String: Any])?[key] }
        guard let text = current as? String else { throw Self.failure("GitHub の応答を読めません") }
        return text
    }

    func account() async throws -> String { try string(try await object("GET", "/user"), "login") }

    func submit(_ submission: DevSubmission, account: String, progress: @escaping (String) -> Void) async throws -> URL {
        let upstream = "/repos/\(DevSubmission.owner)/\(DevSubmission.repository)"
        var target = upstream
        if account.lowercased() != DevSubmission.owner.lowercased() {
            progress("フォークを用意しています")
            let fork = try await object("POST", upstream + "/forks", ["default_branch_only": true])
            target = "/repos/" + (try string(fork, "full_name"))
            var ready = false
            for _ in 0..<15 where !ready {
                ready = try await optional(target + "/git/ref/heads/main") != nil
                if !ready { try await Task.sleep(nanoseconds: wait) }
            }
            guard ready else { throw Self.failure("フォークの準備が終わりません。少し待ってからもう一度申請してください") }
            _ = try await call("POST", target + "/merge-upstream", ["branch": "main"])
        }

        progress("ファイルを送っています")
        let existing = try await optional(target + "/git/ref/heads/\(submission.branch)")
        let parent: String
        if let existing { parent = try string(existing, "object", "sha") } else {
            parent = try string(try await object("GET", target + "/git/ref/heads/main"), "object", "sha")
        }
        let base = try string(try await object("GET", target + "/git/commits/\(parent)"), "tree", "sha")
        let prefix = "plugins/\(submission.id)/"
        let listing = try await object("GET", target + "/git/trees/\(base)?recursive=1")
        guard listing["truncated"] as? Bool != true else { throw Self.failure("リポジトリの一覧を取れません") }
        let present = (listing["tree"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "blob" }.compactMap { $0["path"] as? String }
        var tree: [[String: Any]] = []
        for file in submission.files {
            let blob = try await object("POST", target + "/git/blobs", ["content": file.data.base64EncodedString(), "encoding": "base64"])
            tree.append(["path": prefix + file.path, "mode": "100644", "type": "blob", "sha": try string(blob, "sha")])
        }
        let kept = Set(submission.files.map { prefix + $0.path } + PluginLint.generated.map { prefix + $0 })
        for path in present where path.hasPrefix(prefix) && !kept.contains(path) {
            tree.append(["path": path, "mode": "100644", "type": "blob", "sha": NSNull()])
        }
        let made = try string(try await object("POST", target + "/git/trees", ["base_tree": base, "tree": tree]), "sha")
        if made != base {
            let commit = try string(try await object("POST", target + "/git/commits", ["message": submission.title, "tree": made, "parents": [parent]]), "sha")
            if existing == nil {
                _ = try await call("POST", target + "/git/refs", ["ref": "refs/heads/\(submission.branch)", "sha": commit])
            } else {
                _ = try await call("PATCH", target + "/git/refs/heads/\(submission.branch)", ["sha": commit, "force": false])
            }
        } else if existing == nil {
            throw Self.failure("公開中のソースと同じ内容です")
        }

        progress("Pull Request を作っています")
        let open = try await call("GET", upstream + "/pulls?state=open&head=\(account):\(submission.branch)") as? [[String: Any]] ?? []
        let pull: [String: Any]
        if let number = open.first?["number"] as? Int {
            pull = try await object("PATCH", upstream + "/pulls/\(number)", ["title": submission.title, "body": submission.body])
        } else {
            pull = try await object("POST", upstream + "/pulls", ["title": submission.title, "body": submission.body, "head": "\(account):\(submission.branch)",
                                                                  "base": "main", "maintainer_can_modify": false])
        }
        guard let url = URL(string: try string(pull, "html_url")), url.scheme == "https", url.host == "github.com" else { throw Self.failure("GitHub の応答を読めません") }
        return url
    }
}
