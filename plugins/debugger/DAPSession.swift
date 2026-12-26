import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

struct DAPFrame {
    let id: Int
    let name: String
    let path: String?
    let line: Int
    let column: Int
}

struct DAPVariable {
    let name: String
    let value: String
    let type: String?
    let reference: Int
}

struct DebugAdapter {
    let name: String
    let command: [String]
    let launch: [String: Any]
    var port: UInt16?
    var adapterID: String?

    static let pythonExtensions: Set<String> = ["py", "pyw"]
    static let nativeExtensions: Set<String> = ["swift", "c", "cc", "cpp", "cxx", "m", "mm", "rs", "go", "zig"]

    static var delve: String? {
        let configured = PluginStore.setting(DebuggerPlugin.pluginID, "dlv")?.trimmingCharacters(in: .whitespaces) ?? ""
        return LoginShell.which(configured.isEmpty ? "dlv" : configured)
    }

    static let nodeExtensions: Set<String> = ["js", "mjs", "cjs", "ts", "mts", "cts", "tsx"]
    static let jsDebugVersion = "1.140.1"

    static var configuredJSDebug: String? {
        let server = PluginStore.setting(DebuggerPlugin.pluginID, "jsDebug")?.trimmingCharacters(in: .whitespaces) ?? ""
        let path = (server as NSString).expandingTildeInPath
        return !server.isEmpty && FileManager.default.fileExists(atPath: path) ? path : nil
    }

    static func node(file: URL, root: URL, server: String, options: LaunchOptions) -> Result<DebugAdapter, Error> {
        guard let node = LoginShell.which("node") else { return .failure(DebugError.message("node が見つかりません")) }
        guard let port = DAPSocket.freePort() else { return .failure(DebugError.message("空いているポートがありません")) }
        var launch: [String: Any] = [
            "type": "pwa-node", "request": "launch", "name": file.lastPathComponent, "program": file.path,
            "cwd": options.cwd.path, "console": "internalConsole", "args": options.args, "env": options.env,
        ]
        launch.merge(sourceMapOptions(root: root)) { $1 }
        if TypeScriptRuntime.extensions.contains(file.pathExtension.lowercased()) {
            let version = LoginShell.run(node, ["--version"])
            switch TypeScriptRuntime.choose(file: file, root: root, nodeVersion: version, globalTsx: LoginShell.which("tsx")) {
            case .tsx(let tsx):
                launch["runtimeExecutable"] = tsx
            case .stripTypes:
                if TypeScriptRuntime.needsFlag(version) { launch["runtimeArgs"] = ["--experimental-strip-types"] }
            case .unavailable:
                return .failure(DebugError.message("TypeScript を動かせません。プロジェクトで npm install -D tsx を実行するか、Node.js 22.6 以上を入れてください（.tsx は tsx が必要）"))
            }
        }
        return .success(DebugAdapter(name: "js-debug", command: [node, server, "\(port)", "127.0.0.1"], launch: launch, port: port, adapterID: "pwa-node"))
    }

    static func go(file: URL, root: URL, options: LaunchOptions) -> Result<DebugAdapter, Error> {
        guard let dlv = delve else {
            return .failure(DebugError.message("dlv がありません。ターミナルで go install github.com/go-delve/delve/cmd/dlv@latest を実行してください"))
        }
        guard let port = DAPSocket.freePort() else { return .failure(DebugError.message("空いているポートがありません")) }
        return .success(DebugAdapter(name: "dlv", command: [dlv, "dap", "--listen=127.0.0.1:\(port)"], launch: [
            "type": "go", "request": "launch", "name": file.lastPathComponent, "mode": "debug",
            "program": file.deletingLastPathComponent().path, "cwd": options.cwd.path, "stopOnEntry": false,
            "args": options.args, "env": options.env,
        ], port: port))
    }

