import Foundation

struct Problem: Error { let message: String }

let environment = ProcessInfo.processInfo.environment
let fm = FileManager.default

func warn(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

struct Outcome {
    var status: Int32
    var data: Data
    var error: String
    var text: String { String(decoding: data, as: UTF8.self) }
}

@discardableResult
func run(_ path: String, _ arguments: [String], input: Data? = nil) throws -> Outcome {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = FileHandle.nullDevice
    try process.run()
    var errorData = Data()
    let group = DispatchGroup()
    DispatchQueue.global().async(group: group) { errorData = err.fileHandleForReading.readDataToEndOfFile() }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    group.wait()
    process.waitUntilExit()
    return Outcome(status: process.terminationStatus, data: data, error: String(decoding: errorData, as: UTF8.self))
}

struct PullRequest: Codable, Equatable {
    let number: Int
    let state: String
    let title: String
    let author: String
    let repository: String
    let branch: String
    let head: String
    let base: String
    let baseSHA: String

    static func fetch(_ number: Int) throws -> PullRequest {
        let data: Data
        if let file = environment["FLARESTACK_REVIEW_META"] {
            data = try Data(contentsOf: URL(fileURLWithPath: file))
        } else {
            let result = try run("/usr/bin/curl", ["-fsS", "--max-time", "20", "-H", "Accept: application/vnd.github+json",
                                                   "https://api.github.com/repos/infinc/FlareStackIDE/pulls/\(number)"])
            guard result.status == 0 else { throw Problem(message: "PR の情報を取得できません: \(result.error)") }
            data = result.data
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], object["number"] as? Int == number,
              let head = object["head"] as? [String: Any], let base = object["base"] as? [String: Any],
              let user = object["user"] as? [String: Any], let author = user["login"] as? String,
              let sha = head["sha"] as? String, isSHA(sha), let baseSHA = base["sha"] as? String, isSHA(baseSHA),
              let branch = head["ref"] as? String, let target = base["ref"] as? String else { throw Problem(message: "PR の情報を読めません") }
        return PullRequest(number: number, state: object["state"] as? String ?? "", title: object["title"] as? String ?? "", author: author,
                           repository: (head["repo"] as? [String: Any])?["full_name"] as? String ?? "（削除済み）", branch: branch, head: sha,
                           base: target, baseSHA: baseSHA)
    }
}

func isSHA(_ text: String) -> Bool { text.range(of: #"^[0-9a-f]{40}\z"#, options: .regularExpression) != nil }

func printable(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
        scalar == "\n" || scalar == "\t" || !(scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format) ? scalar : "\u{FFFD}"
    }))
}

struct Repository {
    let folder: URL
    let remote = environment["FLARESTACK_REVIEW_REMOTE"] ?? "https://github.com/infinc/FlareStackIDE.git"

    func git(_ arguments: [String]) throws -> Data {
        let result = try run("/usr/bin/git", ["--git-dir", folder.path, "-c", "core.hooksPath=/dev/null", "-c", "fetch.fsckObjects=true"] + arguments)
        guard result.status == 0 else { throw Problem(message: "git \(arguments[0]): \(result.error)") }
        return result.data
    }

