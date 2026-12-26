import Foundation

enum WorkerPipes {
    typealias Callback = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<UInt8>?, Int) -> Void
    static let message: Int32 = 0
    static let exited: Int32 = 1
    static let failed: Int32 = 2

    final class Entry {
        let callback: Callback
        let context: UnsafeMutableRawPointer?
        let queue = DispatchQueue(label: "\(appName).worker-pipe")
        let image: HostAPI.Image?
        var open = true

        init(callback: @escaping Callback, context: UnsafeMutableRawPointer?, image: HostAPI.Image?) {
            self.image = image
            self.callback = callback
            self.context = context
        }

        func deliver(_ kind: Int32, _ data: Data = Data(), value: Int = 0) {
            queue.async { [self] in
                guard open else { return }
                if kind != WorkerPipes.message { open = false }
                if data.isEmpty {
                    callback(context, kind, nil, value)
                } else {
                    data.withUnsafeBytes { callback(context, kind, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }
                }
                if !open, let image { HostAPI.leave(image) }
            }
        }
    }

    final class Client: NSObject, PluginWorkerClientProtocol {
        func pipeMessages(_ id: Int, messages: [Data]) {
            guard let entry = WorkerPipes.entry(id) else { return }
            messages.forEach { entry.deliver(WorkerPipes.message, $0, value: $0.count) }
        }

        func pipeExited(_ id: Int, status: Int32) {
            WorkerPipes.remove(id)?.deliver(WorkerPipes.exited, value: Int(status))
        }
    }

    static let client = Client()
    private static let lock = NSLock()
    private static var entries: [Int: Entry] = [:]
    private static var nextID = 1

    static func workerInterface() -> NSXPCInterface {
        let interface = NSXPCInterface(with: PluginWorkerProtocol.self)
        let strings = NSSet(array: [NSArray.self, NSDictionary.self, NSString.self]) as! Set<AnyHashable>
        let start = #selector(PluginWorkerProtocol.startPipe(_:command:directory:environment:reply:))
        interface.setClasses(strings, for: start, argumentIndex: 1, ofReply: false)
        interface.setClasses(strings, for: start, argumentIndex: 3, ofReply: false)
        return interface
    }

    static func clientInterface() -> NSXPCInterface {
        let interface = NSXPCInterface(with: PluginWorkerClientProtocol.self)
        let datas = NSSet(array: [NSArray.self, NSData.self]) as! Set<AnyHashable>
        interface.setClasses(datas, for: #selector(PluginWorkerClientProtocol.pipeMessages(_:messages:)), argumentIndex: 1, ofReply: false)
        return interface
    }

    static func entry(_ id: Int) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]
    }

    @discardableResult
    static func remove(_ id: Int) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries.removeValue(forKey: id)
    }

    static func workerLost() {
        lock.lock()
        let lost = entries.values
        entries = [:]
        lock.unlock()
        lost.forEach { $0.deliver(failed) }
    }

    static func start(_ command: [String], directory: String?, environment: [String: String],
                      callback: @escaping Callback, context: UnsafeMutableRawPointer?, image: HostAPI.Image? = nil) -> Int {
        if let image, !HostAPI.enter(image) { return 0 }
        let entry = Entry(callback: callback, context: context, image: image)
        lock.lock()
        let id = nextID
        nextID += 1
        entries[id] = entry
        lock.unlock()
        let proxy = PluginWorker.connect().remoteObjectProxyWithErrorHandler { _ in
            remove(id)?.deliver(failed)
        } as? PluginWorkerProtocol
        guard let proxy else {
            if remove(id) != nil, let image { HostAPI.leave(image) }
            return 0
        }
        proxy.startPipe(id, command: command, directory: directory, environment: environment) { error in
            if error != nil { remove(id)?.deliver(failed) }
        }
        return id
    }

    static func stopAll(for image: HostAPI.Image) {
        lock.lock()
        let ids = entries.filter { $0.value.image === image }.map(\.key)
        lock.unlock()
        ids.forEach(stop)
    }

    static func send(_ id: Int, _ body: Data) {
        guard entry(id) != nil else { return }
        (PluginWorker.connect().remoteObjectProxy as? PluginWorkerProtocol)?.sendPipe(id, body: body)
    }

    static func stop(_ id: Int) {
        guard entry(id) != nil else { return }
        (PluginWorker.connect().remoteObjectProxy as? PluginWorkerProtocol)?.stopPipe(id)
    }
}

@_cdecl("flarestack_host_pipe_start")
func flarestackHostPipeStart(_ commandJSON: UnsafePointer<CChar>?, _ directory: UnsafePointer<CChar>?,
                             _ callback: WorkerPipes.Callback?, _ context: UnsafeMutableRawPointer?) -> Int {
    guard let callback, let plugin = HostAPI.caller(), PluginStore.installed(plugin)?.permissions?.contains("process") == true,
          let text = HostAPI.text(commandJSON),
          let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
          let command = value["command"] as? [String], !command.isEmpty else { return 0 }
    return WorkerPipes.start(command, directory: HostAPI.text(directory), environment: value["environment"] as? [String: String] ?? [:],
                             callback: callback, context: context, image: HostAPI.callerImage())
}

@_cdecl("flarestack_host_pipe_send")
func flarestackHostPipeSend(_ id: Int, _ bytes: UnsafePointer<UInt8>?, _ count: Int) {
    guard let bytes, count > 0 else { return }
    WorkerPipes.send(id, Data(bytes: bytes, count: count))
}

@_cdecl("flarestack_host_pipe_stop")
func flarestackHostPipeStop(_ id: Int) { WorkerPipes.stop(id) }
