import CryptoKit
import Foundation

final class ToolToken {
    private let lock = NSLock()
    private var cancelled = false
    private var handler: (() -> Void)?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func onCancel(_ body: (() -> Void)?) {
        lock.lock()
        handler = body
        let now = cancelled
        lock.unlock()
        if now { body?() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let body = handler
        lock.unlock()
        body?()
    }

    func check() throws {
        if isCancelled { throw ToolError("キャンセルしました") }
    }
}

enum ToolProcess {
    @discardableResult
    static func run(_ executable: String, _ arguments: [String], directory: URL? = nil, environment: [String: String]? = nil,
                    output: URL? = nil, log: URL? = nil, token: ToolToken) throws -> String {
        try token.check()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        if let output {
            guard FileManager.default.createFile(atPath: output.path, contents: nil) else { throw ToolError("ファイルを作れませんでした") }
            process.standardOutput = try FileHandle(forWritingTo: output)
            process.standardError = pipe
        } else {
            process.standardOutput = pipe
            process.standardError = pipe
        }
        try process.run()
        token.onCancel { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        token.onCancel(nil)
        let text = String(decoding: data, as: UTF8.self)
        if let log { try? data.write(to: log) }
        try token.check()
        guard process.terminationStatus == 0 else {
            throw ToolError("\((executable as NSString).lastPathComponent) が失敗しました\n\(text.split(separator: "\n").suffix(5).joined(separator: "\n"))")
        }
        return text
    }
}

struct ToolInstaller {
    let root: URL
    let resources: URL

    func version(_ id: String, _ version: String) -> URL { root.appendingPathComponent("\(id)/\(version)") }

    func log(_ id: String) -> URL { root.appendingPathComponent("logs/\(id).log") }

    func install(_ spec: ToolSpec, installed: [String: ToolRecord], token: ToolToken, progress: @escaping (Double?) -> Void) throws {
        let fm = FileManager.default
        let staging = root.appendingPathComponent(".staging/\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        let content = staging.appendingPathComponent("content")
        try fm.createDirectory(at: content, withIntermediateDirectories: true)
        try fm.createDirectory(at: log(spec.id).deletingLastPathComponent(), withIntermediateDirectories: true)
        var goVersion: String?
        switch spec.format {
        case "npm":
            try npm(spec, into: content, staging: staging, installed: installed, token: token)
        case "go":
            goVersion = try go(spec, into: content, installed: installed, token: token)
        default:
            guard let download = spec.download, let url = URL(string: download.url) else { throw ToolError("この Mac 向けの配布がありません") }
            let archive = staging.appendingPathComponent("download")
            try fetch(url, to: archive, token: token, progress: progress)
            try Self.verify(archive, size: download.size, sha256: download.sha256)
            progress(nil)
            try ToolArchive.extract(archive, format: spec.format, into: content, strip: spec.strip ?? 0, gzName: spec.id, token: token)
        }
        progress(nil)
        for path in spec.bin.values {
            let file = content.appendingPathComponent(path)
            guard fm.fileExists(atPath: file.path) else { throw ToolError("\(path) がありません") }
            if !fm.isExecutableFile(atPath: file.path) {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.resolvingSymlinksInPath().path)
            }
        }
        let record = ToolRecord(id: spec.id, version: spec.version, bin: spec.bin, requires: spec.requires ?? [], goVersion: goVersion)
        try JSONEncoder().encode(record).write(to: content.appendingPathComponent(ToolRecord.file))
        try token.check()
        try activate(content, at: version(spec.id, spec.version), staging: staging)
    }

    private func activate(_ content: URL, at target: URL, staging: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = staging.appendingPathComponent("old")
        let replacing = fm.fileExists(atPath: target.path)
        if replacing { try fm.moveItem(at: target, to: old) }
        do {
            try fm.moveItem(at: content, to: target)
        } catch {
            if replacing { try? fm.moveItem(at: old, to: target) }
            throw error
        }
    }

