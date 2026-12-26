import Foundation

enum CAPIWatchdog {
    static let slowLimit: TimeInterval = 1.0
    static let hangLimit: TimeInterval = 8.0
    static let maxStrikes = 3
    private static let lock = NSLock()
    private static var running: [Int: (plugin: String, start: Date, noted: Bool)] = [:]
    private static var serial = 0
    private static var strikes: [String: Int] = [:]
    private static var timer: DispatchSourceTimer?

    static func run(_ plugin: String, _ body: () -> Void) {
        guard !PluginGuard.isDisabled(plugin) else { return }
        let image = HostAPI.image(plugin)
        if let image, !HostAPI.enter(image) { return }
        defer { if let image { HostAPI.leave(image) } }
        let token = begin(plugin)
        body()
        let elapsed = end(token)
        if elapsed > slowLimit { slow(plugin, elapsed) }
    }

    static func reset(_ plugin: String) {
        lock.lock(); defer { lock.unlock() }
        strikes[plugin] = nil
    }

    static func strikeCount(_ plugin: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return strikes[plugin] ?? 0
    }

    static func record(_ plugin: String, elapsed: TimeInterval) -> Bool {
        guard elapsed > slowLimit else { return false }
        lock.lock(); defer { lock.unlock() }
        strikes[plugin, default: 0] += 1
        return strikes[plugin]! >= maxStrikes
    }

    private static func begin(_ plugin: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        serial += 1
        running[serial] = (plugin, Date(), false)
        if timer == nil {
            let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            source.schedule(deadline: .now() + 2, repeating: 2)
            source.setEventHandler { checkHangs() }
            source.resume()
            timer = source
        }
        return serial
    }

    private static func end(_ token: Int) -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        guard let entry = running.removeValue(forKey: token) else { return 0 }
        return Date().timeIntervalSince(entry.start)
    }

    private static func checkHangs() {
        lock.lock()
        var hung: [String] = []
        for (token, entry) in running where !entry.noted && Date().timeIntervalSince(entry.start) > hangLimit {
            running[token]?.noted = true
            hung.append(entry.plugin)
        }
        lock.unlock()
        hung.forEach { PluginGuard.noteHang($0) }
    }

    private static func slow(_ plugin: String, _ elapsed: TimeInterval) {
        guard record(plugin, elapsed: elapsed) else { return }
        PluginGuard.stopSlow(plugin)
    }
}
