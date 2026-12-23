import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let plugin = root.appendingPathComponent("plugins/lsp-client")
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fs-toolchains-\(UUID().uuidString)")
let registry = ToolRegistry.load(plugin.appendingPathComponent("toolchains.json"))
let manager = ToolManager(root: folder.appendingPathComponent("Tools"), registry: registry, resources: plugin)
let wanted = CommandLine.arguments.count > 2 ? Array(CommandLine.arguments.dropFirst(2)) : registry.tools.map(\.id)
var failed = 0

func wait(_ start: (@escaping (Error?) -> Void) -> Void) -> Error? {
    var finished = false
    var result: Error?
    start { result = $0; finished = true }
    while !finished { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    return result
}

func report(_ label: String, _ body: () throws -> String) {
    do { print("✓ \(label) \(try body().split(separator: "\n").first ?? "")") } catch {
        failed += 1
        print("✗ \(label) \(error.localizedDescription)")
    }
}

func environment() -> [String: String] {
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = manager.binFolder.path + ":/usr/bin:/bin"
    return environment
}

func initialize(_ command: [String]) throws -> String {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: command[0])
    process.arguments = Array(command.dropFirst())
    process.environment = environment()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { process.terminate() }
    let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                                          "params": ["processId": NSNull(), "rootUri": folder.absoluteString, "capabilities": [String: Any]()]])
    input.fileHandleForWriting.write(Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body)
    var received = Data()
    let done = DispatchSemaphore(value: 0)
    output.fileHandleForReading.readabilityHandler = { handle in
        received.append(handle.availableData)
        if String(decoding: received, as: UTF8.self).contains("\"capabilities\"") {
            handle.readabilityHandler = nil
            done.signal()
        }
    }
    guard done.wait(timeout: .now() + 30) == .success else { throw ToolError("initialize の応答がありません") }
    return "initialize に応答"
}

for id in wanted {
    report("\(id) の導入") {
        if let error = wait({ manager.install(id, completion: $0) }) { throw error }
        return registry.tool(id)?.version ?? ""
    }
    guard let spec = registry.tool(id), let record = manager.records()[id] else { continue }
    let main = spec.launch?.bin ?? (id == "python" ? "python3" : id)
    guard let relative = record.bin[main] else { continue }
    let file = manager.folder(record).appendingPathComponent(relative).path
    if spec.format != "npm" {
        report("\(id) の署名") {
            try ToolProcess.run("/usr/bin/codesign", ["--verify", "--verbose=1", URL(fileURLWithPath: file).resolvingSymlinksInPath().path], token: ToolToken())
        }
    }
    if let command = manager.command(server: spec.server ?? "") {
        report("\(id) の LSP") { try initialize(command) }
    } else {
        report("\(id) の実行") {
            try ToolProcess.run(manager.binFolder.appendingPathComponent(main).path, [id == "go" ? "version" : "--version"],
                                environment: environment(), token: ToolToken())
        }
    }
}

for id in wanted.reversed() + wanted where manager.records()[id] != nil && manager.dependents(id).isEmpty {
    report("\(id) の削除") {
        if let error = wait({ manager.uninstall(id, completion: $0) }) { throw error }
        return ""
    }
}

try? FileManager.default.removeItem(at: folder)
print(failed == 0 ? "toolchains: 成功" : "toolchains: \(failed) 件失敗")
exit(failed == 0 ? 0 : 1)
