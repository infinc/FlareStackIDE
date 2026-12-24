import Foundation

extension Host {
    static func log(_ message: String) {
        guard let call = function("log", as: (@convention(c) (UnsafePointer<CChar>?) -> Void).self) else { return }
        message.withCString { call($0) }
    }

    static var projectDirectory: String? {
        guard let pointer = function("project_directory", as: (@convention(c) () -> UnsafeMutablePointer<CChar>?).self)?() else { return nil }
        defer { function("free", as: (@convention(c) (UnsafeMutableRawPointer?) -> Void).self)?(pointer) }
        return String(cString: pointer)
    }

    @discardableResult
    static func showList(_ id: String, title: String, items: [[String: Any]], context: UnsafeMutableRawPointer? = nil, _ callback: EventCallback? = nil) -> Bool {
        typealias Show = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, EventCallback?, UnsafeMutableRawPointer?) -> Int32
        guard let call = function("feed_list", as: Show.self), let data = try? JSONSerialization.data(withJSONObject: items) else { return false }
        return id.withCString { id in title.withCString { title in String(decoding: data, as: UTF8.self).withCString { call(id, title, $0, callback, context) } } } == 0
    }
}
