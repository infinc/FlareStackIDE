import CryptoKit
import Foundation

enum PluginLint {
    enum Level: String { case error, warning }

    struct Issue: Equatable {
        let level: Level
        let file: String
        let line: Int
        let message: String
    }

    struct File {
        let path: String
        let data: Data
    }

    struct Requirement: Equatable {
        let version: Int
        let name: String
        let file: String
        let line: Int
    }

    struct Report {
        var issues: [Issue] = []
        var requirement: Requirement?
        var id = ""
        var version = ""
        var permissions: [String] = []
        var native = false

        var errors: [Issue] { issues.filter { $0.level == .error } }
        var warnings: [Issue] { issues.filter { $0.level == .warning } }
    }

    static let notice = "この検査は安全性を保証しません。ソースを確認してください"
    static let maxFiles = 100
    static let maxFileSize = 512 * 1024
    static let maxTotalSize = 2 * 1024 * 1024
    static let generated: Set<String> = ["plugin.dylib", "worker.dylib", "plugin.sig"]
    static let permissions: Set<String> = ["network", "files", "process", "clipboard"]
    static let extensions: Set<String> = ["swift", "js", "json", "md", "txt", "css", "html"]
    static let releases: [(version: String, hostAPI: Int)] = [("1.4.0", 1), ("1.4.2", 2), ("1.4.3", 3), ("1.4.4", 4), ("1.5.0", 6)]

    static let symbols: [String: Int] = [
        "symbol": 1, "api_version": 1, "free": 1, "toast": 1, "register_command": 1, "current_file": 1, "current_text": 1, "selected_text": 1,
        "replace_selection": 1, "open_location": 1, "setting": 1, "post_event": 1, "worker_call": 1,
        "register_button": 2, "register_top_button": 2, "on_event": 2, "feed_show": 2, "feed_hide": 2, "set_line_marks": 2, "perform": 2,
        "focus": 3, "set_button_active": 3, "pipe_start": 3, "pipe_send": 3, "pipe_stop": 3,
        "set_range_marks": 4,
        "selected_lines": 5, "replace_range": 5,
        "log": 6, "project_directory": 6, "feed_list": 6,
    ]

    static let events: [String: Int] = [
        "file_opened": 2, "text_changed": 2, "selection_changed": 2, "file_closed": 2, "terminal_selection": 3, "toggle_comment": 5,
    ]

    static let members: [String: String] = [
        "version": "api_version", "toast": "toast", "registerCommand": "register_command", "currentFile": "current_file", "currentText": "current_text",
        "selectedText": "selected_text", "setting": "setting", "postEvent": "post_event", "workerCall": "worker_call",
        "registerButton": "register_button", "onEvent": "on_event", "showFeed": "feed_show", "hideFeed": "feed_hide",
        "setLineMarks": "set_line_marks", "perform": "perform", "focus": "focus", "setButtonActive": "set_button_active",
        "setRangeMarks": "set_range_marks", "selectedLines": "selected_lines", "replaceRange": "replace_range",
        "log": "log", "projectDirectory": "project_directory", "showList": "feed_list",
    ]
    private static let types: Set<String> = ["Callback", "WorkerReply", "EventCallback", "SelectedLines"]

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func isValidID(_ id: String) -> Bool { id.range(of: #"^[a-z0-9][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil }

    static func pathIssue(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.isEmpty, path.utf8.count <= 200, parts.allSatisfy({ $0.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]*\z"#, options: .regularExpression) != nil }) else {
            return "使えないファイル名です（半角の英数字と . _ - だけ。先頭の . と .. は不可）"
        }
        return nil
    }

    static func collect(_ folder: URL) -> (files: [File], issues: [Issue]) {
        let fm = FileManager.default
        var files: [File] = [], issues: [Issue] = [], total = 0
        func walk(_ directory: URL, _ prefix: String) {
            for name in ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).sorted() where !name.hasPrefix(".") {
                let path = prefix + name, url = directory.appendingPathComponent(name)
                if prefix.isEmpty, generated.contains(name) { continue }
                let attributes = try? fm.attributesOfItem(atPath: url.path)
                switch attributes?[.type] as? FileAttributeType {
                case .typeSymbolicLink?: issues.append(Issue(level: .error, file: path, line: 1, message: "シンボリックリンクは使えません"))
                case .typeDirectory?: if files.count <= maxFiles { walk(url, path + "/") }
                case .typeRegular?:
                    let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
                    total += size
                    guard files.count <= maxFiles, size <= maxFileSize, total <= maxTotalSize else {
                        issues.append(Issue(level: .error, file: path, line: 1, message: "大きさの上限を超えています（100ファイル、1ファイル 512KB、合計 2MB まで）"))
                        continue
                    }
                    if let data = try? Data(contentsOf: url) { files.append(File(path: path, data: data)) }
                default: issues.append(Issue(level: .error, file: path, line: 1, message: "普通のファイルではありません"))
                }
            }
        }
        walk(folder, "")
        return (files, issues)
    }

    static func digest(_ files: [File]) -> String {
        let lines = files.filter { !generated.contains($0.path) }.sorted { $0.path < $1.path }.map { file -> String in
            var data = file.data
            if file.path == "plugin.json", var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                object["hashes"] = nil
                object["apiVersion"] = nil
                data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? data
            }
            return "\(file.path) \(sha256(data))"
        }
        return sha256(Data(lines.joined(separator: "\n").utf8))
    }

