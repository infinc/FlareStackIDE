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
            let entry = dlsym(handle, "flarestack_plugin_load") ?? dlsym(handle, "flarestack_plugin_load_c")
            if entry == nil {
                failed += 1
                print("✗ \(id): 入口の関数がありません")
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
        print(failed == 0 ? "self-test: 成功" : "self-test: \(failed) 件失敗")
        return failed == 0 ? 0 : 1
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
        connection.remoteObjectInterface = NSXPCInterface(with: PluginWorkerProtocol.self)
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
