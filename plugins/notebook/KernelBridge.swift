import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

enum KernelEvent {
    case started(pid: Int32)
    case ready
    case sent(key: String, id: String)
    case message(id: String, KernelMessage)
    case reply(id: String, ok: Bool, count: Int?)
    case input(id: String)
    case missing(python: String)
    case failed(String)
    case died
    case exited(String)
}

protocol KernelLink: AnyObject {
    var onEvents: (([KernelEvent]) -> Void)? { get set }
    func start() throws
    func execute(_ code: String, key: String)
    func interrupt()
    func stop(_ done: (() -> Void)?)
    func stopNow()
}

enum NotebookPython {
    static func find(for notebook: URL, setting: String?) -> String? {
        if let setting = setting?.trimmingCharacters(in: .whitespaces), !setting.isEmpty {
            return LoginShell.which((setting as NSString).expandingTildeInPath)
        }
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        var folder = notebook.standardizedFileURL.deletingLastPathComponent()
        while folder.path != "/", folder.path != home {
            for name in [".venv", "venv"] {
                let python = folder.appendingPathComponent("\(name)/bin/python").path
                if fm.isExecutableFile(atPath: python) { return python }
            }
            if fm.fileExists(atPath: folder.appendingPathComponent(".git").path) { break }
            folder.deleteLastPathComponent()
        }
        return LoginShell.which("python3")
    }
}

final class KernelBridge: KernelLink {
    var onEvents: (([KernelEvent]) -> Void)?
    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let writer = DispatchQueue(label: "FlareStackIDE.notebook.write")
    private let lock = NSLock()
    private var buffer = Data()
    private var pending: [KernelEvent] = []
    private var scheduled = false
    private var tail = Data()
    private var kernel: Int32 = 0
    private var stopping = false

    var bridgeID: Int32 { process.processIdentifier }
    var kernelID: Int32 { lock.withLock { kernel } }

    init(python: String, script: URL, folder: URL, language: String, name: String) {
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-u", script.path, language, name]
        process.currentDirectoryURL = folder
        var environment = LoginShell.environment
        environment["PYTHONUNBUFFERED"] = "1"
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
    }

    func start() throws {
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            self?.receive(data)
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { handle.readabilityHandler = nil; return }
            self.lock.withLock { self.tail = Data((self.tail + data).suffix(4000)) }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
                guard let self else { return }
                self.post([.exited(String(decoding: self.lock.withLock { self.tail }, as: UTF8.self))])
            }
        }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        _ = ProcessCenter.shared.track("Notebook", pid: process.processIdentifier, command: ([process.executableURL?.path ?? ""] + (process.arguments ?? [])).joined(separator: " "),
                                       stop: { [weak self] in self?.stop(nil) })
    }

    private func receive(_ data: Data) {
        var events: [KernelEvent] = [], rest = data[...]
        while let end = rest.range(of: Data([10])) {
            buffer.append(rest[rest.startIndex..<end.lowerBound])
            if let event = Self.event(buffer) { events.append(event) }
            buffer = Data()
            rest = rest[end.upperBound...]
        }
        buffer.append(rest)
        for case .started(let pid) in events { lock.withLock { kernel = pid } }
        post(events)
    }

    static func event(_ line: Data) -> KernelEvent? {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let kind = object["ev"] as? String else { return nil }
        let id = object["msg_id"] as? String ?? ""
        switch kind {
        case "started": return .started(pid: (object["pid"] as? NSNumber)?.int32Value ?? 0)
        case "ready": return .ready
        case "sent": return .sent(key: object["key"] as? String ?? "", id: id)
        case "msg": return .message(id: id, KernelMessage(object["type"] as? String ?? "", object["content"] as? [String: Any] ?? [:]))
        case "reply": return .reply(id: id, ok: object["status"] as? String == "ok", count: object["execution_count"] as? Int)
        case "input": return .input(id: id)
        case "missing": return .missing(python: object["python"] as? String ?? "python3")
        case "failed": return .failed(object["message"] as? String ?? "")
        case "died": return .died
        default: return nil
        }
    }

    private func post(_ events: [KernelEvent]) {
        guard !events.isEmpty else { return }
        lock.withLock {
            pending += events
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { [weak self] in
                guard let self else { return }
                let batch = self.lock.withLock { () -> [KernelEvent] in
                    defer { self.pending = []; self.scheduled = false }
                    return self.pending
                }
                self.onEvents?(batch)
            }
        }
    }

    private func send(_ command: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: command) else { return }
        let handle = input.fileHandleForWriting
        writer.async { try? handle.write(contentsOf: data + Data([10])) }
    }

    func execute(_ code: String, key: String) { send(["op": "execute", "code": code, "key": key]) }
    func interrupt() { send(["op": "interrupt"]) }

    func stop(_ done: (() -> Void)?) {
        guard process.isRunning, !stopping else { done?(); return }
        stopping = true
        try? input.fileHandleForWriting.close()
        let kernel = kernelID
        DispatchQueue.global().async { [self] in
            if !wait(5) {
                signalKernel(kernel, SIGTERM)
                kill(process.processIdentifier, SIGTERM)
                if !wait(2) {
                    signalKernel(kernel, SIGKILL)
                    kill(process.processIdentifier, SIGKILL)
                    _ = wait(1)
                }
            }
            DispatchQueue.main.async { done?() }
        }
    }

    func stopNow() { try? input.fileHandleForWriting.close() }

    private func wait(_ seconds: Double) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < end { usleep(20_000) }
        return !process.isRunning
    }

    private func signalKernel(_ pid: Int32, _ number: Int32) {
        guard pid > 1, getpgid(pid) == pid else { return }
        kill(-pid, number)
    }
}
