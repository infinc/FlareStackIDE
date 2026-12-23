import Foundation
@testable import FlareStackIDE

struct LSPServerSpec {
    let id: String
    let name: String
    let setting: String
    let candidates: [[String]]
    let install: String
}

enum LSPLanguage {
    static let servers: [String: LSPServerSpec] = Dictionary(uniqueKeysWithValues: [
        LSPServerSpec(id: "python", name: "Python", setting: "command",
                      candidates: [["pyright-langserver", "--stdio"], ["basedpyright-langserver", "--stdio"], ["pylsp"]],
                      install: "pip install pyright"),
        LSPServerSpec(id: "typescript", name: "TypeScript / JavaScript", setting: "commandTypeScript",
                      candidates: [["typescript-language-server", "--stdio"]],
                      install: "npm install -g typescript typescript-language-server"),
        LSPServerSpec(id: "swift", name: "Swift", setting: "commandSwift",
                      candidates: [["sourcekit-lsp"], ["xcrun", "sourcekit-lsp"]],
                      install: "xcode-select --install"),
        LSPServerSpec(id: "rust", name: "Rust", setting: "commandRust",
                      candidates: [["rust-analyzer"]], install: "rustup component add rust-analyzer"),
        LSPServerSpec(id: "go", name: "Go", setting: "commandGo",
                      candidates: [["gopls"]], install: "go install golang.org/x/tools/gopls@latest"),
        LSPServerSpec(id: "clang", name: "C / C++ / Objective-C", setting: "commandC",
                      candidates: [["clangd"], ["xcrun", "clangd"]], install: "xcode-select --install"),
        LSPServerSpec(id: "ruby", name: "Ruby", setting: "commandRuby",
                      candidates: [["ruby-lsp"], ["solargraph", "stdio"]], install: "gem install ruby-lsp"),
        LSPServerSpec(id: "php", name: "PHP", setting: "commandPHP",
                      candidates: [["intelephense", "--stdio"], ["phpactor", "language-server"]], install: "npm install -g intelephense"),
        LSPServerSpec(id: "shell", name: "シェルスクリプト", setting: "commandShell",
                      candidates: [["bash-language-server", "start"]], install: "npm install -g bash-language-server"),
        LSPServerSpec(id: "lua", name: "Lua", setting: "commandLua",
                      candidates: [["lua-language-server"]], install: "brew install lua-language-server"),
    ].map { ($0.id, $0) })

    static let table: [String: (id: String, server: String)] = [
        "py": ("python", "python"), "pyi": ("python", "python"), "pyw": ("python", "python"),
        "ts": ("typescript", "typescript"), "mts": ("typescript", "typescript"), "cts": ("typescript", "typescript"),
        "tsx": ("typescriptreact", "typescript"), "js": ("javascript", "typescript"), "mjs": ("javascript", "typescript"),
        "cjs": ("javascript", "typescript"), "jsx": ("javascriptreact", "typescript"),
        "swift": ("swift", "swift"),
        "rs": ("rust", "rust"),
        "go": ("go", "go"),
        "c": ("c", "clang"), "h": ("c", "clang"), "cpp": ("cpp", "clang"), "cc": ("cpp", "clang"), "cxx": ("cpp", "clang"),
        "hpp": ("cpp", "clang"), "hh": ("cpp", "clang"), "hxx": ("cpp", "clang"), "m": ("objective-c", "clang"),
        "mm": ("objective-cpp", "clang"),
        "rb": ("ruby", "ruby"), "rake": ("ruby", "ruby"),
        "php": ("php", "php"),
        "sh": ("shellscript", "shell"), "bash": ("shellscript", "shell"),
        "lua": ("lua", "lua"),
    ]

    static func language(for url: URL?) -> String? { url.flatMap { table[$0.pathExtension.lowercased()]?.id } }

    static func server(for url: URL?) -> LSPServerSpec? {
        url.flatMap { table[$0.pathExtension.lowercased()] }.flatMap { servers[$0.server] }
    }
}

enum SwiftWorkspace {
    private static let markers = ["Package.swift", "compile_commands.json", "compile_flags.txt", "buildServer.json", ".bsp",
                                  "build/compile_commands.json", "build/compile_flags.txt"]
    private static let skipped: Set<String> = ["build", "DerivedData", "node_modules", "Pods", "Carthage", "venv"]
    private static let limit = 5000
    private static let sdk: String = LoginShell.run("/usr/bin/xcrun", ["--show-sdk-path"]) ?? ""

    static func arguments(root: URL) -> [String] {
        let fm = FileManager.default
        guard !markers.contains(where: { fm.fileExists(atPath: root.appendingPathComponent($0).path) }),
              let database = generate(root: root) else { return [] }
        return ["--compilation-db-search-path", relative(database.deletingLastPathComponent(), from: root)]
    }