    static func verify(_ file: URL, size: Int, sha256: String) throws {
        let actual = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? -1
        guard actual == size else { throw ToolError("ダウンロードしたファイルの大きさが違います") }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while try autoreleasepool(invoking: {
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        guard hasher.finalize().map({ String(format: "%02x", $0) }).joined() == sha256.lowercased() else {
            throw ToolError("ダウンロードしたファイルの SHA-256 が違います")
        }
    }

    private func fetch(_ url: URL, to destination: URL, token: ToolToken, progress: @escaping (Double?) -> Void) throws {
        if url.isFileURL { return try FileManager.default.copyItem(at: url, to: destination) }
        guard url.scheme == "https" else { throw ToolError("https でない配布元は使えません") }
        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        let task = URLSession.shared.downloadTask(with: url) { location, response, error in
            defer { done.signal() }
            guard let location, (response as? HTTPURLResponse)?.statusCode == 200 else {
                failure = error ?? ToolError("ダウンロードできませんでした。ネットワークを確かめてください")
                return
            }
            do { try FileManager.default.moveItem(at: location, to: destination) } catch { failure = error }
        }
        token.onCancel { task.cancel() }
        task.resume()
        while done.wait(timeout: .now() + 0.25) == .timedOut { progress(task.progress.fractionCompleted) }
        token.onCancel(nil)
        try token.check()
        if let failure { throw failure }
    }

    private func npm(_ spec: ToolSpec, into content: URL, staging: URL, installed: [String: ToolRecord], token: ToolToken) throws {
        guard let name = spec.npm, let node = installed["node"] else { throw ToolError("Node.js が必要です") }
        let fm = FileManager.default
        for file in ["package.json", "package-lock.json"] {
            try fm.copyItem(at: resources.appendingPathComponent("npm/\(name)/\(file)"), to: content.appendingPathComponent(file))
        }
        let folder = version("node", node.version)
        let executable = folder.appendingPathComponent("bin/node").path
        let environment = ["PATH": "\(folder.appendingPathComponent("bin").path):/usr/bin:/bin", "HOME": staging.path]
        try ToolProcess.run(executable, [folder.appendingPathComponent("lib/node_modules/npm/bin/npm-cli.js").path,
                                         "ci", "--ignore-scripts", "--omit=optional", "--no-audit", "--no-fund",
                                         "--cache", root.appendingPathComponent(".npm-cache").path,
                                         "--userconfig", staging.appendingPathComponent("user.npmrc").path,
                                         "--globalconfig", staging.appendingPathComponent("global.npmrc").path,
                                         "--registry", "https://registry.npmjs.org/"],
                            directory: content, environment: environment, log: log(spec.id), token: token)
        try ToolArchive.verify(content)
    }

    private func go(_ spec: ToolSpec, into content: URL, installed: [String: ToolRecord], token: ToolToken) throws -> String {
        guard let module = spec.module, let go = installed["go"] else { throw ToolError("Go が必要です") }
        let executable = version("go", go.version).appendingPathComponent("bin/go").path
        let cache = root.appendingPathComponent(".go")
        var environment = ProcessInfo.processInfo.environment.filter { ["HOME", "TMPDIR", "USER"].contains($0.key) }
        environment.merge(["PATH": "/usr/bin:/bin", "GOTOOLCHAIN": "local", "GOENV": "off", "GOFLAGS": "-modcacherw",
                           "GOBIN": content.appendingPathComponent("bin").path, "GOPATH": cache.path,
                           "GOCACHE": cache.appendingPathComponent("build").path,
                           "GOPROXY": "https://proxy.golang.org", "GOSUMDB": "sum.golang.org"]) { _, new in new }
        try ToolProcess.run(executable, ["install", module], directory: content, environment: environment, log: log(spec.id), token: token)
        return go.version
    }
}
