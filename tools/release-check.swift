import CryptoKit
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let remote = arguments.contains("--remote")
let offline = arguments.contains("--offline")
let noBinaries = arguments.contains("--no-binaries")
let noDmg = arguments.contains("--no-dmg")
let only = arguments.firstIndex(of: "--only").flatMap { arguments.index(after: $0) < arguments.endIndex ? arguments[arguments.index(after: $0)] : nil }
let root = URL(fileURLWithPath: arguments.first { !$0.hasPrefix("--") } ?? ".").standardizedFileURL
let plugins = root.appendingPathComponent("plugins")
let source = ProcessInfo.processInfo.environment["PLUGINS_SOURCE"] ?? "https://flarestackide.infinc.workers.dev/plugins"

func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

let publicKey: Curve25519.Signing.PublicKey? = {
    guard let text = try? String(contentsOf: root.appendingPathComponent("Sources/PluginTrust.swift"), encoding: .utf8),
          let range = text.range(of: #"publicKey = "([^"]+)""#, options: .regularExpression) else { return nil }
    let value = text[range].split(separator: "\"")[1]
    return Data(base64Encoded: String(value)).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
}()

func signed(_ data: Data, _ signature: Data?) -> Bool {
    guard let publicKey, let signature, let text = String(data: signature, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
    return publicKey.isValidSignature(raw, for: data)
}

func fetch(_ path: String) -> Data? {
    guard let url = URL(string: "\(source)/\(path)") else { return nil }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
    let done = DispatchSemaphore(value: 0)
    var result: Data?
    URLSession.shared.dataTask(with: request) { data, response, _ in
        if (response as? HTTPURLResponse)?.statusCode == 200 { result = data }
        done.signal()
    }.resume()
    done.wait()
    return result
}

func json(_ data: Data?) -> [String: Any]? { data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }

func newer(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) where (i < x.count ? x[i] : 0) != (i < y.count ? y[i] : 0) {
        return (i < x.count ? x[i] : 0) > (i < y.count ? y[i] : 0)
    }
    return false
}

let requiredArchs: Set<String> = ["arm64", "x86_64"]

func archs(_ url: URL) -> Set<String> {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
    process.arguments = ["-archs", url.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    guard (try? process.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return Set(String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init))
}

func missingArchs(_ url: URL) -> [String] { requiredArchs.subtracting(archs(url)).sorted() }

var problems = 0
var rows: [String] = []
func row(_ id: String, _ kind: String, _ issues: [String]) {
    problems += issues.isEmpty ? 0 : 1
    rows.append("\(issues.isEmpty ? "✓" : "✗") \(id.padding(toLength: 28, withPad: " ", startingAt: 0)) \(kind.padding(toLength: 6, withPad: " ", startingAt: 0)) \(issues.joined(separator: " / "))")
}

guard publicKey != nil else {
    print("✗ Sources/PluginTrust.swift の publicKey を読めません")
    exit(1)
}

let indexData = (try? Data(contentsOf: plugins.appendingPathComponent("index.json"))) ?? Data()
let index = ((try? JSONSerialization.jsonObject(with: indexData)) as? [[String: Any]]) ?? []
let listed = Dictionary(index.compactMap { entry in (entry["id"] as? String).map { ($0, entry) } }, uniquingKeysWith: { a, _ in a })
row("index.json", "", signed(indexData, try? Data(contentsOf: plugins.appendingPathComponent("index.sig"))) ? [] : ["index.sig が無効"])
let metaData = try? Data(contentsOf: plugins.appendingPathComponent("index.meta.json"))
var metaProblems: [String] = []
if let metaData {
    if !signed(metaData, try? Data(contentsOf: plugins.appendingPathComponent("index.meta.sig"))) { metaProblems.append("index.meta.sig が無効") }
    let meta = (try? JSONSerialization.jsonObject(with: metaData)) as? [String: Any]
    if meta?["indexSha256"] as? String != sha256(indexData) { metaProblems.append("index.meta.json が index.json と合わない（manifest.swift を実行）") }
} else {
    metaProblems.append("index.meta.json がない（manifest.swift を実行）")
}
row("index.meta.json", "", metaProblems)

let remoteIndex: [String: [String: Any]]? = offline ? nil : fetch("index.json")
    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }
    .map { Dictionary($0.compactMap { e in (e["id"] as? String).map { ($0, e) } }, uniquingKeysWith: { a, _ in a }) }
if !offline, remoteIndex == nil { print("! 公開中のカタログを取れないため、版の確認を飛ばします（\(source)）") }

let ids = ((try? FileManager.default.contentsOfDirectory(atPath: plugins.path)) ?? [])
    .filter { FileManager.default.fileExists(atPath: plugins.appendingPathComponent($0).appendingPathComponent("plugin.json").path) && (only == nil || $0 == only) }
    .sorted()

for id in ids {
    let folder = plugins.appendingPathComponent(id)
    let manifestData = (try? Data(contentsOf: folder.appendingPathComponent("plugin.json"))) ?? Data()
    guard let manifest = json(manifestData) else { row(id, "?", ["plugin.json を読めません"]); continue }
    let files = manifest["files"] as? [String] ?? []
    let hashes = manifest["hashes"] as? [String: String] ?? [:]
    let version = manifest["version"] as? String ?? "?"
    let binaries: Set<String> = ["plugin.dylib", "worker.dylib"]
    let kind = manifest["abi"] as? String == "c" ? "C" : files.contains("plugin.dylib") ? "Swift" : "JS"
    var issues: [String] = []

    if !signed(manifestData, try? Data(contentsOf: folder.appendingPathComponent("plugin.sig"))) { issues.append("plugin.sig が無効") }
    if listed[id] == nil { issues.append("index.json にない") } else if listed[id]?["version"] as? String != version { issues.append("index.json の版が違う") }
    if kind == "JS", FileManager.default.fileExists(atPath: folder.appendingPathComponent("plugin.dylib").path) { issues.append("JS なのに plugin.dylib がある") }
    for file in files where !(noBinaries && kind == "Swift" && binaries.contains(file)) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else { issues.append("\(file) がない"); continue }
        if hashes[file] != sha256(data) { issues.append("\(file) のハッシュが違う") }
        if binaries.contains(file), kind != "JS" {
            let missing = missingArchs(folder.appendingPathComponent(file))
            if !missing.isEmpty { issues.append("\(file) に \(missing.joined(separator: ", ")) がない") }
        }
    }

    if let remoteIndex {
        let published = remoteIndex[id]?["version"] as? String
        let remoteManifest = published == nil ? nil : json(fetch("\(id)/plugin.json"))
        let remoteHashes = remoteManifest?["hashes"] as? [String: String] ?? [:]
        if let published {
            let compared = noBinaries && kind == "Swift" ? remoteHashes.filter { !binaries.contains($0.key) } : remoteHashes
            let local = noBinaries && kind == "Swift" ? hashes.filter { !binaries.contains($0.key) } : hashes
            if compared != local {
                if remote {
                    issues.append("公開中のものと違う（v\(published)）")
                } else if !newer(version, than: published) {
                    issues.append("中身が変わったのに版が公開中の v\(published) から上がっていない")
                }
            }
            if remote {
                for file in files {
                    guard let data = fetch("\(id)/\(file)") else { issues.append("公開中の \(file) を取れない"); continue }
                    if sha256(data) != hashes[file] { issues.append("公開中の \(file) のハッシュが違う") }
                }
            }
        } else if remote {
            issues.append("未公開")
        }
    }
    row("\(id) v\(version)", kind, issues)
}

