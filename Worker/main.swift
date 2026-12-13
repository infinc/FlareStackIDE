import Foundation
import XPC

@objc(FlareStackPluginWorker) protocol PluginWorkerProtocol {
    func run(_ library: String, request: Data, reply: @escaping (Data?, String?) -> Void)
    func startPipe(_ id: Int, command: [String], directory: String?, environment: [String: String], reply: @escaping (String?) -> Void)
    func sendPipe(_ id: Int, body: Data)
    func stopPipe(_ id: Int)
}

@objc(FlareStackPluginWorkerClient) protocol PluginWorkerClientProtocol {
    func pipeMessages(_ id: Int, messages: [Data])
    func pipeExited(_ id: Int, status: Int32)
}

enum Interfaces {
    static func worker() -> NSXPCInterface {
        let interface = NSXPCInterface(with: PluginWorkerProtocol.self)
        let strings = NSSet(array: [NSArray.self, NSDictionary.self, NSString.self]) as! Set<AnyHashable>
        interface.setClasses(strings, for: #selector(PluginWorkerProtocol.startPipe(_:command:directory:environment:reply:)), argumentIndex: 1, ofReply: false)
        interface.setClasses(strings, for: #selector(PluginWorkerProtocol.startPipe(_:command:directory:environment:reply:)), argumentIndex: 3, ofReply: false)
        return interface
    }

    static func client() -> NSXPCInterface {
        let interface = NSXPCInterface(with: PluginWorkerClientProtocol.self)
        let datas = NSSet(array: [NSArray.self, NSData.self]) as! Set<AnyHashable>
        interface.setClasses(datas, for: #selector(PluginWorkerClientProtocol.pipeMessages(_:messages:)), argumentIndex: 1, ofReply: false)
        return interface
    }
}

final class ServerPipe {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let queue = DispatchQueue(label: "FlareStackPluginHost.pipe")
    private var buffer = Data()

    func start(_ command: [String], directory: String?, environment: [String: String],
               onMessages: @escaping ([Data]) -> Void, onExit: @escaping (Int32) -> Void) -> String? {
        guard let executable = command.first, executable.hasPrefix("/") else { return "コマンドがありません" }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(command.dropFirst())
        process.currentDirectoryURL = directory.map { URL(fileURLWithPath: $0) }
        process.environment = environment.isEmpty ? nil : environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async {
                guard let self, !data.isEmpty else { return }
                self.buffer.append(data)
                let bodies = Self.split(&self.buffer)
                if !bodies.isEmpty { onMessages(bodies) }
            }
        }
        process.terminationHandler = { [weak self] process in
            self?.output.fileHandleForReading.readabilityHandler = nil
            let status = process.terminationStatus
            self?.queue.async { onExit(status) }
        }
        do { try process.run() } catch { return error.localizedDescription }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        return nil
    }

    func send(_ body: Data) {
        let handle = input.fileHandleForWriting
        let process = process
        queue.async {
            guard process.isRunning else { return }
            var data = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
            data.append(body)
            try? handle.write(contentsOf: data)
        }
    }

    func stop() { if process.isRunning { process.terminate() } }

    static func split(_ buffer: inout Data) -> [Data] {
        var bodies: [Data] = []
        while let separator = buffer.range(of: Data("\r\n\r\n".utf8)) {
            let header = String(decoding: buffer[buffer.startIndex..<separator.lowerBound], as: UTF8.self)
            guard let line = header.split(separator: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }),
                  let length = Int(line.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) else {
                buffer.removeSubrange(buffer.startIndex..<separator.upperBound)
                continue
            }
            let start = separator.upperBound
            guard buffer.distance(from: start, to: buffer.endIndex) >= length else { break }
            let end = buffer.index(start, offsetBy: length)
            bodies.append(Data(buffer[start..<end]))
            buffer = Data(buffer[end...])
        }
        return bodies
    }
}

final class Worker: NSObject, PluginWorkerProtocol {
    private typealias Entry = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
    private static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FlareStackIDE/Plugins").standardizedFileURL.path + "/"
    private static var handles: [String: UnsafeMutableRawPointer] = [:]
    private static let lock = NSLock()
    weak var connection: NSXPCConnection?
    private var pipes: [Int: ServerPipe] = [:]
    private let pipeLock = NSLock()

    func run(_ library: String, request: Data, reply: @escaping (Data?, String?) -> Void) {
        let path = URL(fileURLWithPath: library).standardizedFileURL.resolvingSymlinksInPath().path
        guard path.hasPrefix(Self.root), (path.hasSuffix("/plugin.dylib") || path.hasSuffix("/worker.dylib")) else { return reply(nil, "読み込めない場所です") }
        Self.lock.lock()
        let cached = Self.handles[path] ?? dlopen(path, RTLD_NOW | RTLD_LOCAL)
        if let cached { Self.handles[path] = cached }
        Self.lock.unlock()
        guard let handle = cached else { return reply(nil, dlerror().map { String(cString: $0) } ?? "dlopen") }
        guard let symbol = dlsym(handle, "flarestack_worker") else { return reply(nil, "flarestack_worker がありません") }
        let text = String(decoding: request, as: UTF8.self)
        let result = text.withCString { unsafeBitCast(symbol, to: Entry.self)($0) }
        guard let result else { return reply(nil, "ワーカーが結果を返しませんでした") }
        defer { free(result) }
        reply(Data(String(cString: result).utf8), nil)
    }

    func startPipe(_ id: Int, command: [String], directory: String?, environment: [String: String], reply: @escaping (String?) -> Void) {
        let pipe = ServerPipe()
        let client = connection?.remoteObjectProxy as? PluginWorkerClientProtocol
        let error = pipe.start(command, directory: directory, environment: environment,
                               onMessages: { client?.pipeMessages(id, messages: $0) },
                               onExit: { [weak self] status in
                                   self?.remove(id)
                                   client?.pipeExited(id, status: status)
                               })
        if error == nil {
            pipeLock.lock()
            pipes[id] = pipe
            pipeLock.unlock()
            xpc_transaction_begin()
        }
        reply(error)
    }

    func sendPipe(_ id: Int, body: Data) { pipe(id)?.send(body) }

    func stopPipe(_ id: Int) { pipe(id)?.stop() }

    func stopAll() {
        pipeLock.lock()
        let all = Array(pipes.values)
        pipeLock.unlock()
        all.forEach { $0.stop() }
    }

    private func pipe(_ id: Int) -> ServerPipe? {
        pipeLock.lock()
        defer { pipeLock.unlock() }
        return pipes[id]
    }

    private func remove(_ id: Int) {
        pipeLock.lock()
        let removed = pipes.removeValue(forKey: id)
        pipeLock.unlock()
        if removed != nil { xpc_transaction_end() }
    }
}

final class Delegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let worker = Worker()
        worker.connection = connection
        connection.exportedInterface = Interfaces.worker()
        connection.exportedObject = worker
        connection.remoteObjectInterface = Interfaces.client()
        connection.invalidationHandler = { worker.stopAll() }
        connection.resume()
        return true
    }
}

let delegate = Delegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