    static func python(file: URL, root: URL, options: LaunchOptions) -> Result<DebugAdapter, Error> {
        let configured = PluginStore.setting(DebuggerPlugin.pluginID, "python")?.trimmingCharacters(in: .whitespaces) ?? ""
        guard let python = LoginShell.which(configured.isEmpty ? "python3" : configured) else {
            return .failure(DebugError.message("python3 が見つかりません"))
        }
        guard LoginShell.run(python, ["-c", "import debugpy; print(debugpy.__version__)"]) != nil else {
            return .failure(DebugError.message("debugpy がありません。ターミナルで \(python) -m pip install debugpy を実行してください"))
        }
        return .success(DebugAdapter(name: "debugpy", command: [python, "-m", "debugpy.adapter"], launch: [
            "type": "python", "request": "launch", "name": file.lastPathComponent, "program": file.path,
            "cwd": options.cwd.path, "console": "internalConsole", "justMyCode": true, "stopOnEntry": false,
            "args": options.args, "env": options.env,
        ]))
    }

    static func lldb(program: URL, root: URL, options: LaunchOptions) -> Result<DebugAdapter, Error> {
        let configured = PluginStore.setting(DebuggerPlugin.pluginID, "lldbDap")?.trimmingCharacters(in: .whitespaces) ?? ""
        let path = configured.isEmpty
            ? LoginShell.which("lldb-dap") ?? LoginShell.run("/usr/bin/xcrun", ["-f", "lldb-dap"]) ?? LoginShell.run("/usr/bin/xcrun", ["-f", "lldb-vscode"])
            : LoginShell.which(configured)
        guard let path, FileManager.default.isExecutableFile(atPath: path) else {
            return .failure(DebugError.message("lldb-dap が見つかりません。Xcode か Command Line Tools を入れてください"))
        }
        return .success(DebugAdapter(name: "lldb-dap", command: [path], launch: [
            "type": "lldb", "request": "launch", "name": program.lastPathComponent, "program": program.path,
            "cwd": options.cwd.path, "args": options.args, "stopOnEntry": false,
            "env": options.env.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" },
        ]))
    }
}

struct BreakpointCondition: Equatable {
    var condition = ""
    var hitCondition = ""
    var logMessage = ""

    init(condition: String = "", hitCondition: String = "", logMessage: String = "") {
        self.condition = condition
        self.hitCondition = hitCondition
        self.logMessage = logMessage
    }

    init(_ raw: [String: String]) {
        self.init(condition: raw["condition"] ?? "", hitCondition: raw["hitCondition"] ?? "", logMessage: raw["logMessage"] ?? "")
    }

    var isEmpty: Bool { condition.isEmpty && hitCondition.isEmpty && logMessage.isEmpty }

    var dictionary: [String: String] {
        ["condition": condition, "hitCondition": hitCondition, "logMessage": logMessage].filter { !$0.value.isEmpty }
    }
}

enum DebugError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text } else { return nil } }
}

final class DAPSession {
    enum State { case starting, running, stopped, ended }

    var onState: ((State) -> Void)?
    var onStopped: ((Int, String) -> Void)?
    var onOutput: ((String, String) -> Void)?
    private(set) var state = State.starting
    private(set) var threadID = 1
    let adapter: DebugAdapter
    private let pipe: DAPTransport
    private var seq = 1
    private let pending = DAPPending()
    private(set) var capabilities: [String: Any] = [:]
    private let breakpoints: () -> [String: Set<Int>]
    private let conditions: (String) -> [Int: BreakpointCondition]
    private var launchRequest = "launch"
    private var child: DAPSession?
    private var directory: URL?

    init(adapter: DebugAdapter, breakpoints: @escaping () -> [String: Set<Int>],
         conditions: @escaping (String) -> [Int: BreakpointCondition] = { _ in [:] }) {
        self.adapter = adapter
        self.breakpoints = breakpoints
        self.conditions = conditions
        pipe = adapter.port.map { DAPSocket(port: $0) } ?? ContentLengthPipe()
    }

    func supports(_ capability: String) -> Bool {
        if let child { return child.supports(capability) }
        return capabilities[capability] as? Bool ?? false
    }