if !noBinaries, !noDmg {
    let version = ((try? String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8)) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #"^v"#, with: "", options: .regularExpression)
    for arch in requiredArchs.sorted() {
        let name = "FlareStackIDE-\(version)-\(arch).dmg"
        let dmg = root.appendingPathComponent(name)
        var issues: [String] = []
        if let data = try? Data(contentsOf: dmg, options: .mappedIfSafe) {
            if !signed(data, try? Data(contentsOf: dmg.appendingPathExtension("sig"))) { issues.append("\(name).sig が無効") }
        } else {
            issues.append("\(name) がない")
        }
        let executable = root.appendingPathComponent("build/\(arch)/FlareStackIDE.app/Contents/MacOS/FlareStackIDE")
        let xpc = root.appendingPathComponent("build/\(arch)/FlareStackIDE.app/Contents/XPCServices/FlareStackPluginHost.xpc/Contents/MacOS/FlareStackPluginHost")
        for (label, url) in [("本体", executable), ("XPC", xpc)] where archs(url) != [arch] {
            issues.append("\(label) が \(arch) ではない（\(archs(url).sorted().joined(separator: ",")))")
        }
        row(name, "dmg", issues)
    }
}

if remote, !noDmg {
    var issues: [String] = []
    var request = URLRequest(url: URL(string: "https://api.github.com/repos/infinc/FlareStackIDE/releases/latest")!, timeoutInterval: 20)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let done = DispatchSemaphore(value: 0)
    var body: Data?
    URLSession.shared.dataTask(with: request) { data, response, _ in
        if (response as? HTTPURLResponse)?.statusCode == 200 { body = data }
        done.signal()
    }.resume()
    done.wait()
    if let release = json(body), let assets = release["assets"] as? [[String: Any]] {
        let names = assets.compactMap { $0["name"] as? String }
        let dmgs = names.filter { $0.hasSuffix(".dmg") && !$0.hasSuffix("-debug.dmg") }
        for arch in requiredArchs.sorted() where !dmgs.contains(where: { $0.hasSuffix("-\(arch).dmg") }) {
            issues.append("-\(arch).dmg がない")
        }
        if let first = dmgs.first, dmgs.contains(where: { $0.hasSuffix("-x86_64.dmg") }), !first.hasSuffix("-arm64.dmg") {
            issues.append("先頭の dmg が \(first)（v1.4.0 以前の本体が拾うため arm64 を先に上げ直す）")
        }
        row("GitHub Releases \(release["tag_name"] as? String ?? "")", "dmg", issues)
    } else {
        row("GitHub Releases", "dmg", ["最新リリースを取れない"])
    }
}

