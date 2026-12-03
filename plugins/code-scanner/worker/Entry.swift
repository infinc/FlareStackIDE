import Foundation

private var engines: [String: ScanEngine] = [:]
private let pluginsRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("FlareStackIDE/Plugins").standardizedFileURL.path + "/"

@_cdecl("flarestack_worker")
public func flarestackWorker(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let value = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? [String: Any] ?? [:]
    let reply = { (body: [String: Any]) -> UnsafeMutablePointer<CChar>? in
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        return strdup(String(decoding: data, as: UTF8.self))
    }
    guard let text = value["text"] as? String, let path = value["path"] as? String, let folder = value["folder"] as? String else {
        return reply(["error": "bad request"])
    }
    let resolved = URL(fileURLWithPath: folder).standardizedFileURL.resolvingSymlinksInPath()
    guard (resolved.path + "/").hasPrefix(pluginsRoot) else { return reply(["error": "folder"]) }
    let engine = engines[resolved.path] ?? ScanEngine(folder: resolved)
    guard let engine else { return reply(["error": "main.js"]) }
    engines[resolved.path] = engine
    let items = engine.scan(text: text, path: path, external: value["external"] as? Bool ?? false)
    return reply(["items": items.filter { JSONSerialization.isValidJSONObject($0) }])
}
