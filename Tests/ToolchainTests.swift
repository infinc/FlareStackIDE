import CryptoKit
import Foundation

private func wait(_ start: (@escaping (Error?) -> Void) -> Void) -> Error? {
    var finished = false
    var result: Error?
    start { result = $0; finished = true }
    let limit = Date().addingTimeInterval(20)
    while !finished, Date() < limit { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    return finished ? result : ToolError("時間切れ")
}

private func shell(_ command: String, in folder: URL) throws {
    try ToolProcess.run("/bin/sh", ["-c", command], directory: folder, token: ToolToken())
}

private func archive(_ name: String, files: [String: String], in folder: URL, extra: String = "") throws -> ToolDownload {
    let source = folder.appendingPathComponent("src-\(name)-\(UUID().uuidString)")
    for (path, body) in files {
        let file = source.appendingPathComponent("top/\(path)")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    if !extra.isEmpty { try shell(extra, in: source.appendingPathComponent("top")) }
    let output = folder.appendingPathComponent("\(name)-\(UUID().uuidString).tar.gz")
    try shell("/usr/bin/tar -czf '\(output.path)' top", in: source)
    let data = try Data(contentsOf: output)
    return ToolDownload(url: output.absoluteString, size: data.count,
                        sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
}

private func spec(_ id: String, _ version: String, _ download: ToolDownload, requires: [String] = [], server: String? = nil) -> ToolSpec {
    ToolSpec(id: id, name: id, kind: server == nil ? "runtime" : "server", server: server, version: version, source: "test",
             format: "tar.gz", strip: 1, requires: requires, bin: [id: "bin/\(id)"], arch: [ToolSpec.currentArch: download],
             launch: ToolLaunch(bin: id, args: ["--stdio"]))
}

func toolchainTests(root projectRoot: URL) {
    suite("ツールチェーンの展開") {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        check(ToolArchive.isSafeName("a/b"), "普通の名前")
        check(!ToolArchive.isSafeName("../a"), "親を指す名前")
        check(!ToolArchive.isSafeName("a/../../b"), "途中の ..")
        check(!ToolArchive.isSafeName("/etc/x"), "絶対パス")
        check((try? ToolArchive.check(names: ["a"], types: ["crw- x"])) == nil, "デバイスファイルを拒否")

        let inside = try archive("inside", files: ["bin/tool": "x"], in: folder, extra: "ln -s tool bin/alias")
        let outside = try archive("outside", files: ["bin/tool": "x"], in: folder, extra: "ln -s ../../../escape bin/alias")
        let absolute = try archive("absolute", files: ["bin/tool": "x"], in: folder, extra: "ln -s /etc/hosts bin/alias")
        func extract(_ download: ToolDownload, _ limits: ToolArchive.Limits = ToolArchive.Limits()) -> Bool {
            let target = folder.appendingPathComponent("out-\(UUID().uuidString)/content")
            return (try? ToolArchive.extract(URL(string: download.url)!, format: "tar.gz", into: target, strip: 1,
                                             token: ToolToken(), limits: limits)) != nil
        }
        check(extract(inside), "内側のリンクは許す")
        check(!extract(outside), "外を指すリンク")
        check(!extract(absolute), "絶対パスのリンク")
        check(!extract(inside, ToolArchive.Limits(files: 1, bytes: 100)), "ファイル数の上限")
    }

    suite("ツールチェーンの導入と削除") {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = folder.appendingPathComponent("Tools")
        let base = try archive("base", files: ["bin/base": "#!/bin/sh\n"], in: folder)
        let user = try archive("user", files: ["bin/user": "#!/bin/sh\n"], in: folder)
        let registry = ToolRegistry(tools: [spec("base", "1.0", base), spec("user", "1.0", user, requires: ["base"], server: "lang")])
        let manager = ToolManager(root: tools, registry: registry, resources: folder)
        func staging() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: tools.appendingPathComponent(".staging").path))?.count ?? 0 }

        let wrongHash = ToolDownload(url: base.url, size: base.size, sha256: String(repeating: "0", count: 64))
        manager.reload(ToolRegistry(tools: [spec("base", "1.0", wrongHash)]))
        check(wait { manager.install("base", completion: $0) } != nil, "ハッシュ不一致")
        manager.reload(ToolRegistry(tools: [spec("base", "1.0", ToolDownload(url: base.url, size: 1, sha256: base.sha256))]))
        check(wait { manager.install("base", completion: $0) } != nil, "大きさ不一致")
        let broken = folder.appendingPathComponent("broken.tar.gz")
        try "not an archive".write(to: broken, atomically: true, encoding: .utf8)
        let brokenData = try Data(contentsOf: broken)
        manager.reload(ToolRegistry(tools: [spec("base", "1.0", ToolDownload(url: broken.absoluteString, size: brokenData.count,
            sha256: SHA256.hash(data: brokenData).map { String(format: "%02x", $0) }.joined()))]))
        check(wait { manager.install("base", completion: $0) } != nil, "展開の失敗")
        check(staging(), 0, "staging を残さない")
        check(manager.records().isEmpty, "失敗したものは入らない")

        manager.reload(registry)
        var second: Error?
        check(wait { done in
            manager.install("user", completion: done)
            manager.install("user") { second = $0 }
        } == nil, "依存ごと入る")
        check(second != nil, "二重インストールを拒否")
        check(manager.records().keys.sorted(), ["base", "user"])
        check(manager.state("user"), .installed("1.0"))
        check(manager.command(server: "lang")?.last, "--stdio")
        let link = manager.binFolder.appendingPathComponent("user")
        check(FileManager.default.isExecutableFile(atPath: link.path), "リンク")

        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/nowhere")
        manager.repair()
        check(FileManager.default.isExecutableFile(atPath: link.path), "壊れたリンクの作り直し")

        check(wait { manager.uninstall("base", completion: $0) } != nil, "使われている依存は削除しない")

        manager.reload(ToolRegistry(tools: [spec("base", "1.0", base), spec("user", "2.0", wrongHash, requires: ["base"], server: "lang")]))
        check(manager.state("user"), .outdated("1.0"))
        check(wait { manager.install("user", completion: $0) } != nil, "更新の失敗")
        check(manager.records()["user"]?.version, "1.0", "旧版を維持")
        check(FileManager.default.isExecutableFile(atPath: link.path), "旧版のリンクを維持")

        manager.reload(registry)
        manager.stopUsers = { _, done in done(false) }
        check(wait { manager.uninstall("user", completion: $0) } != nil, "停止できなければ削除しない")
        check(manager.records()["user"] != nil, "残っている")

        var blocked = false
        manager.stopUsers = { _, done in
            blocked = manager.isChanging("user")
            done(true)
        }
        let external = folder.appendingPathComponent("external/user")
        try FileManager.default.createDirectory(at: external.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: external, atomically: true, encoding: .utf8)
        check(ToolDetector.external(["user"], excluding: tools) { _ in external.path }, external.path)
        check(ToolDetector.external(["user"], excluding: tools) { _ in link.path }, nil, "管理対象は外部扱いしない")
        check(wait { manager.uninstall("user", completion: $0) } == nil, "削除")
        check(blocked, "削除中は起動を拒否できる")
        check(manager.records()["user"] == nil, "記録が消える")
        check(!FileManager.default.fileExists(atPath: tools.appendingPathComponent("user").path), "フォルダが消える")
        check((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil, "リンクが消える")
        check(FileManager.default.fileExists(atPath: external.path), "利用者のものは消さない")
    }

    suite("ツールチェーンの npm 導入") {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = "#!/bin/sh\nmkdir -p node_modules/pkg\nprintf '#!/usr/bin/env node\\n' > node_modules/pkg/cli.js\n"
        let node = try archive("node", files: ["bin/node": fake, "lib/node_modules/npm/bin/npm-cli.js": ""], in: folder)
        let resources = folder.appendingPathComponent("plugin")
        let npm = resources.appendingPathComponent("npm/pkg")
        try FileManager.default.createDirectory(at: npm, withIntermediateDirectories: true)
        for file in ["package.json", "package-lock.json"] { try "{}".write(to: npm.appendingPathComponent(file), atomically: true, encoding: .utf8) }
        let server = ToolSpec(id: "server", name: "server", kind: "server", server: "lang", version: "1", source: "test", format: "npm",
                              npm: "pkg", requires: ["node"], bin: ["server": "node_modules/pkg/cli.js"],
                              launch: ToolLaunch(bin: "server", args: ["--stdio"], runner: "node"))
        let manager = ToolManager(root: folder.appendingPathComponent("Tools"), registry: ToolRegistry(tools: [spec("node", "24.0.0", node), server]),
                                  resources: resources)
        check(wait { manager.install("server", completion: $0) } == nil, "Node と一緒に入る")
        let command = manager.command(server: "lang") ?? []
        check(command.count, 3)
        check(command.first?.hasSuffix("node/24.0.0/bin/node") == true, "管理対象の Node を絶対パスで使う")
    }

    suite("ツールチェーンの一覧") {
        let plugin = projectRoot.appendingPathComponent("plugins/lsp-client")
        let registry = ToolRegistry.load(plugin.appendingPathComponent("toolchains.json"))
        check(registry.tools.count, 8)
        for tool in registry.tools {
            check((try? ToolDependency.order(tool.id, registry: registry)) != nil, "\(tool.id) の依存")
            for download in (tool.arch ?? [:]).values {
                check(download.sha256.count, 64, "\(tool.id) のハッシュ")
                check(download.url.hasPrefix("https://"), "\(tool.id) の URL")
            }
            if let name = tool.npm {
                for file in ["package.json", "package-lock.json"] {
                    check(FileManager.default.fileExists(atPath: plugin.appendingPathComponent("npm/\(name)/\(file)").path), "\(name) の \(file)")
                }
            }
        }
        check(ToolDependency.satisfies("24.24.0", minimum: "22.22.2"), "Node の版")
        check(!ToolDependency.satisfies("9.0.0", minimum: "22.22.2"), "古い Node")
    }
}