func gitOutput(_ arguments: [String]) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", root.path] + arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
}

do {
    var issues: [String] = []
    let versionText = ((try? String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let architecture = (try? String(contentsOf: root.appendingPathComponent("ARCHITECTURE.md"), encoding: .utf8)) ?? ""
    if versionText.isEmpty {
        issues.append("VERSION を読めない")
    } else if let range = architecture.range(of: #"`VERSION`（現在 `([^`]+)`）"#, options: .regularExpression) {
        let written = architecture[range].split(separator: "`")[2]
        if written != versionText { issues.append("ARCHITECTURE.md の版が \(written)（VERSION は \(versionText)）") }
    } else {
        issues.append("ARCHITECTURE.md に VERSION の記述がない")
    }
    if let status = gitOutput(["status", "--porcelain", "--", "Sources", "plugins", "tools", "Worker", "PluginKit", "site", "Tests", "VERSION", "build.sh"]) {
        func modified(_ path: String) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(path).path))?[.modificationDate] as? Date
        }
        let paths = status.split(separator: "\n").map { String($0.dropFirst(3)) }.filter { ["swift", "js", "sh", "html", "css"].contains(($0 as NSString).pathExtension) }
        let newest = paths.compactMap(modified).max()
        if let newest, let documented = modified("ARCHITECTURE.md"), documented < newest {
            issues.append("コードの変更（\(paths.count) 件）より ARCHITECTURE.md が古い")
        }
    }
    if only == nil { row("ARCHITECTURE.md", "", issues) }
}

print(rows.joined(separator: "\n"))
print(problems == 0 ? "release-check: \(ids.count) 個すべて問題なし" : "release-check: \(problems) 件の問題")
exit(problems == 0 ? 0 : 1)