    static func availability(_ hostAPI: Int) -> String {
        releases.first { $0.hostAPI >= hostAPI }.map { "v\($0.version) 以降で使えます" } ?? "未公開の本体が必要です"
    }

    static func settingHostAPI(_ text: String, _ value: Int?) -> String {
        var lines = text.components(separatedBy: "\n")
        let index = lines.firstIndex { $0.range(of: #"^\s*"hostAPI"\s*:"#, options: .regularExpression) != nil }
        guard let value else {
            if let index { lines.remove(at: index) }
            return lines.joined(separator: "\n")
        }
        if let index {
            lines[index] = lines[index].replacingOccurrences(of: #""hostAPI"\s*:\s*[^,\s]+"#, with: "\"hostAPI\": \(value)", options: .regularExpression)
        } else if let abi = lines.firstIndex(where: { $0.range(of: #"^\s*"abi"\s*:.*,\s*$"#, options: .regularExpression) != nil }) {
            lines.insert("  \"hostAPI\": \(value),", at: abi + 1)
        }
        return lines.joined(separator: "\n")
    }

    static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let left = i < x.count ? x[i] : 0, right = i < y.count ? y[i] : 0
            if left != right { return left > right }
        }
        return false
    }

    static func check(_ files: [File], expectedID: String? = nil, published: [String: String] = [:], collected: [Issue] = []) -> Report {
        var report = Report()
        report.issues = collected
        func add(_ level: Level, _ file: String, _ line: Int = 1, _ message: String) {
            report.issues.append(Issue(level: level, file: file, line: line, message: message))
        }

        if files.count > maxFiles { add(.error, "", 1, "ファイルが多すぎます（\(maxFiles) 個まで）") }
        if files.reduce(0, { $0 + $1.data.count }) > maxTotalSize { add(.error, "", 1, "合計が大きすぎます（2MB まで）") }
        var seen: [String: String] = [:]
        var texts: [String: String] = [:]
        for file in files {
            if let message = pathIssue(file.path) { add(.error, file.path, 1, message) }
            let key = file.path.lowercased()
            if let other = seen[key] { add(.error, file.path, 1, "大文字と小文字だけが違うファイルがあります（\(other)）") }
            seen[key] = file.path
            if generated.contains((file.path as NSString).lastPathComponent) { add(.error, file.path, 1, "ビルドで作るファイルは含められません") }
            if !extensions.contains((file.path as NSString).pathExtension.lowercased()) { add(.error, file.path, 1, "使えない種類のファイルです") }
            if file.data.count > maxFileSize { add(.error, file.path, 1, "ファイルが大きすぎます（512KB まで）") }
            guard !isBinary(file.data), let text = String(data: file.data, encoding: .utf8) else {
                add(.error, file.path, 1, "UTF-8 のテキストではありません（バイナリは含められません）")
                continue
            }
            texts[file.path] = text
            for (number, line) in text.components(separatedBy: "\n").enumerated() where line.unicodeScalars.contains(where: isHidden) {
                add(.error, file.path, number + 1, "表示の向きや並びを変える不可視文字があります")
            }
        }

        guard let manifestText = texts["plugin.json"], let manifest = (try? JSONSerialization.jsonObject(with: Data(manifestText.utf8))) as? [String: Any] else {
            add(.error, "plugin.json", 1, "plugin.json がないか、JSON の形式が正しくありません")
            return report
        }
        let keys = topLevelKeys(manifestText)
        func line(_ key: String) -> Int { keys.first { $0.name == key }?.line ?? 1 }
        for (key, group) in Dictionary(grouping: keys, by: \.name) {
            if group.count > 1 { add(.error, "plugin.json", group[1].line, "\(key) が2回書かれています") }
            if group.contains(where: { !$0.first }) { add(.error, "plugin.json", group[0].line, "\(key) は行の先頭に書いてください（1行に1項目）") }
        }
        let id = manifest["id"] as? String ?? "", version = manifest["version"] as? String ?? ""
        report.id = id
        report.version = version
        for key in ["id", "name", "version", "author", "symbol", "summary", "category"] where (manifest[key] as? String ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            add(.error, "plugin.json", line(key), "\(key) がありません")
        }
        if !isValidID(id) { add(.error, "plugin.json", line("id"), "id は半角の英小文字・数字・ハイフン・下線だけで書いてください") }
        if let expectedID, id != expectedID { add(.error, "plugin.json", line("id"), "id がフォルダ名 \(expectedID) と違います") }
        if version.range(of: #"^[0-9]{1,6}(\.[0-9]{1,6}){1,2}\z"#, options: .regularExpression) == nil {
            add(.error, "plugin.json", line("version"), "version は 1.0 や 1.0.2 の形で書いてください")
        }
        if let current = published[id], !newer(version, than: current) {
            add(.error, "plugin.json", line("version"), "id \(id) の v\(current) が公開済みです。更新なら version を上げ、新しいプラグインなら id を変えてください")
        }
        if !(manifest["fileExtensions"] is [String]) { add(.error, "plugin.json", line("fileExtensions"), "fileExtensions を文字列の一覧で書いてください") }
        if keys.contains(where: { $0.name == "apiVersion" }) { add(.error, "plugin.json", line("apiVersion"), "apiVersion は書かないでください（C API と JS では使いません）") }
        if keys.contains(where: { $0.name == "hashes" }) { add(.warning, "plugin.json", line("hashes"), "hashes は公開のときに作り直します") }

        let declared = manifest["permissions"] as? [String]
        if manifest["permissions"] != nil, declared == nil { add(.error, "plugin.json", line("permissions"), "permissions を文字列の一覧で書いてください") }
        report.permissions = declared ?? []
        for name in report.permissions where !permissions.contains(name) { add(.error, "plugin.json", line("permissions"), "知らない権限です: \(name)") }

        let listed = manifest["files"] as? [String] ?? []
        if listed.isEmpty { add(.error, "plugin.json", line("files"), "files に配布するファイルを書いてください") }
        if Set(listed).count != listed.count { add(.error, "plugin.json", line("files"), "files に同じファイルが2回あります") }
        for file in listed where file != "plugin.dylib" {
            if let message = pathIssue(file) {
                add(.error, "plugin.json", line("files"), "files の \(file): \(message)")
            } else if generated.contains(file) || file == "plugin.json" {
                add(.error, "plugin.json", line("files"), "files に \(file) は書けません")
            } else if !files.contains(where: { $0.path == file }) {
                add(.error, "plugin.json", line("files"), "files の \(file) がありません")
            }
        }

        let swift = files.filter { $0.path.hasSuffix(".swift") }
        let abi = manifest["abi"]
        report.native = abi as? String == "c"
        if abi != nil, !report.native { add(.error, "plugin.json", line("abi"), "abi に書けるのは \"c\" だけです") }
        if report.native {
            if !listed.contains("plugin.dylib") { add(.error, "plugin.json", line("files"), "C API のプラグインは files に plugin.dylib が必要です") }
            if manifestText.range(of: #""abi": *"c""#, options: .regularExpression) == nil { add(.error, "plugin.json", line("abi"), "\"abi\": \"c\" の形で書いてください") }
            for file in swift where file.path.contains("/") { add(.error, file.path, 1, "Swift のファイルはプラグインのフォルダの直下に置いてください") }
            checkSwift(swift.compactMap { file in texts[file.path].map { (file.path, $0) } }, permissions: Set(report.permissions), report: &report)
            let written = (manifest["hostAPI"] as? NSNumber)?.intValue
            let needed = report.requirement?.version ?? 1
            if let written {
                if written < needed {
                    let cause = report.requirement.map { "（\($0.file):\($0.line) の \($0.name)）" } ?? ""
                    add(.error, "plugin.json", line("hostAPI"), "hostAPI が低すぎます。\(needed) が必要です\(cause)")
                } else if written > needed {
                    add(.warning, "plugin.json", line("hostAPI"), "hostAPI は \(needed) で足ります。高いと古い本体で使えません")
                }
            } else {
                add(.error, "plugin.json", 1, "hostAPI がありません（「ビルドして反映」で自動で入ります）")
            }
        } else {
            if listed.contains("plugin.dylib") || !swift.isEmpty { add(.error, "plugin.json", line("files"), "Swift のプラグインは C API（\"abi\": \"c\"）で作ってください") }
            if keys.contains(where: { $0.name == "hostAPI" }) { add(.error, "plugin.json", line("hostAPI"), "JS のプラグインに hostAPI は不要です") }
            if !listed.contains("main.js") { add(.error, "plugin.json", line("files"), "JS のプラグインは files に main.js が必要です") }
            if let main = texts["main.js"], matches(#"\b(?:highlight|render)\b"#, in: mask(main, script: true)).isEmpty {
                add(.error, "main.js", 1, "highlight か render の関数がありません")
            }
        }
        for (path, text) in texts.sorted(by: { $0.key < $1.key }) where path.hasSuffix(".js") { checkScript(path, text, report: &report) }

        if let readme = texts["README.md"] {
            if !listed.contains("README.md") { add(.error, "plugin.json", line("files"), "files に README.md を入れてください") }
            let lines = readme.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            if let history = lines.firstIndex(of: "## 更新履歴") {
                if !lines[history...].contains("### v\(version)") { add(.error, "README.md", history + 1, "更新履歴に「### v\(version)」がありません") }
            } else {
                add(.error, "README.md", 1, "README.md に「## 更新履歴」がありません")
            }
        } else {
            add(.error, "README.md", 1, "README.md がありません")
        }
        return report
    }

    private static func checkSwift(_ sources: [(path: String, text: String)], permissions: Set<String>, report: inout Report) {
        if sources.isEmpty { report.issues.append(Issue(level: .error, file: "plugin.json", line: 1, message: "Swift のファイルがありません")) }
        var entry = false, unload = false
        var missing: Set<String> = []
        for (path, text) in sources {
            let masked = mask(text, script: false)
            let original = text as NSString
            func issue(_ level: Level, _ location: Int, _ message: String) {
                report.issues.append(Issue(level: level, file: path, line: lineNumber(original, location), message: message))
            }
            func require(_ version: Int, _ name: String, _ location: Int) {
                guard version > report.requirement?.version ?? 0 else { return }
                report.requirement = Requirement(version: version, name: name, file: path, line: lineNumber(original, location))
            }
            func literal(after location: Int) -> String? {
                let rest = original.substring(from: location) as NSString
                guard let match = try! NSRegularExpression(pattern: #"^\s*"([A-Za-z0-9_.-]+)"\s*[,)]"#)
                    .firstMatch(in: rest as String, range: NSRange(location: 0, length: rest.length)) else { return nil }
                return rest.substring(with: match.range(at: 1))
            }

            for match in matches(#"@_cdecl\s*\("#, in: masked) {
                switch literal(after: NSMaxRange(match.range)) {
                case "flarestack_plugin_load_c": entry = true
                case "flarestack_plugin_unload_c": unload = true
                case "flarestack_worker": break
                default: issue(.error, match.range.location, "外に出せる関数は flarestack_plugin_load_c・flarestack_plugin_unload_c・flarestack_worker だけです")
                }
            }
            for match in matches(#"\bHost\b(?:\s*\.\s*`?([A-Za-z_][A-Za-z0-9_]*)`?)?"#, in: masked) {
                let location = match.range.location
                guard match.range(at: 1).location != NSNotFound else {
                    issue(.error, location, "Host は Host.toast のように、関数の名前まで続けて書いてください（必要な本体の版を調べるため）")
                    continue
                }
                let name = (masked as NSString).substring(with: match.range(at: 1))
                if types.contains(name) { continue }
                let end = NSMaxRange(match.range)
                let call = (masked as NSString).substring(from: end).range(of: #"^\s*\("#, options: .regularExpression) != nil
                if name == "function" {
                    let argument = (masked as NSString).range(of: "(", range: NSRange(location: end, length: original.length - end))
                    guard call, let symbol = literal(after: NSMaxRange(argument)), let version = symbols[symbol] else {
                        issue(.error, location, "Host.function には本体の関数名を文字列で直接書いてください")
                        continue
                    }
                    require(version, "Host.function(\"\(symbol)\")", location)
                    if symbol.hasPrefix("pipe_"), !permissions.contains("process") { missing.insert("process") }
                    if symbol == "on_event" { issue(.error, location, "イベントは Host.onEvent で登録してください") }
                    continue
                }
                guard let symbol = members[name], let version = symbols[symbol] else {
                    issue(.error, location, "Host.\(name) は本体にありません")
                    continue
                }
                require(version, "Host.\(name)", location)
                if name == "onEvent" {
                    let argument = (masked as NSString).range(of: "(", range: NSRange(location: end, length: original.length - end))
                    guard call, let event = literal(after: NSMaxRange(argument)) else {
                        issue(.error, location, "イベント名は Host.onEvent(\"file_opened\") のように直接書いてください")
                        continue
                    }
                    guard let needed = events[event] else {
                        issue(.error, location, "知らないイベントです: \(event)")
                        continue
                    }
                    require(needed, "Host.onEvent(\"\(event)\")", location)
                }
            }
            for match in matches(#"\b(?:flarestack_host_\w*|dlopen|dlsym|_silgen_name|NSClassFromString|NSSelectorFromString|unsafeBitCast)\b"#, in: masked) {
                issue(.warning, match.range.location, "間接的な呼び出しがあります（\((masked as NSString).substring(with: match.range))）。何を呼ぶか確認してください")
            }
            for match in matches(#""flarestack_host_"#, in: text) {
                issue(.error, match.range.location, "本体の関数は Host から呼んでください（必要な本体の版を調べるため）")
            }
            let uses: [(String, String)] = [
                ("network", #"\b(?:URLSession|NWConnection|NWListener|CFSocket\w*|CFStream\w*|WKWebView|getaddrinfo|socket\s*\()"#),
                ("files", #"\b(?:FileManager|FileHandle|FileWrapper|InputStream|OutputStream|fopen|contentsOfFile|contentsOf|atomically|creat)\b|\bopen\s*\(|\.write\s*\(\s*to"#),
                ("process", #"\b(?:Process\s*\(|NSTask|posix_spawnp?|popen|NSAppleScript|NSUserAppleScriptTask|system\s*\(|execv\w*)"#),
                ("clipboard", #"\bNSPasteboard\b"#),
            ]
            for (permission, pattern) in uses where !permissions.contains(permission) {
                guard let match = matches(pattern, in: masked).first else { continue }
                issue(.warning, match.range.location, "\(permission) の権限を使っていそうですが、申告がありません")
            }
        }
        for name in missing.sorted() { report.issues.append(Issue(level: .error, file: "plugin.json", line: 1, message: "pipe の関数には \(name) の権限が必要です")) }
        if !entry { report.issues.append(Issue(level: .error, file: "plugin.json", line: 1, message: "@_cdecl(\"flarestack_plugin_load_c\") の関数がありません")) }
        if !unload {
            report.issues.append(Issue(level: .warning, file: "plugin.json", line: 1, message: "flarestack_plugin_unload_c がないため、開発中の入れ替えに再起動が必要です"))
        }
    }

    private static func checkScript(_ path: String, _ text: String, report: inout Report) {
        let masked = mask(text, script: true)
        for match in matches(#"\bconsole\b"#, in: masked) {
            report.issues.append(Issue(level: .error, file: path, line: lineNumber(text as NSString, match.range.location),
                                       message: "console の出力は開発版でだけ見られます。申請の前に消してください"))
        }
        for match in matches(#"\(\?<[=!]"#, in: text) {
            report.issues.append(Issue(level: .warning, file: path, line: lineNumber(text as NSString, match.range.location),
                                       message: "正規表現の後読みは macOS 13.3 未満で動きません"))
        }
        for match in matches(#"\b(?:eval\s*\(|new\s+Function\b)"#, in: masked) {
            report.issues.append(Issue(level: .warning, file: path, line: lineNumber(text as NSString, match.range.location),
                                       message: "文字列をコードとして実行しています。内容を確認してください"))
        }
    }

    private static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        try! NSRegularExpression(pattern: pattern).matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func lineNumber(_ text: NSString, _ location: Int) -> Int {
        text.substring(to: min(location, text.length)).utf16.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x202A...0x202E, 0x2066...0x2069, 0x200B, 0x200E, 0x200F, 0x061C, 0x2060, 0xFEFF: return true
        default: return false
        }
    }

    static func isBinary(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(8))
        let magics: [[UInt8]] = [[0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE], [0xFE, 0xED, 0xFA, 0xCF], [0xFE, 0xED, 0xFA, 0xCE], [0xCA, 0xFE, 0xBA, 0xBE],
                                 [0x7F, 0x45, 0x4C, 0x46], Array("!<arch>".utf8), [0x50, 0x4B, 0x03, 0x04], Array("%PDF".utf8), [0x1F, 0x8B]]
        return magics.contains { head.starts(with: $0) } || data.contains(0)
    }

    static func topLevelKeys(_ text: String) -> [(name: String, line: Int, first: Bool)] {
        let chars = Array(text.unicodeScalars)
        var keys: [(String, Int, Bool)] = []
        var depth = 0, line = 1, i = 0, blank = true
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                let start = i, startLine = line, first = blank
                i += 1
                while i < chars.count, chars[i] != "\"" { i += chars[i] == "\\" ? 2 : 1 }
                i += 1
                var next = i
                while next < chars.count, chars[next].properties.isWhitespace { next += 1 }
                if depth == 1, next < chars.count, chars[next] == ":" {
                    var raw = String.UnicodeScalarView()
                    raw.append(contentsOf: chars[start..<min(i, chars.count)])
                    let name = (try? JSONSerialization.jsonObject(with: Data(String(raw).utf8), options: .fragmentsAllowed)) as? String ?? String(raw)
                    keys.append((name, startLine, first && String(raw) == "\"\(name)\""))
                }
                blank = false
                continue
            }
            if c == "\n" { line += 1; blank = true } else if !c.properties.isWhitespace { blank = false }
            if c == "{" || c == "[" { depth += 1 } else if c == "}" || c == "]" { depth -= 1 }
            i += 1
        }
        return keys.map { (name: $0.0, line: $0.1, first: $0.2) }
    }

    static func mask(_ text: String, script: Bool) -> String {
        let source = Array(text.utf16)
        var out = source
        var i = 0
        let space: UInt16 = 32, newline: UInt16 = 10
        func code(_ c: Character) -> UInt16 { c.utf16.first! }
        let quote = code("\""), single = code("'"), tick = code("`"), slash = code("/"), star = code("*"), back = code("\\"), hash = code("#")
        let open = code("("), close = code(")"), brace = code("{"), endBrace = code("}"), dollar = code("$")
        func at(_ k: Int) -> UInt16 { k < source.count ? source[k] : 0 }
        func blank(_ from: Int, _ to: Int) { for k in from..<min(max(from, to), source.count) where source[k] != newline { out[k] = space } }

        func comment() -> Bool {
            guard at(i) == slash else { return false }
            let start = i
            if at(i + 1) == slash {
                while i < source.count, source[i] != newline { i += 1 }
            } else if at(i + 1) == star {
                var depth = 1
                i += 2
                while i < source.count, depth > 0 {
                    if at(i) == star, at(i + 1) == slash { depth -= 1; i += 2 } else if !script, at(i) == slash, at(i + 1) == star { depth += 1; i += 2 } else { i += 1 }
                }
            } else { return false }
            blank(start, i)
            return true
        }

        func swiftString() -> Bool {
            var pounds = 0
            while at(i + pounds) == hash { pounds += 1 }
            guard at(i + pounds) == quote else { return false }
            let triple = at(i + pounds + 1) == quote && at(i + pounds + 2) == quote
            var start = i
            i += pounds + (triple ? 3 : 1)
            func raw(_ k: Int) -> Bool { (0..<pounds).allSatisfy { at(k + $0) == hash } }
            while i < source.count {
                if at(i) == back, raw(i + 1) {
                    if at(i + 1 + pounds) == open {
                        i += 2 + pounds
                        blank(start, i)
                        scan(until: close, opening: open)
                        start = i
                    } else {
                        i += 2 + pounds
                    }
                } else if at(i) == quote, !triple || (at(i + 1) == quote && at(i + 2) == quote), raw(i + (triple ? 3 : 1)) {
                    i += (triple ? 3 : 1) + pounds
                    break
                } else if at(i) == newline, !triple {
                    break
                } else {
                    i += 1
                }
            }
            blank(start, i)
            return true
        }

        func scriptString() -> Bool {
            let mark = at(i)
            guard mark == quote || mark == single || mark == tick else { return false }
            var start = i
            i += 1
            while i < source.count {
                if at(i) == back { i += 2; continue }
                if mark == tick, at(i) == dollar, at(i + 1) == brace {
                    i += 2
                    blank(start, i)
                    scan(until: endBrace, opening: brace)
                    start = i
                    continue
                }
                if at(i) == mark { i += 1; break }
                if at(i) == newline, mark != tick { break }
                i += 1
            }
            blank(start, i)
            return true
        }

        func pattern() -> Bool {
            guard at(i) == slash else { return false }
            var k = i - 1
            while k >= 0, out[k] == space || out[k] == newline || out[k] == 9 { k -= 1 }
            let previous = k < 0 ? nil : Unicode.Scalar(out[k]).map(Character.init)
            var word = ""
            var w = k
            while w >= 0, let scalar = Unicode.Scalar(out[w]), scalar.properties.isAlphabetic { word.insert(Character(scalar), at: word.startIndex); w -= 1 }
            guard previous == nil || "(,=:[!&|?{};+-*%~^<>".contains(previous!) || ["return", "typeof", "case", "in", "of"].contains(word) else { return false }
            var end = i + 1, set = false
            while end < source.count, source[end] != newline {
                if at(end) == back { end += 2; continue }
                if at(end) == code("[") { set = true } else if at(end) == code("]") { set = false } else if at(end) == slash, !set { break }
                end += 1
            }
            guard at(end) == slash else { return false }
            blank(i, end + 1)
            i = end + 1
            return true
        }

        func scan(until end: UInt16? = nil, opening: UInt16? = nil) {
            var depth = 1
            while i < source.count {
                if comment() { continue }
                if script ? (scriptString() || pattern()) : swiftString() { continue }
                if let end {
                    if at(i) == opening { depth += 1 } else if at(i) == end { depth -= 1 }
                    if depth == 0 { i += 1; return }
                }
                i += 1
            }
        }
        scan()
        return String(decoding: out, as: UTF16.self)
    }
}
