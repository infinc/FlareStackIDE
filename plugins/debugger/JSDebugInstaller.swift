import CryptoKit
import Foundation
@testable import FlareStackIDE

struct JSDebugRelease: Decodable {
    let version: String
    let file: String
    let sha256: String
    let size: Int
    let urls: [String]
}

enum JSDebugInstaller {
    private static var waiting: [(Result<String, Error>) -> Void] = []

    static var release: JSDebugRelease? {
        let url = PluginStore.folder(DebuggerPlugin.pluginID).appendingPathComponent("js-debug.json")
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(JSDebugRelease.self, from: $0) }
    }

    static func folder(_ release: JSDebugRelease) -> URL {
        PluginStore.directory.deletingLastPathComponent().appendingPathComponent("Tools/js-debug-\(release.version)")
    }

    static func server(_ release: JSDebugRelease) -> String? {
        let path = folder(release).appendingPathComponent("js-debug/src/dapDebugServer.js").path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    static var installed: String? { release.flatMap(server) }

    static func ensure(_ completion: @escaping (Result<String, Error>) -> Void) {
        guard let release else { return completion(.failure(DebugError.message("js-debug.json がありません。Debugger を入れ直してください"))) }
        if let path = server(release) { return completion(.success(path)) }
        waiting.append(completion)
        guard waiting.count == 1 else { return }
        let mirror = PluginStore.source.appendingPathComponent("\(DebuggerPlugin.pluginID)/assets/\(release.file)")
        let candidates = [mirror] + release.urls.compactMap(URL.init(string:))
        download(candidates, release: release) { result in
            let callbacks = waiting
            waiting = []
            callbacks.forEach { $0(result) }
        }
    }

    private static func download(_ urls: [URL], release: JSDebugRelease, completion: @escaping (Result<String, Error>) -> Void) {
        guard let url = urls.first else {
            return DispatchQueue.main.async { completion(.failure(DebugError.message("js-debug を取得できませんでした。ネットワークを確かめてください"))) }
        }
        URLSession.shared.downloadTask(with: url) { location, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let location, status == 200, let data = try? Data(contentsOf: location), data.count == release.size,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == release.sha256.lowercased() else {
                return download(Array(urls.dropFirst()), release: release, completion: completion)
            }
            let result = extract(data, release: release)
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    private static func extract(_ data: Data, release: JSDebugRelease) -> Result<String, Error> {
        let fm = FileManager.default
        let target = folder(release)
        let staging = target.deletingLastPathComponent().appendingPathComponent(".staging-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }
            let archive = staging.appendingPathComponent(release.file)
            try data.write(to: archive)
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["-xzf", archive.path, "-C", staging.path, "--no-same-owner", "js-debug"]
            try tar.run()
            tar.waitUntilExit()
            guard tar.terminationStatus == 0 else { throw DebugError.message("js-debug を展開できませんでした") }
            try? fm.removeItem(at: archive)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: staging, to: target)
            guard let path = server(release) else { throw DebugError.message("dapDebugServer.js が見つかりません") }
            return .success(path)
        } catch {
            return .failure(error)
        }
    }
}
