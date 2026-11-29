import CryptoKit
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let remote = arguments.contains("--remote")
let offline = arguments.contains("--offline")
let noBinaries = arguments.contains("--no-binaries")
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

let remoteIndex: [String: [String: Any]]? = offline ? nil : fetch("index.json")
    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }
    .map { Dictionary($0.compactMap { e in (e["id"] as? String).map { ($0, e) } }, uniquingKeysWith: { a, _ in a }) }
if !offline, remoteIndex == nil { print("! 公開中のカタログを取れないため、版の確認を飛ばします（\(source)）") }

let ids = ((try? FileManager.default.contentsOfDirectory(atPath: plugins.path)) ?? [])
    .filter { FileManager.default.fileExists(atPath: plugins.appendingPathComponent($0).appendingPathComponent("plugin.json").path) }
    .sorted()

for id in ids {
    let folder = plugins.appendingPathComponent(id)
    let manifestData = (try? Data(contentsOf: folder.appendingPathComponent("plugin.json"))) ?? Data()
    guard let manifest = json(manifestData) else { row(id, "?", ["plugin.json を読めません"]); continue }
    let files = manifest["files"] as? [String] ?? []
    let hashes = manifest["hashes"] as? [String: String] ?? [:]
    let version = manifest["version"] as? String ?? "?"
    let kind = manifest["abi"] as? String == "c" ? "C" : files.contains("plugin.dylib") ? "Swift" : "JS"
    var issues: [String] = []

    if !signed(manifestData, try? Data(contentsOf: folder.appendingPathComponent("plugin.sig"))) { issues.append("plugin.sig が無効") }
    if listed[id] == nil { issues.append("index.json にない") } else if listed[id]?["version"] as? String != version { issues.append("index.json の版が違う") }
    if kind == "JS", FileManager.default.fileExists(atPath: folder.appendingPathComponent("plugin.dylib").path) { issues.append("JS なのに plugin.dylib がある") }
    for file in files where !(noBinaries && kind == "Swift" && file == "plugin.dylib") {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else { issues.append("\(file) がない"); continue }
        if hashes[file] != sha256(data) { issues.append("\(file) のハッシュが違う") }
    }

    if let remoteIndex {
        let published = remoteIndex[id]?["version"] as? String
        let remoteManifest = published == nil ? nil : json(fetch("\(id)/plugin.json"))
        let remoteHashes = remoteManifest?["hashes"] as? [String: String] ?? [:]
        if let published {
            let compared = noBinaries && kind == "Swift" ? remoteHashes.filter { $0.key != "plugin.dylib" } : remoteHashes
            let local = noBinaries && kind == "Swift" ? hashes.filter { $0.key != "plugin.dylib" } : hashes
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

print(rows.joined(separator: "\n"))
print(problems == 0 ? "release-check: \(ids.count) 個すべて問題なし" : "release-check: \(problems) 件の問題")
exit(problems == 0 ? 0 : 1)
