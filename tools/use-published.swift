import CryptoKit
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let root = URL(fileURLWithPath: arguments.first { !$0.hasPrefix("--") } ?? ".").standardizedFileURL
let plugins = root.appendingPathComponent("plugins")
let source = ProcessInfo.processInfo.environment["PLUGINS_SOURCE"] ?? "https://flarestackide.infinc.workers.dev/plugins"
let binaries: Set<String> = ["plugin.dylib", "worker.dylib"]

func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

func fetch(_ path: String) -> Data? {
    guard let url = URL(string: "\(source)/\(path)") else { return nil }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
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

guard let indexData = fetch("index.json"),
      let remoteIndex = (try? JSONSerialization.jsonObject(with: indexData)) as? [[String: Any]] else {
    print("✗ 公開中の index.json を取れません（\(source)）")
    exit(1)
}
let published = Dictionary(remoteIndex.compactMap { e in (e["id"] as? String).map { ($0, e["version"] as? String ?? "") } }, uniquingKeysWith: { a, _ in a })

let ids = ((try? FileManager.default.contentsOfDirectory(atPath: plugins.path)) ?? []).sorted()
var reused: [String] = []
var rebuilt: [String] = []
var failed = false

for id in ids {
    let folder = plugins.appendingPathComponent(id)
    guard let manifestData = try? Data(contentsOf: folder.appendingPathComponent("plugin.json")),
          let manifest = json(manifestData) else { continue }
    let files = manifest["files"] as? [String] ?? []
    let version = manifest["version"] as? String ?? ""
    guard files.contains(where: binaries.contains) else { continue }
    guard published[id] == version else { rebuilt.append("\(id) v\(version)"); continue }

    guard let remoteManifestData = fetch("\(id)/plugin.json"), let remoteManifest = json(remoteManifestData),
          let remoteSig = fetch("\(id)/plugin.sig") else {
        print("✗ \(id): 公開中の plugin.json / plugin.sig を取れません")
        failed = true
        continue
    }
    let local = (manifest["hashes"] as? [String: String] ?? [:]).filter { !binaries.contains($0.key) }
    let remoteHashes = remoteManifest["hashes"] as? [String: String] ?? [:]
    let remote = remoteHashes.filter { !binaries.contains($0.key) }
    guard local == remote, manifest["apiVersion"] as? Int == remoteManifest["apiVersion"] as? Int else {
        rebuilt.append("\(id) v\(version)（中身が公開中と違う）")
        continue
    }

    var downloads: [String: Data] = [:]
    for file in files where binaries.contains(file) {
        guard let data = fetch("\(id)/\(file)"), sha256(data) == remoteHashes[file] else {
            print("✗ \(id): 公開中の \(file) を取れないか、ハッシュが合いません")
            failed = true
            break
        }
        downloads[file] = data
    }
    guard downloads.count == files.filter(binaries.contains).count else { continue }
    for (file, data) in downloads { try! data.write(to: folder.appendingPathComponent(file)) }
    try! remoteManifestData.write(to: folder.appendingPathComponent("plugin.json"))
    try! remoteSig.write(to: folder.appendingPathComponent("plugin.sig"))
    reused.append(id)
}

print("use-published: 公開中のものを使う \(reused.count) 個 / 今回のビルドを使う \(rebuilt.count) 個")
for item in rebuilt { print("  ビルド: \(item)") }
exit(failed ? 1 : 0)