    func start(directory: URL) -> Bool {
        self.directory = directory
        pipe.onMessage = { [weak self] in self?.handle($0) }
        pipe.onOutput = { [weak self] in self?.onOutput?("stderr", $0) }
        pipe.onExit = { [weak self] _ in self?.finish() }
        guard pipe.start(adapter.command, directory: directory) else { return false }
        if let local = pipe as? ContentLengthPipe {
            _ = ProcessCenter.shared.track(L("デバッガー"), pid: local.processID, command: adapter.command.joined(separator: " "), quit: .stop)
        }
        request("initialize", [
            "clientID": "flarestack", "clientName": appName, "adapterID": adapter.adapterID ?? adapter.name, "pathFormat": "path",
            "linesStartAt1": true, "columnsStartAt1": true, "supportsVariableType": true, "locale": "ja",
            "supportsStartDebuggingRequest": true,
        ]) { [weak self] success, body, message in
            guard let self else { return }
            guard success else { return self.fail(message ?? "initialize") }
            self.capabilities = body
            self.request(self.launchRequest, self.adapter.launch) { [weak self] success, _, message in
                if !success { self?.fail(message ?? self?.launchRequest ?? "launch") }
            }
        }
        return true
    }

    private func startChild(_ arguments: [String: Any]) -> Bool {
        guard child == nil, let port = adapter.port, let configuration = arguments["configuration"] as? [String: Any] else { return false }
        let next = DAPSession(adapter: DebugAdapter(name: adapter.name, command: [], launch: configuration, port: port,
                                                    adapterID: configuration["type"] as? String ?? adapter.adapterID),
                              breakpoints: breakpoints, conditions: conditions)
        next.launchRequest = arguments["request"] as? String == "attach" ? "attach" : "launch"
        next.onOutput = { [weak self] in self?.onOutput?($0, $1) }
        next.onStopped = { [weak self] in self?.onStopped?($0, $1) }
        next.onState = { [weak self] state in
            guard let self else { return }
            if state == .ended { return self.stop() }
            self.change(state)
        }
        child = next
        return next.start(directory: directory ?? URL(fileURLWithPath: NSHomeDirectory()))
    }

    private func fail(_ message: String) {
        onOutput?("stderr", message + "\n")
        stop()
    }

    func request(_ command: String, _ arguments: [String: Any] = [:], _ completion: ((Bool, [String: Any], String?) -> Void)? = nil) {
        let id = seq
        seq += 1
        if let completion { pending.register(id, timeout: command == "launch" ? 30 : 10, completion) }
        pipe.send(["seq": id, "type": "request", "command": command, "arguments": arguments])
    }

