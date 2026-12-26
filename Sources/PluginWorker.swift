import Foundation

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

enum PluginWorker {
    static let serviceName = "com.flarestackide.app.PluginHost"
    private static var connection: NSXPCConnection?

    private static func failure(_ message: String) -> Error {
        NSError(domain: appName, code: 2, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func connect() -> NSXPCConnection {
        if let connection { return connection }
        let made = NSXPCConnection(serviceName: serviceName)
        made.remoteObjectInterface = WorkerPipes.workerInterface()
        made.exportedInterface = WorkerPipes.clientInterface()
        made.exportedObject = WorkerPipes.client
        made.interruptionHandler = { WorkerPipes.workerLost() }
        made.invalidationHandler = {
            WorkerPipes.workerLost()
            DispatchQueue.main.async { connection = nil }
        }
        made.resume()
        connection = made
        return made
    }

    static let workerBinary = "worker.dylib"
    private static var verifiedWorkers: [String: String] = [:]

    static func hasWorker(_ id: String) -> Bool { PluginStore.installed(id)?.files?.contains(workerBinary) == true }

    private static func library(_ id: String, info: PluginInfo) -> String? {
        let folder = HostAPI.image(id).map { URL(fileURLWithPath: $0.path).deletingLastPathComponent() } ?? PluginStore.folder(id)
        let separate = info.files?.contains(workerBinary) == true
        let path = folder.appendingPathComponent(separate ? workerBinary : NativePlugins.binary).path
        guard separate || PluginDev.isDevelopment(folder) else { return path }
        let revision = PluginStore.revision(id)
        if verifiedWorkers[path] != revision {
            guard PluginDev.isDevelopment(folder) && PluginDev.folder(id)?.path != folder.path
                    || PluginDev.trustIssue(id, info: info, files: [workerBinary]) == nil else { return nil }
            verifiedWorkers[path] = revision
        }
        return path
    }

    static func call(_ id: String, _ request: [String: Any], completion: @escaping (Result<[String: Any], Error>) -> Void) {
        let finish = { (result: Result<[String: Any], Error>) in DispatchQueue.main.async { completion(result) } }
        guard !PluginGuard.isDisabled(id), let info = PluginStore.installed(id), info.isNative else {
            return finish(.failure(failure("\(id) は使えません")))
        }
        guard let body = try? JSONSerialization.data(withJSONObject: request) else { return finish(.failure(failure("要求を JSON にできません"))) }
        guard let library = library(id, info: info) else { return finish(.failure(failure("\(info.name) のワーカーの署名を確かめられません"))) }
        var done = false
        let proxy = connect().remoteObjectProxyWithErrorHandler { error in
            DispatchQueue.main.async {
                guard !done else { return }
                done = true
                if (error as NSError).code == NSXPCConnectionInterrupted { PluginGuard.workerCrashed(info) }
                completion(.failure(failure("\(info.name) の処理が異常終了しました（\(appName) 本体は動き続けます）")))
            }
        } as? PluginWorkerProtocol
        guard let proxy else { return finish(.failure(failure("ワーカーに接続できません"))) }
        proxy.run(library, request: body) { data, message in
            DispatchQueue.main.async {
                guard !done else { return }
                done = true
                if let message { return completion(.failure(failure(message))) }
                let value = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                completion(.success(value))
            }
        }
    }
}
