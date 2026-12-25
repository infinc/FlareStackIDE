import AppKit

final class StorageWatch {
    private var token: NSObjectProtocol?
    private weak var storage: NSTextStorage?
    private let handler: (NSTextStorage) -> Void

    init(_ storage: NSTextStorage? = nil, handler: @escaping (NSTextStorage) -> Void) {
        self.handler = handler
        watch(storage)
    }

    var isWatching: Bool { token != nil && storage != nil }

    func watch(_ next: NSTextStorage?) {
        guard next !== storage || token == nil else { return }
        stop()
        guard let next else { return }
        storage = next
        token = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: next, queue: nil) { [weak self, weak next] _ in
            guard let self, let next, next.editedMask.contains(.editedCharacters) else { return }
            self.handler(next)
        }
    }

    func stop() {
        if let token { NotificationCenter.default.removeObserver(token) }
        token = nil
        storage = nil
    }

    deinit { stop() }
}