    private func handle(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "response":
            guard let id = (message["request_seq"] as? NSNumber)?.intValue else { return }
            pending.resolve(id, success: message["success"] as? Bool ?? false, body: message["body"] as? [String: Any] ?? [:],
                            message: message["message"] as? String)
        case "event":
            event(message["event"] as? String ?? "", message["body"] as? [String: Any] ?? [:])
        case "request":
            let id = message["seq"] ?? 0
            let command = message["command"] as? String ?? ""
            let accepted = command == "startDebugging" && startChild(message["arguments"] as? [String: Any] ?? [:])
            var reply: [String: Any] = ["seq": seq, "type": "response", "request_seq": id, "command": command, "success": accepted]
            if !accepted { reply["message"] = "not supported" }
            pipe.send(reply)
            seq += 1
        default:
            break
        }
    }

    private func event(_ name: String, _ body: [String: Any]) {
        switch name {
        case "initialized":
            for (path, lines) in breakpoints() { setBreakpoints(path, lines) }
            if capabilities["supportsConfigurationDoneRequest"] as? Bool ?? true { request("configurationDone") }
            change(.running)
        case "stopped":
            threadID = (body["threadId"] as? NSNumber)?.intValue ?? threadID
            change(.stopped)
            onStopped?(threadID, body["reason"] as? String ?? "")
        case "continued":
            change(.running)
        case "output":
            let category = body["category"] as? String ?? "console"
            guard category != "telemetry" else { return }
            onOutput?(category, body["output"] as? String ?? "")
        case "terminated", "exited":
            if name == "exited", let code = body["exitCode"] {
                onOutput?("console", L("終了コード \(code)") + "\n")
            }
            if name == "terminated" { stop() }
        default:
            break
        }
    }

    private func change(_ next: State) {
        guard state != .ended else { return }
        state = next
        onState?(next)
    }

    func setBreakpoints(_ path: String, _ lines: Set<Int>) {
        guard state != .ended else { return }
        if let child { return child.setBreakpoints(path, lines) }
        let extra = conditions(path)
        let items = lines.sorted().map { line -> [String: Any] in
            var item: [String: Any] = ["line": line]
            guard let condition = extra[line] else { return item }
            if !condition.condition.isEmpty, supports("supportsConditionalBreakpoints") { item["condition"] = condition.condition }
            if !condition.hitCondition.isEmpty, supports("supportsHitConditionalBreakpoints") { item["hitCondition"] = condition.hitCondition }
            if !condition.logMessage.isEmpty, supports("supportsLogPoints") { item["logMessage"] = condition.logMessage }
            return item
        }
        request("setBreakpoints", ["source": ["path": path, "name": (path as NSString).lastPathComponent],
                                   "breakpoints": items, "sourceModified": false]) { [weak self] success, _, message in
            if !success, let message { self?.onOutput?("stderr", L("ブレークポイントを設定できませんでした: \(message)") + "\n") }
        }
    }

    func stackTrace(_ completion: @escaping ([DAPFrame]) -> Void) {
        if let child { return child.stackTrace(completion) }
        request("stackTrace", ["threadId": threadID, "startFrame": 0, "levels": 64]) { _, body, _ in
            let frames = (body["stackFrames"] as? [[String: Any]] ?? []).map { frame in
                DAPFrame(id: (frame["id"] as? NSNumber)?.intValue ?? 0, name: frame["name"] as? String ?? "?",
                         path: (frame["source"] as? [String: Any])?["path"] as? String,
                         line: (frame["line"] as? NSNumber)?.intValue ?? 0, column: (frame["column"] as? NSNumber)?.intValue ?? 0)
            }
            completion(frames)
        }
    }

    func scopes(_ frame: Int, _ completion: @escaping ([DAPVariable]) -> Void) {
        if let child { return child.scopes(frame, completion) }
        request("scopes", ["frameId": frame]) { _, body, _ in
            completion((body["scopes"] as? [[String: Any]] ?? []).map { scope in
                DAPVariable(name: scope["name"] as? String ?? "", value: "", type: nil,
                            reference: (scope["variablesReference"] as? NSNumber)?.intValue ?? 0)
            })
        }
    }

    func variables(_ reference: Int, _ completion: @escaping ([DAPVariable]) -> Void) {
        if let child { return child.variables(reference, completion) }
        request("variables", ["variablesReference": reference]) { _, body, _ in
            completion((body["variables"] as? [[String: Any]] ?? []).map { item in
                DAPVariable(name: item["name"] as? String ?? "", value: item["value"] as? String ?? "", type: item["type"] as? String,
                            reference: (item["variablesReference"] as? NSNumber)?.intValue ?? 0)
            })
        }
    }

    func evaluate(_ expression: String, frame: Int?, _ completion: @escaping (String) -> Void) {
        if let child { return child.evaluate(expression, frame: frame, completion) }
        var arguments: [String: Any] = ["expression": expression, "context": "repl"]
        if let frame { arguments["frameId"] = frame }
        request("evaluate", arguments) { success, body, message in
            completion(success ? body["result"] as? String ?? "" : message ?? "")
        }
    }

    func step(_ command: String) {
        if let child { return child.step(command) }
        guard state == .stopped else { return }
        request(command, ["threadId": threadID])
        change(.running)
    }

    func stop() {
        guard state != .ended else { return }
        let running = child
        child = nil
        running?.stop()
        if pipe.isRunning {
            request("disconnect", ["terminateDebuggee": true, "restart": false])
            let pipe = self.pipe
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { pipe.terminate() }
        }
        finish()
    }

    private func finish() {
        guard state != .ended else { return }
        pending.failAll()
        state = .ended
        onState?(.ended)
    }
}
