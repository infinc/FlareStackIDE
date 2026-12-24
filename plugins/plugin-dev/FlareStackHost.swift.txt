import Foundation

enum Host {
    typealias Callback = @convention(c) (UnsafeMutableRawPointer?) -> Void
    typealias WorkerReply = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void
    private typealias Lookup = @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?

    private static let lookup: Lookup? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "flarestack_host_symbol")
        .map { unsafeBitCast($0, to: Lookup.self) }

    static func function<T>(_ name: String, as type: T.Type) -> T? {
        guard let lookup, let pointer = name.withCString({ lookup($0) }) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    static var version: Int32 {
        function("api_version", as: (@convention(c) () -> Int32).self)?() ?? 0
    }

    private static func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        defer { function("free", as: (@convention(c) (UnsafeMutableRawPointer?) -> Void).self)?(pointer) }
        return String(cString: pointer)
    }

    static func toast(_ title: String, _ message: String? = nil) {
        guard let call = function("toast", as: (@convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void).self) else { return }
        title.withCString { title in
            if let message { message.withCString { call(title, $0) } } else { call(title, nil) }
        }
    }

    @discardableResult
    static func registerCommand(_ id: String, _ title: String, context: UnsafeMutableRawPointer? = nil, _ callback: Callback) -> Bool {
        typealias Register = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, Callback?, UnsafeMutableRawPointer?) -> Int32
        guard let call = function("register_command", as: Register.self) else { return false }
        return id.withCString { id in title.withCString { call(id, $0, callback, context) } } == 0
    }

    static var currentFile: String? { function("current_file", as: (@convention(c) () -> UnsafeMutablePointer<CChar>?).self).flatMap { take($0()) } }

    static var currentText: String? { function("current_text", as: (@convention(c) () -> UnsafeMutablePointer<CChar>?).self).flatMap { take($0()) } }

    static var selectedText: String? { function("selected_text", as: (@convention(c) () -> UnsafeMutablePointer<CChar>?).self).flatMap { take($0()) } }

    static func setting(_ plugin: String, _ key: String) -> String? {
        typealias Get = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?
        guard let call = function("setting", as: Get.self) else { return nil }
        return plugin.withCString { plugin in key.withCString { take(call(plugin, $0)) } }
    }

    typealias EventCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void

    @discardableResult
    static func registerButton(_ id: String, symbol: String, tip: String, top: Bool = false, context: UnsafeMutableRawPointer? = nil, _ callback: Callback) -> Bool {
        typealias Register = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, Callback?, UnsafeMutableRawPointer?) -> Int32
        guard let call = function(top ? "register_top_button" : "register_button", as: Register.self) else { return false }
        return id.withCString { id in symbol.withCString { symbol in tip.withCString { call(id, symbol, $0, callback, context) } } } == 0
    }

    @discardableResult
    static func onEvent(_ name: String, context: UnsafeMutableRawPointer? = nil, _ callback: EventCallback) -> Bool {
        typealias Listen = @convention(c) (UnsafePointer<CChar>?, EventCallback?, UnsafeMutableRawPointer?) -> Int32
        guard let call = function("on_event", as: Listen.self) else { return false }
        return name.withCString { call($0, callback, context) } == 0
    }

    @discardableResult
    static func showFeed(_ id: String, title: String, text: String) -> Bool {
        typealias Show = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32
        guard let call = function("feed_show", as: Show.self) else { return false }
        return id.withCString { id in title.withCString { title in text.withCString { call(id, title, $0) } } } == 0
    }

    static func hideFeed(_ id: String) {
        guard let call = function("feed_hide", as: (@convention(c) (UnsafePointer<CChar>?) -> Void).self) else { return }
        id.withCString { call($0) }
    }

    @discardableResult
    static func setLineMarks(_ marks: [(line: Int, color: String)]) -> Bool {
        guard let call = function("set_line_marks", as: (@convention(c) (UnsafePointer<CChar>?) -> Int32).self) else { return false }
        let list = marks.map { ["line": $0.line, "color": $0.color] as [String: Any] }
        let json = (try? JSONSerialization.data(withJSONObject: list)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return json.withCString { call($0) } == 0
    }

    @discardableResult
    static func setRangeMarks(_ marks: [(location: Int, length: Int)], color: String, alpha: Double = 0.3, publishLines: Bool = false) -> Bool {
        guard let call = function("set_range_marks", as: (@convention(c) (UnsafePointer<CChar>?, Int32) -> Int32).self) else { return false }
        let list = marks.map { ["location": $0.location, "length": $0.length, "color": color, "alpha": alpha] as [String: Any] }
        let json = (try? JSONSerialization.data(withJSONObject: list)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return json.withCString { call($0, publishLines ? 1 : 0) } == 0
    }

    static func perform(_ action: String) -> Int32 {
        guard let call = function("perform", as: (@convention(c) (UnsafePointer<CChar>?) -> Int32).self) else { return -1 }
        return action.withCString { call($0) }
    }

    static func focus(mode: Int32, columns: Int, fullScreen: Bool) -> Int32 {
        guard let call = function("focus", as: (@convention(c) (Int32, Int32, Int32) -> Int32).self) else { return -1 }
        return call(mode, Int32(clamping: columns), fullScreen ? 1 : 0)
    }

    @discardableResult
    static func setButtonActive(_ id: String, _ active: Bool) -> Bool {
        guard let call = function("set_button_active", as: (@convention(c) (UnsafePointer<CChar>?, Int32) -> Int32).self) else { return false }
        return id.withCString { call($0, active ? 1 : 0) } == 0
    }

    static func postEvent(_ name: String, _ json: String = "{}") {
        guard let call = function("post_event", as: (@convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void).self) else { return }
        name.withCString { name in json.withCString { call(name, $0) } }
    }

    struct SelectedLines {
        let location: Int, length: Int, rangeLocation: Int, rangeLength: Int
        let text: String
        let endsWithNewline: Bool
    }

    static var selectedLines: SelectedLines? {
        guard let call = function("selected_lines", as: (@convention(c) () -> UnsafeMutablePointer<CChar>?).self),
              let json = take(call()),
              let value = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let location = value["location"] as? Int, let length = value["length"] as? Int,
              let rangeLocation = value["rangeLocation"] as? Int, let rangeLength = value["rangeLength"] as? Int,
              let text = value["text"] as? String else { return nil }
        return SelectedLines(location: location, length: length, rangeLocation: rangeLocation, rangeLength: rangeLength,
                             text: text, endsWithNewline: value["endsWithNewline"] as? Bool ?? false)
    }

    @discardableResult
    static func replaceRange(location: Int, length: Int, with text: String, selectLocation: Int, selectLength: Int, undoName: String) -> Bool {
        typealias Replace = @convention(c) (Int32, Int32, UnsafePointer<CChar>?, Int32, Int32, UnsafePointer<CChar>?) -> Int32
        guard let call = function("replace_range", as: Replace.self) else { return false }
        return text.withCString { text in
            undoName.withCString { call(Int32(clamping: location), Int32(clamping: length), text, Int32(clamping: selectLocation), Int32(clamping: selectLength), $0) }
        } == 0
    }

    static func workerCall(_ plugin: String, _ json: String, context: UnsafeMutableRawPointer?, _ reply: WorkerReply) {
        typealias Call = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, WorkerReply?, UnsafeMutableRawPointer?) -> Void
        guard let call = function("worker_call", as: Call.self) else { return }
        plugin.withCString { plugin in json.withCString { call(plugin, $0, reply, context) } }
    }
}

enum WorkerJSON {
    static func decode(_ pointer: UnsafePointer<CChar>) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(String(cString: pointer).utf8))) as? [String: Any] ?? [:]
    }

    static func encode(_ value: [String: Any]) -> UnsafeMutablePointer<CChar>? {
        let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8)
        return strdup(String(decoding: data, as: UTF8.self))
    }
}