    func line(_ arguments: [String]) throws -> String {
        String(decoding: try git(arguments), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func fetch(_ pull: PullRequest) throws -> String {
        if !fm.fileExists(atPath: folder.appendingPathComponent("HEAD").path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try run("/usr/bin/git", ["init", "--quiet", "--bare", folder.path])
        }
        guard pull.base == "main" else { throw Problem(message: "PR の送り先が main ではありません（\(pull.base)）") }
        _ = try git(["fetch", "--quiet", "--no-tags", "--force", remote, "refs/pull/\(pull.number)/head:refs/review/head", "refs/heads/main:refs/review/base"])
        let head = try line(["rev-parse", "refs/review/head"])
        guard head == pull.head else { throw Problem(message: "PR の HEAD が途中で変わりました（\(pull.head) → \(head)）") }
        return try line(["merge-base", "refs/review/base", head])
    }
}

struct Entry { let mode: String, sha: String, path: String }

func readPlugin(_ repository: Repository, _ pull: PullRequest, base: String, root: URL) throws -> (id: String, files: [PluginLint.File]) {
    let raw = try repository.git(["diff-tree", "-r", "-z", "--no-renames", base, pull.head])
    let parts = raw.split(separator: 0, omittingEmptySubsequences: true)
    guard parts.count.isMultiple(of: 2), !parts.isEmpty else { throw Problem(message: "変更がありません") }
    var ids: Set<String> = []
    for i in stride(from: 0, to: parts.count, by: 2) {
        guard let path = String(data: Data(parts[i + 1]), encoding: .utf8) else { throw Problem(message: "UTF-8 でないファイル名があります") }
        let names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard names.count >= 3, names[0] == "plugins", PluginLint.isValidID(names[1]) else { throw Problem(message: "plugins/<id>/ の外を変えています: \(printable(path))") }
        ids.insert(names[1])
        let inside = names.dropFirst(2).joined(separator: "/")
        if PluginLint.generated.contains(inside) { throw Problem(message: "ビルドで作るファイルや署名を変えています: \(printable(path))") }
        if let issue = PluginLint.pathIssue(inside) { throw Problem(message: "\(printable(path)): \(issue)") }
    }
    guard ids.count == 1, let id = ids.first else { throw Problem(message: "1つの PR で変えられるプラグインは1つだけです: \(ids.sorted().joined(separator: ", "))") }

    let prefix = "plugins/\(id)/"
    let listing = try repository.git(["ls-tree", "-r", "-z", pull.head, "--", prefix])
    var entries: [Entry] = []
    for item in listing.split(separator: 0) {
        guard let text = String(data: Data(item), encoding: .utf8), let tab = text.firstIndex(of: "\t") else { throw Problem(message: "ファイルの一覧を読めません") }
        let fields = text[..<tab].split(separator: " ").map(String.init), path = String(text[text.index(after: tab)...])
        guard fields.count == 3, path.hasPrefix(prefix) else { throw Problem(message: "ファイルの一覧を読めません") }
        let name = String(path.dropFirst(prefix.count))
        if PluginLint.generated.contains(name) { continue }
        switch fields[0] {
        case "100644": break
        case "120000": throw Problem(message: "シンボリックリンクがあります: \(printable(path))")
        case "160000": throw Problem(message: "サブモジュールがあります: \(printable(path))")
        default: throw Problem(message: "実行属性など、使えない属性があります（\(fields[0])）: \(printable(path))")
        }
        entries.append(Entry(mode: fields[0], sha: fields[2], path: name))
    }
    guard !entries.isEmpty else { throw Problem(message: "plugins/\(id)/ にファイルがありません（削除の PR は手作業で確認してください）") }
    guard entries.count <= PluginLint.maxFiles else { throw Problem(message: "ファイルが多すぎます（\(entries.count) 個）") }
    var seen: Set<String> = []
    for entry in entries where !seen.insert(entry.path.lowercased()).inserted { throw Problem(message: "大文字と小文字だけが違うファイルがあります: \(printable(entry.path))") }
    let existing = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("plugins").path)) ?? []
    if let clash = existing.first(where: { $0.lowercased() == id && $0 != id }) { throw Problem(message: "既存の \(clash) と名前が重なります") }

    var files: [PluginLint.File] = [], total = 0
    for entry in entries {
        guard let size = Int(try repository.line(["cat-file", "-s", entry.sha])) else { throw Problem(message: "大きさを読めません: \(entry.path)") }
        total += size
        guard size <= PluginLint.maxFileSize else { throw Problem(message: "1ファイル 512KB の上限を超えています: \(entry.path)") }
        guard total <= PluginLint.maxTotalSize else { throw Problem(message: "合計 2MB の上限を超えています") }
        let data = try repository.git(["cat-file", "blob", entry.sha])
        guard data.count == size else { throw Problem(message: "読み取った大きさが違います: \(entry.path)") }
        guard !PluginLint.isBinary(data) else { throw Problem(message: "バイナリがあります: \(entry.path)") }
        files.append(PluginLint.File(path: entry.path, data: data))
    }
    return (id, files)
}

