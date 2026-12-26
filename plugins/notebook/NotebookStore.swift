import CryptoKit
import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class NotebookStore {
    enum Outcome: Equatable { case saved, unchanged, conflict, failed(String) }

    let url: URL
    private let target: URL
    private(set) var disk: String?
    private(set) var conflict = false
    private(set) var swapUnsupported = false
    var beforeSwap: (() -> Void)?
    var swap: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_SWAP)) == 0 ? 0 : errno }
    private var stashedFailure = false

    init(url: URL) {
        self.url = url
        target = url.resolvingSymlinksInPath()
    }

    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    func read() throws -> Data {
        let data = try Data(contentsOf: target)
        disk = Self.hash(data)
        conflict = false
        return data
    }

    var current: Data? { try? Data(contentsOf: target) }

    var changedOutside: Bool { current.map(Self.hash) != disk }

    func markConflict() { conflict = true }

    func acceptDisk() {
        disk = current.map(Self.hash)
        conflict = false
    }

    func save(_ data: Data) -> Outcome {
        guard !conflict else { return .conflict }
        let next = Self.hash(data)
        let before = current
        guard before.map(Self.hash) == disk else {
            conflict = true
            return .conflict
        }
        if next == disk { return .unchanged }
        do {
            guard try write(data, replacing: before) else {
                conflict = true
                return .conflict
            }
        } catch {
            stashedFailure = Recovery.stash(url, text: String(decoding: data, as: UTF8.self), reason: error.localizedDescription) || stashedFailure
            return .failed(error.localizedDescription)
        }
        disk = next
        if stashedFailure {
            Recovery.clear(url)
            stashedFailure = false
        }
        LocalHistory.record(url, data: data, previous: before)
        return .saved
    }

    private func write(_ data: Data, replacing before: Data?) throws -> Bool {
        let fm = FileManager.default
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
        var keep = false
        defer { if !keep { try? fm.removeItem(at: temporary) } }
        try data.write(to: temporary, options: .withoutOverwriting)
        guard before != nil else {
            beforeSwap?()
            guard renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { return false }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return true
        }
        _ = copyfile(target.path, temporary.path, nil, copyfile_flags_t(COPYFILE_SECURITY | COPYFILE_XATTR))
        beforeSwap?()
        let code = swap(temporary.path, target.path)
        if code == ENOTSUP || code == EINVAL {
            swapUnsupported = true
            guard current.map(Self.hash) == disk else { return false }
            try data.write(to: target, options: .atomic)
            return true
        }
        if code == ENOENT { return false }
        guard code == 0 else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        if (try? Data(contentsOf: temporary)).map(Self.hash) == disk { return true }
        if swap(temporary.path, target.path) != 0 || (try? Data(contentsOf: temporary)) != data {
            keep = true
            throw NSError(domain: appName, code: 1, userInfo: [NSLocalizedDescriptionKey: "保存中にファイルが変わりました。もう一方の内容は「\(temporary.lastPathComponent)」に残しています。"])
        }
        return false
    }
}
