import Foundation
import JavaScriptCore

final class ScanEngine {
    private let context = JSContext()!
    private let checker: JSValue?
    private let diagnose: JSValue?
    private let parse: JSValue?

    init?(script: String, sourceURL: URL) {
        let exists: @convention(block) (String, String) -> Bool = { path, dir in
            FileManager.default.fileExists(atPath: URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: dir, isDirectory: true)).path)
        }
        context.setObject(exists, forKeyedSubscript: "fileExists" as NSString)
        context.evaluateScript(script, withSourceURL: sourceURL)
        guard context.exception == nil else { return nil }
        let fn = { [context] (name: String) in context.objectForKeyedSubscript(name).flatMap { $0.isObject ? $0 : nil } }
        checker = fn("checker")
        diagnose = fn("diagnose")
        parse = fn("parse")
    }

    convenience init?(folder: URL) {
        let file = folder.appendingPathComponent("main.js")
        guard let script = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        self.init(script: script, sourceURL: file)
    }

    private func items(_ value: JSValue?) -> [[String: Any]] {
        guard context.exception == nil else { context.exception = nil; return [] }
        return value?.toArray() as? [[String: Any]] ?? []
    }

    func scan(text: String, path: String, external: Bool) -> [[String: Any]] {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased(), name = url.lastPathComponent.lowercased()
        context.exception = nil
        let local = items(diagnose?.call(withArguments: [text, ext, name, url.deletingLastPathComponent().path]))
        let spec = external ? nil : checker?.call(withArguments: [ext, name]).flatMap { $0.isObject ? $0.toDictionary() : nil }
        guard let args = spec?["args"] as? [String], !args.isEmpty else { return local }
        let format = spec?["format"] as? String ?? "gcc"
        let output = Self.run(args, text: text, url: url)
        return local + (output.map { items(parse?.call(withArguments: [$0, format, url.lastPathComponent])) } ?? [])
    }

    private static let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:"
        + (ProcessInfo.processInfo.environment["PATH"] ?? "")
        + ":" + NSHomeDirectory() + "/Library/Application Support/FlareStackIDE/Tools/bin"

    static func run(_ args: [String], text: String, url: URL) -> String? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("FlareStackIDE-scan-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent(url.lastPathComponent)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try text.write(to: file, atomically: false, encoding: .utf8)
        } catch { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = args.map {
            $0.replacingOccurrences(of: "$FILE", with: file.path)
                .replacingOccurrences(of: "$DIR", with: url.deletingLastPathComponent().path)
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath
        env["LANG"] = "en_US.UTF-8"
        process.environment = env
        process.currentDirectoryURL = url.deletingLastPathComponent()
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        guard process.terminationStatus != 127, process.terminationReason == .exit else { return nil }
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: file.path, with: url.path)
    }
}
