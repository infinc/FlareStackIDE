import Foundation

enum DevBuilder {
    struct Diagnostic: Equatable {
        let file: String
        let line: Int
        let error: Bool
        let message: String
    }

    struct Output {
        let folder: URL
        let digest: String
        let native: Bool
    }

    struct Failure: Error {
        let message: String
        var diagnostics: [Diagnostic] = []
        var log = ""
    }

    static func hasTools() -> Bool { (try? run("/usr/bin/xcode-select", ["-p"]))?.status == 0 }

    static func build(_ source: URL, kit: URL) throws -> Output {
        let fm = FileManager.default
        let (files, collected) = PluginLint.collect(source)
        if let issue = collected.first { throw Failure(message: "\(issue.file): \(issue.message)") }
        guard let data = files.first(where: { $0.path == "plugin.json" })?.data, let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure(message: "plugin.json がないか、JSON の形式が正しくありません")
        }
        let report = PluginLint.check(files)
        let blocking = report.errors.filter { $0.file.hasSuffix(".swift") }
        if !blocking.isEmpty {
            throw Failure(message: "ビルドの前に直すところがあります", diagnostics: blocking.map {
                Diagnostic(file: source.appendingPathComponent($0.file).path, line: $0.line, error: true, message: $0.message)
            })
        }

        var text = String(decoding: data, as: UTF8.self)
        if report.native {
            let updated = PluginLint.settingHostAPI(text, report.requirement?.version ?? 1)
            if updated != text {
                try Data(updated.utf8).write(to: source.appendingPathComponent("plugin.json"), options: .atomic)
                text = updated
            }
        }

        let staging = fm.temporaryDirectory.appendingPathComponent("plugin-dev-\(UUID().uuidString)")
        let built = staging.appendingPathComponent("built")
        do {
            try fm.createDirectory(at: built, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: built.appendingPathComponent("plugin.json"))
            for path in manifest["files"] as? [String] ?? ["main.js"] where path != "plugin.dylib" {
                guard PluginLint.pathIssue(path) == nil, let file = files.first(where: { $0.path == path }) else { throw Failure(message: "files の \(path) がありません") }
                let target = built.appendingPathComponent(path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.data.write(to: target)
            }
            if report.native {
                let sources = files.filter { $0.path.hasSuffix(".swift") }.map { source.appendingPathComponent($0.path) }
                try compile(sources, id: report.id, hostAPI: report.requirement?.version ?? 1, kit: kit, staging: staging,
                            output: built.appendingPathComponent("plugin.dylib"))
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return Output(folder: built, digest: PluginLint.digest(PluginLint.collect(source).files), native: report.native)
    }

    static func discard(_ output: Output) { try? FileManager.default.removeItem(at: output.folder.deletingLastPathComponent()) }

    private static func compile(_ sources: [URL], id: String, hostAPI: Int, kit: URL, staging: URL, output: URL) throws {
        guard hasTools() else {
            throw Failure(message: "C API のプラグインを作るには Command Line Tools が必要です。ターミナルで xcode-select --install を実行してください")
        }
        var inputs = sources
        for name in hostAPI >= 6 ? ["FlareStackHost", "FlareStackHost6"] : ["FlareStackHost"] {
            let copy = staging.appendingPathComponent("Kit-\(name).swift")
            try FileManager.default.copyItem(at: kit.appendingPathComponent("\(name).swift.txt"), to: copy)
            inputs.append(copy)
        }
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        let module = "FSDev_" + id.replacingOccurrences(of: "-", with: "_") + "_" + UUID().uuidString.prefix(8)
        let result = try run("/usr/bin/xcrun", ["swiftc", "-target", "\(arch)-apple-macos13", "-Onone", "-wmo", "-emit-library", "-no-color-diagnostics",
                                                "-module-name", module] + inputs.map(\.path) + ["-o", output.path])
        guard result.status == 0 else {
            throw Failure(message: "コンパイルできませんでした。前の版を使い続けます", diagnostics: diagnostics(result.output), log: result.output)
        }
    }

    static func diagnostics(_ output: String) -> [Diagnostic] {
        let regex = try! NSRegularExpression(pattern: #"^(/.+?):(\d+):\d+: (error|warning): (.+)$"#, options: .anchorsMatchLines)
        let text = output as NSString
        var found: [Diagnostic] = []
        for match in regex.matches(in: output, range: NSRange(location: 0, length: text.length)) {
            let item = Diagnostic(file: text.substring(with: match.range(at: 1)), line: Int(text.substring(with: match.range(at: 2))) ?? 1,
                                  error: text.substring(with: match.range(at: 3)) == "error", message: text.substring(with: match.range(at: 4)))
            if !found.contains(item) { found.append(item) }
        }
        return found
    }

    private static func run(_ path: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