    private static func generate(root: URL) -> URL? {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return nil }
        var groups: [URL: [String]] = [:]
        var count = 0
        for case let url as URL in walker {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if skipped.contains(url.lastPathComponent) { walker.skipDescendants() }
                continue
            }
            guard url.pathExtension == "swift" else { continue }
            groups[url.deletingLastPathComponent().standardizedFileURL, default: []].append(url.standardizedFileURL.path)
            count += 1
            if count >= limit { break }
        }
        guard !groups.isEmpty else { return nil }
        let sdkArgs = sdk.isEmpty ? [] : ["-sdk", sdk]
        var entries: [[String: Any]] = []
        for (directory, files) in groups {
            let sorted = files.sorted()
            let arguments = ["swiftc", "-module-name", moduleName(directory, root: root)] + sdkArgs + sorted
            entries += sorted.map { ["directory": root.path, "file": $0, "arguments": arguments] }
        }
        let folder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName).appendingPathComponent("LSP")
            .appendingPathComponent(String(format: "%08x", stableHash(root.standardizedFileURL.path)))
        let file = folder.appendingPathComponent("compile_commands.json")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: entries).write(to: file, options: .atomic)
        } catch {
            return nil
        }
        return file
    }

    private static func moduleName(_ directory: URL, root: URL) -> String {
        let generic: Set<String> = ["Sources", "Source", "src"]
        let base = directory.path == root.standardizedFileURL.path || generic.contains(directory.lastPathComponent)
            ? root.lastPathComponent : directory.lastPathComponent
        let name = String(base.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" })
        return name.first?.isNumber == false ? name : "_" + name
    }

    private static func stableHash(_ text: String) -> UInt32 {
        text.utf8.reduce(2166136261 as UInt32) { ($0 ^ UInt32($1)) &* 16777619 }
    }

    private static func relative(_ target: URL, from base: URL) -> String {
        let to = target.standardizedFileURL.pathComponents
        let from = base.standardizedFileURL.pathComponents
        var shared = 0
        while shared < min(to.count, from.count), to[shared] == from[shared] { shared += 1 }
        return (Array(repeating: "..", count: from.count - shared) + to[shared...]).joined(separator: "/")
    }
}

final class LSPServer {
    let root: URL
    let language: String
    private(set) var command: [String] = []
    var nameHint: String?
    var isRunning: Bool { transport?.isRunning ?? false }
    var onNotification: ((String, [String: Any]) -> Void)?
    var onExit: (() -> Void)?
    var onFailure: (() -> Void)?
    private(set) var displayName = "LSP"
    private var transport: LSPTransport?
    private var nextID = 1
    private var handlers: [Int: (Any?) -> Void] = [:]
    private var ready = false
    private var queued: [() -> Void] = []
    private var stopping = false
    private(set) var capabilities: [String: Any] = [:]

    var incremental: Bool {
        if let kind = capabilities["textDocumentSync"] as? Int { return kind == 2 }
        return (capabilities["textDocumentSync"] as? [String: Any])?["change"] as? Int == 2
    }
    var onApplyEdit: (([String: Any]) -> Bool)?
    var onStall: (() -> Void)?
    var onConfigChange: (() -> Void)?
    var initializationOptions: Any?
    var projectSettings: LSPProjectEntry?
    var configStamp: Date?
    private var sent: [Int: Date] = [:]
    private var stalled = false
    private var watchdog: Timer?

    init(root: URL, language: String) {
        self.root = root
        self.language = language
    }

