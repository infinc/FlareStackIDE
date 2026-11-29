import Foundation

enum DebuggerPlugin { static let pluginID = "debugger" }

struct Case {
    let name: String
    let file: String
    let source: String
    let extra: [String: String]
    let loopLine: Int
    let logLine: Int
    let make: (URL, URL) -> Result<DebugAdapter, Error>
}

func realFolder() -> URL {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("fs-debuggers-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    return URL(fileURLWithPath: String(cString: realpath(base.path, &buffer)))
}

let jsDebug = ProcessInfo.processInfo.environment["JSDEBUG"] ?? ""
let only = Set(CommandLine.arguments.dropFirst())

let cases = [
    Case(name: "python", file: "main.py", source: "total = 0\nfor i in range(6):\n    total += i\nprint(\"done\", total)\n",
         extra: [:], loopLine: 3, logLine: 4, make: { DebugAdapter.python(file: $0, root: $1) }),
    Case(name: "go", file: "main.go",
         source: "package main\n\nimport \"fmt\"\n\nfunc main() {\n\ttotal := 0\n\tfor i := 0; i < 6; i++ {\n\t\ttotal += i\n\t}\n\tfmt.Println(\"done\", total)\n}\n",
         extra: ["go.mod": "module probe\n\ngo 1.21\n"], loopLine: 8, logLine: 10, make: { DebugAdapter.go(file: $0, root: $1) }),
    Case(name: "node", file: "main.js", source: "let total = 0\nfor (let i = 0; i < 6; i++) {\n  total += i\n}\nconsole.log(\"done\", total)\n",
         extra: [:], loopLine: 3, logLine: 5, make: { file, root in
             guard let node = LoginShell.which("node"), let port = DAPSocket.freePort(), !jsDebug.isEmpty else {
                 return .failure(DebugError.message("JSDEBUG（dapDebugServer.js のパス）か node がありません"))
             }
             return .success(DebugAdapter(name: "js-debug", command: [node, jsDebug, "\(port)", "127.0.0.1"], launch: [
                 "type": "pwa-node", "request": "launch", "name": file.lastPathComponent, "program": file.path,
                 "cwd": root.path, "console": "internalConsole",
             ], port: port, adapterID: "pwa-node"))
         }),
]

var failures = 0
for item in cases where only.isEmpty || only.contains(item.name) {
    let root = realFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent(item.file)
    try! item.source.write(to: file, atomically: true, encoding: .utf8)
    for (name, text) in item.extra { try! text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }

    guard case .success(let adapter) = item.make(file, root) else {
        if case .failure(let error) = item.make(file, root) { print("✗ \(item.name): \(error.localizedDescription)") }
        failures += 1
        continue
    }
    let condition = BreakpointCondition(condition: "i == 4")
    let log = BreakpointCondition(logMessage: "total is {total}")
    let session = DAPSession(adapter: adapter, breakpoints: { [file.path: [item.loopLine, item.logLine]] },
                             conditions: { $0 == file.path ? [item.loopLine: condition, item.logLine: log] : [:] })
    var output = ""
    var stops: [(line: Int, value: String)] = []
    var ended = false
    session.onOutput = { _, text in output += text }
    session.onState = { if $0 == .ended { ended = true } }
    session.onStopped = { _, _ in
        session.stackTrace { frames in
            guard let top = frames.first else { return session.step("continue") }
            session.evaluate("i", frame: top.id) { value in
                stops.append((top.line, value))
                session.step("continue")
            }
        }
    }
    let started = Date()
    guard session.start(directory: root) else {
        print("✗ \(item.name): 起動できません")
        failures += 1
        continue
    }
    while !ended, Date().timeIntervalSince(started) < 90 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

    var problems: [String] = []
    if !ended { problems.append("90秒で終わらない") }
    if stops.count != 1 { problems.append("止まった回数 \(stops.count)（1回のはず）: \(stops)") }
    if let stop = stops.first {
        if stop.line != item.loopLine { problems.append("止まった行 \(stop.line)（\(item.loopLine) のはず）") }
        if stop.value.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) != "4" { problems.append("i = \(stop.value)（4 のはず）") }
    }
    if !output.contains("total is 15") { problems.append("ログポイントの出力がない") }
    if !output.contains("done") { problems.append("プログラムの出力がない") }
    if output.contains("ptvsd") || output.contains("js-debug/launch") { problems.append("telemetry が表示に混ざっている") }
    let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
    if problems.isEmpty {
        print("✓ \(item.name)（\(adapter.name)、\(seconds)秒）: 条件 i == 4 で1回だけ停止・評価 i = 4・ログポイント・終了")
    } else {
        failures += 1
        print("✗ \(item.name)（\(adapter.name)）: " + problems.joined(separator: " / "))
        print(output.split(separator: "\n").suffix(12).map { "    " + $0 }.joined(separator: "\n"))
    }
}
exit(failures == 0 ? 0 : 1)
