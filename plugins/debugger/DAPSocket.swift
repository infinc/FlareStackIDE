import Foundation
import Network
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

protocol DAPTransport: AnyObject {
    var onMessage: (([String: Any]) -> Void)? { get set }
    var onExit: ((Int32) -> Void)? { get set }
    var onOutput: ((String) -> Void)? { get set }
    var isRunning: Bool { get }
    func start(_ command: [String], directory: URL?) -> Bool
    func send(_ message: [String: Any])
    func terminate()
}

extension ContentLengthPipe: DAPTransport {}

final class DAPSocket: DAPTransport {
    var onMessage: (([String: Any]) -> Void)?
    var onExit: ((Int32) -> Void)?
    var onOutput: ((String) -> Void)?
    let port: UInt16
    private let connectTimeout: TimeInterval
    private let retryInterval: TimeInterval
    private let queue = DispatchQueue(label: "FlareStackIDE.dap-socket", qos: .userInitiated)
    private var process: Process?
    private var connection: NWConnection?
    private var ready = false
    private var finished = false
    private var queued: [Data] = []
    private var buffer = Data()
    private var deadline = Date()

    init(port: UInt16, connectTimeout: TimeInterval = 10, retryInterval: TimeInterval = 0.2) {
        self.port = port
        self.connectTimeout = connectTimeout
        self.retryInterval = retryInterval
    }

    var isRunning: Bool { queue.sync { !finished } }

    static func freePort() -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        return bound ? UInt16(bigEndian: address.sin_port) : nil
    }

    func start(_ command: [String], directory: URL?) -> Bool {
        if let executable = command.first {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = Array(command.dropFirst())
            process.currentDirectoryURL = directory
            process.environment = LoginShell.environment
            process.standardInput = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let text = String(decoding: handle.availableData, as: UTF8.self)
                guard !text.isEmpty else { return handle.readabilityHandler = nil }
                DispatchQueue.main.async { self?.onOutput?(text) }
            }
            process.terminationHandler = { [weak self] process in
                self?.queue.async { self?.finish(process.terminationStatus) }
            }
            do { try process.run() } catch { return false }
            _ = ProcessCenter.shared.track(L("デバッガー"), pid: process.processIdentifier, command: command.joined(separator: " "), quit: .stop)
            self.process = process
        }
        queue.async { [self] in
            deadline = Date().addingTimeInterval(connectTimeout)
            attempt()
        }
        return true
    }

    private func attempt() {
        guard !finished else { return }
        let next = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection = next
        next.stateUpdateHandler = { [weak self, weak next] state in
            guard let self, let next, self.connection === next else { return }
            switch state {
            case .ready:
                self.ready = true
                self.queued.forEach { self.write($0) }
                self.queued = []
                self.receive()
            case .failed, .waiting:
                if self.ready { return self.finish(0) }
                next.cancel()
                guard Date() < self.deadline else {
                    DispatchQueue.main.async { self.onOutput?(L("デバッガーが起動しませんでした（127.0.0.1:\(self.port) に接続できません）") + "\n") }
                    return self.finish(-1)
                }
                self.queue.asyncAfter(deadline: .now() + self.retryInterval) { self.attempt() }
            case .cancelled:
                if self.ready { self.finish(0) }
            default:
                break
            }
        }
        next.start(queue: queue)
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                let messages = ContentLengthPipe.parse(&self.buffer)
                if !messages.isEmpty { DispatchQueue.main.async { messages.forEach { self.onMessage?($0) } } }
            }
            if complete || error != nil { return self.finish(0) }
            self.receive()
        }
    }

    private func write(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    func send(_ message: [String: Any]) {
        guard let data = ContentLengthPipe.frame(message) else { return }
        queue.async { [self] in
            guard !finished else { return }
            if ready { write(data) } else { queued.append(data) }
        }
    }

    func terminate() { queue.async { [self] in finish(0) } }

    private func finish(_ status: Int32) {
        guard !finished else { return }
        finished = true
        ready = false
        queued = []
        connection?.cancel()
        connection = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        DispatchQueue.main.async { [weak self] in self?.onExit?(status) }
    }
}

final class DAPPending {
    typealias Completion = (Bool, [String: Any], String?) -> Void
    private var handlers: [Int: Completion] = [:]

    var isEmpty: Bool { handlers.isEmpty }

    func register(_ id: Int, timeout: TimeInterval, _ completion: @escaping Completion) {
        handlers[id] = completion
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let handler = self?.handlers.removeValue(forKey: id) else { return }
            handler(false, [:], L("デバッガーが応答しません（\(Int(timeout))秒）"))
        }
    }

    func resolve(_ id: Int, success: Bool, body: [String: Any], message: String?) {
        handlers.removeValue(forKey: id)?(success, body, message)
    }

    func failAll() {
        let all = handlers.values
        handlers = [:]
        all.forEach { $0(false, [:], nil) }
    }
}
