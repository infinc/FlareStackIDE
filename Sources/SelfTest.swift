import Foundation

enum SelfTest {
    static func run(_ arguments: [String]) -> Int32 {
        let folder = URL(fileURLWithPath: arguments.first ?? "plugins").standardizedFileURL
        var failed = 0
        var worker: URL?
        let ids = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        for id in ids {
            let library = folder.appendingPathComponent(id).appendingPathComponent(NativePlugins.binary)
            guard FileManager.default.fileExists(atPath: library.path) else { continue }
            guard let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL) else {
                failed += 1
                print("✗ \(id): \(dlerror().map { String(cString: $0) } ?? "dlopen")")
                continue
            }
            if let message = callEntry(handle, id: id) {
                failed += 1
                print("✗ \(id): \(message)")
                continue
            }
            if worker == nil, dlsym(handle, "flarestack_worker") != nil { worker = library }
            print("✓ \(id)")
            let separate = folder.appendingPathComponent(id).appendingPathComponent(PluginWorker.workerBinary)
            guard FileManager.default.fileExists(atPath: separate.path) else { continue }
            if let message = checkWorker(separate) {
                failed += 1
                print("✗ \(id) の worker.dylib: \(message)")
            } else {
                print("✓ \(id) の worker.dylib（XPC）")
            }
        }
        if let worker {
            if let message = checkWorker(worker) {
                failed += 1
                print("✗ XPC: \(message)")
            } else {
                print("✓ XPC（\(worker.deletingLastPathComponent().lastPathComponent)）")
            }
        } else {
            failed += 1
            print("✗ XPC: flarestack_worker を持つプラグインがありません")
        }
        if let message = checkPipe() {
            failed += 1
            print("✗ XPC の言語サーバー中継: \(message)")
        } else {
            print("✓ XPC の言語サーバー中継")
        }
        print(failed == 0 ? "self-test: 成功" : "self-test: \(failed) 件失敗")
        return failed == 0 ? 0 : 1
    }

    private static func callEntry(_ handle: UnsafeMutableRawPointer, id: String) -> String? {
        if let swift = dlsym(handle, "flarestack_plugin_load") {
            guard let plugin = NativePlugins.selfTestLoad(swift) else { return "flarestack_plugin_load が register を呼びませんでした" }
            return plugin.id == id ? nil : "register した id が \(plugin.id) です"
        }
        if let c = dlsym(handle, "flarestack_plugin_load_c") {
            let status = HostAPI.selfTestLoad(c, id: id)
            return status == 0 ? nil : "flarestack_plugin_load_c が \(status) を返しました"
        }
        return "入口の関数がありません"
    }

    private static var pipeEvents: [Int32] = []
    private static var pipeBody = Data()
    private static let pipeSignal = DispatchSemaphore(value: 0)

    private static func checkPipe() -> String? {
        let body = Data(#"{"ping":1}"#.utf8)
        let id = WorkerPipes.start(["/bin/cat"], directory: nil, environment: [:], callback: { _, kind, bytes, count in
            if kind == WorkerPipes.message, let bytes { SelfTest.pipeBody = Data(bytes: bytes, count: count) }
            SelfTest.pipeEvents.append(kind)
            SelfTest.pipeSignal.signal()
        }, context: nil)
        guard id != 0 else { return "開始できません" }
        WorkerPipes.send(id, body)
        guard pipeSignal.wait(timeout: .now() + 10) == .success, pipeEvents.first == WorkerPipes.message, pipeBody == body else {
            WorkerPipes.stop(id)
            return "送ったメッセージが戻りません（\(pipeEvents)）"
        }
        WorkerPipes.stop(id)
        guard pipeSignal.wait(timeout: .now() + 10) == .success, pipeEvents.last == WorkerPipes.exited else {
            return "終了を受け取れません（\(pipeEvents)）"
        }
        return nil
    }

    private static func checkWorker(_ library: URL) -> String? {
        let staging = PluginStore.directory.appendingPathComponent(".selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        let copy = staging.appendingPathComponent("worker").appendingPathComponent(library.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: library, to: copy)
        } catch { return "コピーできません: \(error.localizedDescription)" }
        let connection = NSXPCConnection(serviceName: PluginWorker.serviceName)
        connection.remoteObjectInterface = WorkerPipes.workerInterface()
        connection.resume()
        defer { connection.invalidate() }
        let done = DispatchSemaphore(value: 0)
        var outcome: String? = "応答がありません（10秒）"
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            outcome = "接続できません: \(error.localizedDescription)"
            done.signal()
        } as? PluginWorkerProtocol
        guard let proxy else { return "ワーカーに接続できません" }
        proxy.run(copy.path, request: Data(#"{"text":"self test"}"#.utf8)) { data, message in
            if let message {
                outcome = message
            } else if let data, (try? JSONSerialization.jsonObject(with: data)) is [String: Any] {
                outcome = nil
            } else {
                outcome = "結果が JSON ではありません"
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 10)
        return outcome
    }
}
