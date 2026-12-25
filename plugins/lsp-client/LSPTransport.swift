import Foundation
@testable import FlareStackIDE

protocol LSPTransport: AnyObject {
    var isRunning: Bool { get }
    func write(_ body: Data)
    func terminate()
}

final class LocalTransport: LSPTransport {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let readQueue = DispatchQueue(label: "\(appName).lsp.read", qos: .userInitiated)
    private let writeQueue = DispatchQueue(label: "\(appName).lsp.write", qos: .userInitiated)
    private var buffer = Data()

    var isRunning: Bool { process.isRunning }

    func start(_ command: [String], directory: URL, environment: [String: String],
               onMessages: @escaping ([[String: Any]]) -> Void, onExit: @escaping () -> Void) -> Bool {
        guard let executable = command.first else { return false }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(command.dropFirst())
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.output.fileHandleForReading.readabilityHandler = nil
                onExit()
            }
        }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.readQueue.async {
                guard let self, !data.isEmpty else { return }
                self.buffer.append(data)
                let messages = ContentLengthPipe.parse(&self.buffer)
                if !messages.isEmpty { onMessages(messages) }
            }
        }
        do { try process.run() } catch { return false }
        _ = ProcessCenter.shared.track(L("言語サーバー"), pid: process.processIdentifier, command: command.joined(separator: " "), quit: .stop)
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        return true
    }

    func write(_ body: Data) {
        let process = process
        let handle = input.fileHandleForWriting
        writeQueue.async {
            guard process.isRunning else { return }
            var data = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
            data.append(body)
            try? handle.write(contentsOf: data)
        }
    }

    func terminate() { if process.isRunning { process.terminate() } }
}

final class WorkerTransport: LSPTransport {
    private typealias Callback = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<UInt8>?, Int) -> Void
    private typealias Start = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, Callback?, UnsafeMutableRawPointer?) -> Int
    private typealias Send = @convention(c) (Int, UnsafePointer<UInt8>?, Int) -> Void
    private typealias Stop = @convention(c) (Int) -> Void

    static var disabled = false
    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? { dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) }
    static var available: Bool { !disabled && symbol("flarestack_host_pipe_start") != nil }

    private var id = 0
    private var entry: Int?
    private var running = false
    private var onMessages: (([[String: Any]]) -> Void)?
    private var onEnd: ((Bool) -> Void)?

    var isRunning: Bool { running }

    func start(_ command: [String], directory: URL, environment: [String: String],
               onMessages: @escaping ([[String: Any]]) -> Void, onEnd: @escaping (_ failed: Bool) -> Void) -> Bool {
        guard let start = Self.symbol("flarestack_host_pipe_start"),
              let json = try? JSONSerialization.data(withJSONObject: ["command": command, "environment": environment]) else { return false }
        self.onMessages = onMessages
        self.onEnd = onEnd
        let context = Unmanaged.passRetained(self).toOpaque()
        let callback: Callback = { context, kind, bytes, count in
            guard let context else { return }
            let transport = Unmanaged<WorkerTransport>.fromOpaque(context)
            transport.takeUnretainedValue().received(kind, bytes.map { Data(bytes: $0, count: count) }, count)
            if kind != 0 { transport.release() }
        }
        id = String(decoding: json, as: UTF8.self).withCString { text in
            directory.path.withCString { unsafeBitCast(start, to: Start.self)(text, $0, callback, context) }
        }
        guard id != 0 else {
            Unmanaged<WorkerTransport>.fromOpaque(context).release()
            return false
        }
        running = true
        entry = ProcessCenter.shared.track(L("言語サーバー"), command: command.joined(separator: " "), quit: .stop, stop: { [weak self] in self?.terminate() })
        return true
    }

    private func received(_ kind: Int32, _ data: Data?, _ value: Int) {
        if kind == 0 {
            guard let data, let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            onMessages?([message])
            return
        }
        DispatchQueue.main.async { [self] in
            running = false
            if let entry { ProcessCenter.shared.finish(entry, status: kind == 1 ? Int32(truncatingIfNeeded: value) : nil) }
            entry = nil
            if kind == 2 { Self.disabled = true }
            onEnd?(kind == 2)
            onEnd = nil
            onMessages = nil
        }
    }

    func write(_ body: Data) {
        guard running, let send = Self.symbol("flarestack_host_pipe_send") else { return }
        body.withUnsafeBytes { unsafeBitCast(send, to: Send.self)(id, $0.bindMemory(to: UInt8.self).baseAddress, body.count) }
    }

    func terminate() {
        guard running, let stop = Self.symbol("flarestack_host_pipe_stop") else { return }
        unsafeBitCast(stop, to: Stop.self)(id)
    }
}