func descendants(of root: Int32) -> [(pid: Int32, rss: Int)] {
    guard let text = try? run("/bin/ps", ["-axo", "pid=,ppid=,rss="]).text else { return [] }
    var children: [Int32: [Int32]] = [:], memory: [Int32: Int] = [:]
    for line in text.split(separator: "\n") {
        let values = line.split(separator: " ").compactMap { Int($0) }
        guard values.count == 3 else { continue }
        children[Int32(values[1]), default: []].append(Int32(values[0]))
        memory[Int32(values[0])] = values[2]
    }
    var found: [(Int32, Int)] = [], queue = [root]
    while let pid = queue.popLast() {
        if let rss = memory[pid] { found.append((pid, rss)) }
        queue += children[pid] ?? []
    }
    return found
}

func compile(_ files: [PluginLint.File], id: String, hostAPI: Int, root: URL) throws -> [String] {
    let sandbox = "/usr/bin/sandbox-exec"
    guard fm.isExecutableFile(atPath: sandbox) else { throw Problem(message: "sandbox-exec が使えないため、コンパイルを中止しました") }
    let swiftc = try run("/usr/bin/xcrun", ["--find", "swiftc"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let sdk = try run("/usr/bin/xcrun", ["--show-sdk-path"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !swiftc.isEmpty, !sdk.isEmpty else { throw Problem(message: "swiftc が見つかりません") }
    let limit = environment["FLARESTACK_REVIEW_TIMEOUT"].flatMap(Double.init) ?? 120
    let memoryLimit = 4 * 1024 * 1024

    guard let real = realpath(fm.temporaryDirectory.path, nil) else { throw Problem(message: "一時フォルダを使えません") }
    let work = URL(fileURLWithPath: String(cString: real)).appendingPathComponent("plugin-review-\(UUID().uuidString)")
    free(real)
    try fm.createDirectory(at: work.appendingPathComponent("tmp"), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }
    var inputs: [String] = []
    for file in files where file.path.hasSuffix(".swift") {
        let url = work.appendingPathComponent("src-" + file.path)
        try file.data.write(to: url)
        inputs.append(url.path)
    }
    for kit in hostAPI >= 6 ? ["CAPI", "CAPI6"] : ["CAPI"] {
        let folder = root.appendingPathComponent("PluginKit/\(kit)")
        for name in try fm.contentsOfDirectory(atPath: folder.path).sorted() where name.hasSuffix(".swift") {
            let url = work.appendingPathComponent("kit-" + name)
            try fm.copyItem(at: folder.appendingPathComponent(name), to: url)
            inputs.append(url.path)
        }
    }
    func quoted(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
    var profile = "(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (subpath \(quoted(work.path))) (literal \"/dev/null\"))"
    profile += "(deny file-read* (subpath \(quoted(NSHomeDirectory()))))(allow file-read* (subpath \(quoted(work.path))))"
    if swiftc.hasPrefix(NSHomeDirectory()) { throw Problem(message: "swiftc がホームフォルダにあるため、隔離してコンパイルできません: \(swiftc)") }

    var notes: Set<String> = []
    for arch in ["arm64", "x86_64"] {
        let output = work.appendingPathComponent("\(arch).dylib"), logURL = work.appendingPathComponent("\(arch).log")
        fm.createFile(atPath: logURL.path, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sandbox)
        process.arguments = ["-p", profile, swiftc, "-sdk", sdk, "-target", "\(arch)-apple-macos13", "-O", "-wmo", "-emit-library", "-no-color-diagnostics",
                             "-module-cache-path", work.appendingPathComponent("cache").path, "-module-name", "FSPlugin_" + id.replacingOccurrences(of: "-", with: "_")]
            + inputs + ["-o", output.path]
        process.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": work.appendingPathComponent("tmp").path + "/", "HOME": work.path, "LC_ALL": "en_US.UTF-8"]
        process.currentDirectoryURL = work
        let log = try FileHandle(forWritingTo: logURL)
        process.standardOutput = log
        process.standardError = log
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let start = Date()
        var stopped: String?
        while process.isRunning {
            usleep(200_000)
            let group = descendants(of: process.processIdentifier)
            if Date().timeIntervalSince(start) > limit { stopped = "コンパイルが \(Int(limit)) 秒以内に終わりません（\(arch)）" }
            if group.reduce(0, { $0 + $1.rss }) > memoryLimit { stopped = "コンパイルのメモリが 4GB を超えました（\(arch)）" }
            if stopped != nil {
                group.reversed().forEach { kill($0.pid, SIGKILL) }
                break
            }
        }
        process.waitUntilExit()
        if let stopped { throw Problem(message: stopped) }
        guard process.terminationStatus == 0 else {
            let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            throw Problem(message: "コンパイルできません（\(arch)）\n" + printable(String(text.prefix(4000))))
        }
        let exported = try run("/usr/bin/nm", ["-gU", output.path]).text
        guard exported.contains(" _flarestack_plugin_load_c\n") else { throw Problem(message: "flarestack_plugin_load_c がありません（\(arch)）") }
        for name in ["_flarestack_plugin_unload_c", "_flarestack_worker"] where exported.contains(" \(name)\n") { notes.insert("入口: \(name.dropFirst())") }
        let sections = try run("/usr/bin/otool", ["-l", output.path]).text
        for name in ["__mod_init_func", "__init_offsets", "__mod_term_func", "__objc_nlclslist", "__objc_nlcatlist"] where sections.contains("sectname \(name)") {
            notes.insert("⚠ 読み込んだだけで動く処理があります（\(name)）。ソースで確かめてください")
        }
        let watch = ["_dlopen", "_dlsym", "_system", "_popen", "_posix_spawn", "_posix_spawnp", "_fork", "_execv", "_execve", "_socket", "_connect", "_ptrace",
                     "_OBJC_CLASS_$_NSTask", "_OBJC_CLASS_$_NSURLSession", "_OBJC_CLASS_$_NSPasteboard", "_OBJC_CLASS_$_NSFileManager", "_OBJC_CLASS_$_NSAppleScript"]
        let undefined = Set(try run("/usr/bin/nm", ["-u", output.path]).text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        for name in watch where undefined.contains(name) { notes.insert("外部の機能: \(name)") }
        for library in try run("/usr/bin/otool", ["-L", output.path]).text.split(separator: "\n").dropFirst(2) {
            let path = library.trimmingCharacters(in: .whitespaces).components(separatedBy: " ")[0]
            if !path.hasPrefix("/usr/lib/"), !path.hasPrefix("/System/Library/") { notes.insert("⚠ 標準でないライブラリ: \(path)") }
        }
    }
    return notes.sorted()
}

struct Review: Codable {
    let pull: PullRequest
    let id: String
    let version: String
    let permissions: [String]
    let source: String
    let files: [String: String]
    let errors: [String]
    let warnings: [String]
    let notes: [String]
    let passed: Bool
    let tools: String
}

struct Approval: Codable {
    let pr: Int
    let author: String
    let sha: String
    let source: String
    let date: String
}

func toolsDigest(_ root: URL) throws -> String {
    let paths = ["tools/plugin-lint.swift", "PluginKit/Shared/PluginLint.swift", "PluginKit/CAPI/FlareStackHost.swift", "PluginKit/CAPI6/FlareStackHost6.swift"]
    return PluginLint.sha256(try paths.reduce(into: Data()) { $0 += try Data(contentsOf: root.appendingPathComponent($1)) })
}

func publishedVersions(_ root: URL) -> [String: String] {
    let data = (try? Data(contentsOf: root.appendingPathComponent("plugins/index.json"))) ?? Data()
    let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
    return Dictionary(list.compactMap { entry in (entry["id"] as? String).flatMap { id in (entry["version"] as? String).map { (id, $0) } } }, uniquingKeysWith: { a, _ in a })
}

func approvals(_ root: URL) throws -> [String: Approval] {
    let url = root.appendingPathComponent("plugins/approved.json")
    guard fm.fileExists(atPath: url.path) else { return [:] }
    return try JSONDecoder().decode([String: Approval].self, from: Data(contentsOf: url))
}

func encode<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value) + Data("\n".utf8)
}

func describe(_ issue: PluginLint.Issue) -> String { "\(issue.file):\(issue.line) \(issue.message)" }

func showDiff(_ repository: Repository, base: String, head: String, id: String) throws {
    let text = String(decoding: try repository.git(["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames", base, head, "--", "plugins/\(id)/"]), as: UTF8.self)
    print("----- 差分 -----")
    print(printable(text))
    print("----- 差分ここまで -----")
}

func review(_ number: Int, root: URL, reviews: URL) throws {
    let pull = try PullRequest.fetch(number)
    guard pull.state == "open" else { throw Problem(message: "PR が開いていません（\(pull.state)）") }
    print("PR \(number): \(printable(pull.title))\n作成者: \(pull.author)\n取得元: \(pull.repository) の \(printable(pull.branch))\nHEAD: \(pull.head)\nbase: \(pull.baseSHA)")
    let repository = Repository(folder: reviews.appendingPathComponent("repository.git"))
    let result = reviews.appendingPathComponent("\(number)-\(pull.head).json")
    try? fm.removeItem(at: result)
    let base = try repository.fetch(pull)
    let (id, files) = try readPlugin(repository, pull, base: base, root: root)
    try showDiff(repository, base: base, head: pull.head, id: id)
    let report = PluginLint.check(files, expectedID: id, published: publishedVersions(root))
    var notes: [String] = []
    if report.errors.isEmpty, report.native { notes = try compile(files, id: id, hostAPI: report.requirement?.version ?? 1, root: root) }
    if let previous = try approvals(root)[id], previous.author != pull.author { notes.append("⚠ 前回の作成者は \(previous.author)、今回は \(pull.author) です") }
    if publishedVersions(root)[id] != nil, try approvals(root)[id] == nil { notes.append("⚠ 公式のプラグイン \(id) を変える PR です") }
    guard try PullRequest.fetch(number).head == pull.head else { throw Problem(message: "検査中に PR の HEAD が変わりました。もう一度実行してください") }

    let outcome = Review(pull: pull, id: id, version: report.version, permissions: report.permissions, source: PluginLint.digest(files),
                         files: Dictionary(uniqueKeysWithValues: files.map { ($0.path, PluginLint.sha256($0.data)) }),
                         errors: report.errors.map(describe), warnings: report.warnings.map(describe), notes: notes, passed: report.errors.isEmpty,
                         tools: try toolsDigest(root))
    try encode(outcome).write(to: result, options: .atomic)
    print("\nプラグイン: \(id) v\(report.version)（\(files.count) ファイル）")
    print("権限の申告: \(report.permissions.isEmpty ? "なし" : report.permissions.joined(separator: ", "))")
    if report.native { print("本体: hostAPI \(report.requirement?.version ?? 1)（\(PluginLint.availability(report.requirement?.version ?? 1))）") }
    outcome.errors.forEach { print("✗ \(printable($0))") }
    outcome.warnings.forEach { print("⚠ \(printable($0))") }
    notes.forEach { print($0) }
    print(PluginLint.notice)
    guard outcome.passed else { throw Problem(message: "エラーが \(outcome.errors.count) 件あります") }
    print("✓ 検査を通りました。プラグインのコードは実行していません")
    print("ソースを読んで問題がなければ: ./tools/review-plugin.sh \(number) --accept \(pull.head)")
}

func ask(_ prompt: String) -> String {
    print(prompt, terminator: " ")
    fflush(stdout)
    return readLine()?.trimmingCharacters(in: .whitespaces) ?? ""
}

func accept(_ number: Int, _ sha: String, root: URL, reviews: URL) throws {
    guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else { throw Problem(message: "承認は端末で対話しながら行ってください") }
    let file = reviews.appendingPathComponent("\(number)-\(sha).json")
    guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Review.self, from: data) else {
        throw Problem(message: "\(sha) の検査結果がありません。先に ./tools/review-plugin.sh \(number) を実行してください")
    }
    guard saved.passed, saved.pull.number == number, saved.pull.head == sha else { throw Problem(message: "この SHA は検査を通っていません") }
    guard saved.tools == (try toolsDigest(root)) else { throw Problem(message: "検査のあとに検査ツールが変わりました。もう一度検査してください") }
    let pull = try PullRequest.fetch(number)
    guard pull.state == "open", pull.head == sha else { throw Problem(message: "PR の HEAD が検査したものと違います（今は \(pull.head)）") }
    let repository = Repository(folder: reviews.appendingPathComponent("repository.git"))
    let base = try repository.fetch(pull)
    let (id, files) = try readPlugin(repository, pull, base: base, root: root)
    guard id == saved.id, PluginLint.digest(files) == saved.source,
          Dictionary(uniqueKeysWithValues: files.map { ($0.path, PluginLint.sha256($0.data)) }) == saved.files else { throw Problem(message: "内容が検査したものと違います") }
    let folder = root.appendingPathComponent("plugins/\(id)")
    let dirty = try run("/usr/bin/git", ["-C", root.path, "status", "--porcelain", "--", "plugins/\(id)"]).text
    guard dirty.isEmpty else { throw Problem(message: "plugins/\(id)/ にコミットしていない変更があります。先に片付けてください\n\(dirty)") }

    try showDiff(repository, base: base, head: sha, id: id)
    print("\n署名と公開の対象に入れる承認です")
    print("PR \(number)  作成者: \(pull.author)  \(id) v\(saved.version)\nSHA: \(sha)")
    print("権限の申告: \(saved.permissions.isEmpty ? "なし" : saved.permissions.joined(separator: ", "))")
    (saved.warnings.map { "⚠ " + $0 } + saved.notes).forEach { print(printable($0)) }
    print(PluginLint.notice)
    var records = try approvals(root)
    let known = publishedVersions(root)[id] != nil
    if let previous = records[id]?.author ?? (known ? "FlareStackIDE（公式）" : nil), previous != pull.author {
        guard ask("作成者が前回と違います（\(previous) → \(pull.author)）。続けるなら新しい作成者の名前を入力:") == pull.author else { throw Problem(message: "承認をやめました") }
    }
    guard ask("ソースを読んで承認するなら、プラグインの id を入力:") == id else { throw Problem(message: "承認をやめました") }
    guard try PullRequest.fetch(number).head == sha else { throw Problem(message: "PR の HEAD が変わりました。もう一度検査してください") }

    let staging = root.appendingPathComponent("build/reviews/accept-\(UUID().uuidString)")
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: staging) }
    for item in files {
        let url = staging.appendingPathComponent(item.path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try item.data.write(to: url)
    }
    if fm.fileExists(atPath: folder.path) { _ = try fm.replaceItemAt(folder, withItemAt: staging) } else { try fm.moveItem(at: staging, to: folder) }
    let indexURL = root.appendingPathComponent("plugins/index.json")
    if !known {
        var text = try String(contentsOf: indexURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasSuffix("]") else { throw Problem(message: "index.json の形式が正しくありません") }
        text.removeLast()
        text = text.trimmingCharacters(in: .whitespacesAndNewlines) + ",\n  {\n    \"id\": \"\(id)\"\n  }\n]\n"
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil else { throw Problem(message: "index.json を更新できません") }
        try Data(text.utf8).write(to: indexURL, options: .atomic)
    }
    records[id] = Approval(pr: number, author: pull.author, sha: sha, source: saved.source, date: String(ISO8601DateFormatter().string(from: Date()).prefix(10)))
    try encode(records).write(to: root.appendingPathComponent("plugins/approved.json"), options: .atomic)
    print("✓ plugins/\(id)/ に取り込みました。コミット・公開はしていません")
}

@main
struct Tool {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            switch arguments.first {
            case "review" where arguments.count == 3:
                guard let number = Int(arguments[2]), number > 0 else { throw Problem(message: "PR 番号が正しくありません") }
                try review(number, root: URL(fileURLWithPath: arguments[1]), reviews: try reviews(arguments[1]))
            case "accept" where arguments.count == 4:
                guard let number = Int(arguments[2]), number > 0, isSHA(arguments[3]) else { throw Problem(message: "PR 番号と、HEAD の40桁の SHA を指定してください") }
                try accept(number, arguments[3], root: URL(fileURLWithPath: arguments[1]), reviews: try reviews(arguments[1]))
            case "check" where arguments.count == 2:
                let (files, collected) = PluginLint.collect(URL(fileURLWithPath: arguments[1]))
                let report = PluginLint.check(files, collected: collected)
                report.issues.forEach { print("\($0.level == .error ? "✗" : "⚠") \(describe($0))") }
                print(PluginLint.notice)
                exit(report.errors.isEmpty ? 0 : 1)
            case "digest" where arguments.count == 2:
                print(PluginLint.digest(PluginLint.collect(URL(fileURLWithPath: arguments[1])).files))
            default: throw Problem(message: "使い方: tools/review-plugin.sh <PR番号> [--accept <40桁のSHA>]")
            }
        } catch {
            fflush(stdout)
            warn("✗ " + ((error as? Problem)?.message ?? error.localizedDescription))
            exit(1)
        }
    }

    static func reviews(_ root: String) throws -> URL {
        let url = URL(fileURLWithPath: root).appendingPathComponent("build/reviews")
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
