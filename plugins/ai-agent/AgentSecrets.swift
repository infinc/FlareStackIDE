import Foundation

enum AgentSecrets {
    static let marker = "[伏せ字:"
    private static let blockedExtensions: Set<String> = ["pem", "key", "p8", "p12", "pfx", "cer", "crt", "der", "jks", "keystore", "keychain", "keychain-db",
                                                         "mobileprovision", "provisionprofile", "ovpn", "kdbx"]
    private static let blockedNames: Set<String> = [".netrc", ".npmrc", ".pypirc", ".git-credentials", ".htpasswd", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519",
                                                    "credentials", "secrets.json", "secrets.yml", "secrets.yaml"]
    private static let blockedFolders: Set<String> = [".git", ".ssh", ".aws", ".gnupg", ".kube"]

    static func blocked(_ relative: String, patterns: [String]) -> Bool {
        let path = relative.lowercased()
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last else { return false }
        if parts.contains(where: blockedFolders.contains) { return true }
        if parts.contains(where: { $0 == ".env" || $0.hasPrefix(".env.") }) || name.hasSuffix(".env") { return true }
        if blockedNames.contains(name) || blockedExtensions.contains((name as NSString).pathExtension) { return true }
        return patterns.contains { raw in
            var pattern = raw.lowercased()
            if pattern.hasPrefix("./") { pattern.removeFirst(2) }
            let folder = pattern.hasSuffix("/")
            while pattern.hasSuffix("/") { pattern.removeLast() }
            while pattern.hasPrefix("/") { pattern.removeFirst() }
            guard !pattern.isEmpty else { return false }
            if !folder, fnmatch(pattern, path, 0) == 0 { return true }
            for i in parts.indices {
                if folder, i == parts.count - 1 { break }
                if !pattern.contains("/"), fnmatch(pattern, parts[i], 0) == 0 { return true }
                if fnmatch(pattern, parts[0...i].joined(separator: "/"), 0) == 0 { return true }
            }
            return false
        }
    }

    private struct Rule {
        let label: String
        let regex: NSRegularExpression
        let group: Int
        var check: ((String, String) -> Bool)?

        init(_ label: String, _ pattern: String, group: Int = 0, check: ((String, String) -> Bool)? = nil) {
            self.label = label
            regex = try! NSRegularExpression(pattern: pattern)
            self.group = group
            self.check = check
        }
    }

    private static let assignment = #"(?i)([\w.\-]*(?:api[_-]?key|secret|token|passwd|password|private[_-]?key|access[_-]?key|credential)[\w.\-]*)["']?\s*(?::\s*\w+[?!]?\s*)?(?::=|=>|[:=])\s*"#

    private static let rules: [Rule] = [
        Rule("秘密鍵", #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|\z)"#),
        Rule("Anthropic", #"sk-ant-[A-Za-z0-9_\-]{16,}"#),
        Rule("OpenAI", #"\bsk-(?:proj-|svcacct-)?[A-Za-z0-9_\-]{20,}"#),
        Rule("AWS", #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#),
        Rule("GitHub", #"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})"#),
        Rule("Slack", #"\bxox[abeoprs]-[A-Za-z0-9\-]{10,}"#),
        Rule("Google", #"\bAIza[A-Za-z0-9_\-]{30,}"#),
        Rule("Stripe", #"\b[srp]k_(?:live|test)_[A-Za-z0-9]{16,}"#),
        Rule("JWT", #"\beyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]*"#),
        Rule("接続文字列", #"\b[a-zA-Z][a-zA-Z0-9+.\-]*://[^\s:/@"']*:([^\s@/"']+)@"#, group: 1) { value, _ in !value.hasPrefix("$") && !value.hasPrefix("{") && !value.hasPrefix("<") },
        Rule("Bearer", #"(?i)\bbearer\s+([A-Za-z0-9_\-.=+/]{20,})"#, group: 1),
        Rule("値", assignment + #"["']([^"'\s]{8,})["']"#, group: 2, check: suspicious),
        Rule("値", assignment + #"([A-Za-z0-9+/_\-=!@#$%^&*]{16,})(?=\s|$|[,;])"#, group: 2) { value, name in
            suspicious(value, name) && entropy(value) >= 3.5
        },
    ]

    static func entropy(_ text: String) -> Double {
        let count = Double(text.count)
        guard count > 0 else { return 0 }
        return Dictionary(grouping: text, by: { $0 }).values.reduce(0) { sum, group in
            let p = Double(group.count) / count
            return sum - p * log2(p)
        }
    }

    private static func suspicious(_ value: String, _ name: String) -> Bool {
        if value.hasPrefix("$") || value.hasPrefix("<") || value.hasPrefix("{") || value.contains(marker) { return false }
        let password = name.lowercased().contains("passw")
        let digit = value.contains(where: \.isNumber)
        return digit && entropy(value) >= (password ? 2.5 : 3.0)
    }

    static func redact(_ text: String) -> (text: String, count: Int) {
        var result = text
        var total = 0
        for rule in rules {
            let source = result as NSString
            let matches = rule.regex.matches(in: result, range: NSRange(location: 0, length: source.length)).filter { match in
                guard let check = rule.check else { return true }
                let name = rule.group == 2 ? source.substring(with: match.range(at: 1)) : ""
                return check(source.substring(with: match.range(at: rule.group)), name)
            }
            guard !matches.isEmpty else { continue }
            let output = NSMutableString(string: source)
            for match in matches.reversed() {
                let range = match.range(at: rule.group)
                let lines = source.substring(with: range).unicodeScalars.filter { $0 == "\n" }.count
                output.replaceCharacters(in: range, with: "\(marker)\(rule.label)]" + String(repeating: "\n", count: lines))
            }
            total += matches.count
            result = output as String
        }
        return (result, total)
    }

    static func ignored(_ paths: [String], root: String) -> Set<String>? {
        guard !paths.isEmpty else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-optional-locks", "check-ignore", "-z", "--stdin"]
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        let input = Pipe(), output = Pipe(), failure = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = failure
        do { try process.run() } catch { return nil }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        DispatchQueue.global().async {
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? input.fileHandleForWriting.write(contentsOf: Data(paths.map { $0 + "\0" }.joined().utf8))
            try? input.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let message = String(decoding: failure.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        timeout.cancel()
        guard process.terminationReason == .exit else { return nil }
        switch process.terminationStatus {
        case 0, 1: return Set(String(decoding: data, as: UTF8.self).split(separator: "\0").map(String.init))
        case 128 where !hasRepository(root) && !message.isEmpty: return []
        default: return nil
        }
    }

    private static func hasRepository(_ root: String) -> Bool {
        var url = URL(fileURLWithPath: root)
        while true {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) { return true }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { return false }
            url = parent
        }
    }
}