    func start(resolve: @escaping () -> [String]?) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let command = resolve()
            DispatchQueue.main.async {
                guard let self, !self.stopping else { return }
                guard let command, self.launch(command) else { return self.onFailure?() ?? () }
            }
        }
    }

    private func launch(_ command: [String]) -> Bool {
        guard let executable = command.first else { return false }
        self.command = command
        displayName = nameHint ?? (executable as NSString).lastPathComponent.replacingOccurrences(of: "-langserver", with: "").capitalized
        guard connect(command) else { return false }
        sendInitialize()
        startWatchdog()
        return true
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, !self.stopping else { return }
            let stalledNow = LSPStall.isStalled(self.sent)
            if stalledNow, !self.stalled { self.onStall?() }
            self.stalled = stalledNow
            if self.configStamp != LSPProjectConfig.stamp(root: self.root) {
                self.configStamp = LSPProjectConfig.stamp(root: self.root)
                self.onConfigChange?()
            }
        }
    }

    private func sendInitialize() {
        var params: [String: Any] = [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "clientInfo": ["name": appName],
            "rootUri": root.absoluteString,
            "workspaceFolders": [["uri": root.absoluteString, "name": root.lastPathComponent]],
            "capabilities": [
                "textDocument": [
                    "synchronization": ["didSave": true, "dynamicRegistration": false],
                    "hover": ["contentFormat": ["markdown", "plaintext"]],
                    "completion": ["completionItem": ["snippetSupport": false]],
                    "definition": [:] as [String: Any],
                    "references": [:] as [String: Any],
                    "rename": ["prepareSupport": false],
                    "publishDiagnostics": ["versionSupport": true],
                    "documentSymbol": ["hierarchicalDocumentSymbolSupport": true],
                    "signatureHelp": ["signatureInformation": ["documentationFormat": ["plaintext"],
                                                               "parameterInformation": ["labelOffsetSupport": true]]],
                    "inlayHint": ["dynamicRegistration": false],
                    "callHierarchy": ["dynamicRegistration": false],
                    "codeAction": [
                        "codeActionLiteralSupport": ["codeActionKind": ["valueSet": ["", "quickfix", "refactor", "refactor.extract",
                                                                                     "refactor.inline", "refactor.rewrite", "source",
                                                                                     "source.organizeImports", "source.fixAll"]]],
                        "isPreferredSupport": true,
                        "resolveSupport": ["properties": ["edit"]],
                        "dataSupport": true,
                    ] as [String: Any],
                ],
                "workspace": ["configuration": true, "applyEdit": true, "workspaceEdit": ["documentChanges": true]],
            ],
        ]
        if let initializationOptions { params["initializationOptions"] = initializationOptions }
        send(["jsonrpc": "2.0", "id": 0, "method": "initialize", "params": params])
        handlers[0] = { [weak self] result in
            guard let self else { return }
            self.capabilities = (result as? [String: Any])?["capabilities"] as? [String: Any] ?? [:]
            self.send(["jsonrpc": "2.0", "method": "initialized", "params": [:] as [String: Any]])
            if let settings = self.projectSettings?.settings {
                self.send(["jsonrpc": "2.0", "method": "workspace/didChangeConfiguration", "params": ["settings": settings]])
            }
            self.ready = true
            let pending = self.queued
            self.queued = []
            pending.forEach { $0() }
        }
    }

    private func connect(_ command: [String]) -> Bool {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = LoginShell.path
        let deliver: ([[String: Any]]) -> Void = { [weak self] messages in
            DispatchQueue.main.async { messages.forEach { self?.handle($0) } }
        }
        if WorkerTransport.available {
            let worker = WorkerTransport()
            let started = worker.start(command, directory: root, environment: environment, onMessages: deliver) { [weak self, weak worker] failed in
                guard let self, self.transport === worker else { return }
                if failed, !self.ready, !self.stopping, self.connect(command) {
                    self.sendInitialize()
                } else {
                    self.exited()
                }
            }
            if started {
                transport = worker
                return true
            }
        }
        let local = LocalTransport()
        transport = local
        return local.start(command, directory: root, environment: environment, onMessages: deliver) { [weak self, weak local] in
            guard let self, self.transport === local else { return }
            self.exited()
        }
    }

    private func whenReady(_ body: @escaping () -> Void) {
        if ready { body() } else { queued.append(body) }
    }

    @discardableResult
    func request(_ method: String, _ params: [String: Any], _ completion: @escaping (Any?) -> Void) -> Int {
        let id = nextID
        nextID += 1
        handlers[id] = completion
        whenReady { [weak self] in
            self?.sent[id] = Date()
            self?.send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        }
        return id
    }

    func cancel(_ id: Int) {
        sent[id] = nil
        guard handlers.removeValue(forKey: id) != nil else { return }
        notify("$/cancelRequest", ["id": id])
    }

    func notify(_ method: String, _ params: [String: Any]) {
        whenReady { [weak self] in self?.send(["jsonrpc": "2.0", "method": method, "params": params]) }
    }

    func stop() {
        guard !stopping else { return }
        stopping = true
        watchdog?.invalidate()
        watchdog = nil
        guard let transport, transport.isRunning else { return }
        request("shutdown", [:]) { [weak self] _ in
            self?.send(["jsonrpc": "2.0", "method": "exit"])
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { transport.terminate() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { transport.terminate() }
    }

    private func send(_ message: [String: Any]) {
        guard let transport, transport.isRunning, let body = try? JSONSerialization.data(withJSONObject: message) else { return }
        transport.write(body)
    }

    private func handle(_ message: [String: Any]) {
        let method = message["method"] as? String
        if let method, let id = message["id"] {
            reply(id, to: method, params: message["params"])
        } else if let method {
            onNotification?(method, message["params"] as? [String: Any] ?? [:])
        } else if let id = (message["id"] as? NSNumber)?.intValue {
            sent[id] = nil
            guard let handler = handlers.removeValue(forKey: id) else { return }
            handler(message["error"] == nil ? message["result"] : nil)
        }
    }

    private func reply(_ id: Any, to method: String, params: Any?) {
        let result: Any
        switch method {
        case "workspace/configuration":
            let items = (params as? [String: Any])?["items"] as? [[String: Any]] ?? []
            result = items.map { projectSettings?.setting(section: $0["section"] as? String) ?? NSNull() }
        case "workspace/workspaceFolders":
            result = [["uri": root.absoluteString, "name": root.lastPathComponent]]
        case "workspace/applyEdit":
            let edit = (params as? [String: Any])?["edit"] as? [String: Any] ?? [:]
            result = ["applied": onApplyEdit?(edit) ?? false]
        default:
            result = NSNull()
        }
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func exited() {
        handlers.values.forEach { $0(nil) }
        handlers = [:]
        sent = [:]
        watchdog?.invalidate()
        watchdog = nil
        if !stopping { onExit?() }
    }
}
