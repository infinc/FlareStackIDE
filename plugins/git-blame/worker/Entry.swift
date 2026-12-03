import Foundation

@_cdecl("flarestack_worker")
public func flarestackWorker(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let value = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? [String: Any] ?? [:]
    guard let text = value["text"] as? String, let path = value["path"] as? String else { return strdup(#"{"error":"bad request"}"#) }
    let lines = BlameCore.run(text: text, path: path)
    let body: [String: Any] = lines.map(BlameCore.encode) ?? ["failed": true]
    let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
