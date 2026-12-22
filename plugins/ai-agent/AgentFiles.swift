import CryptoKit
import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

struct AgentEdit {
    let path: URL
    let relative: String
    let originalHash: String?
    let original: Data?
    let proposedContent: Data
    let format: TextFormat

    var isNew: Bool { originalHash == nil }
    var originalText: String { original.flatMap { TextFile.read($0, encoding: format.encoding)?.text } ?? "" }
    var proposedText: String { TextFile.read(proposedContent, encoding: format.encoding)?.text ?? "" }
}

struct AgentFileError: LocalizedError, Equatable {
    enum Kind { case outside, missing, changed, exists, unsupported, unreadable, tooLarge, conflict, moved, system }
    let kind: Kind
    let message: String
    var errorDescription: String? { message }

    static func system(_ action: String, _ code: Int32 = errno) -> AgentFileError {
        AgentFileError(kind: .system, message: "\(action)に失敗しました。\(String(cString: strerror(code)))")
    }
}

final class AgentRoot {
    let path: String
    private let device: dev_t
    private let inode: ino_t
    static let maxFileSize = ProjectSearch.maxFileSize
    var beforeSwap: (() -> Void)?

    static func realPath(_ path: String) -> String? {
        guard let pointer = realpath(path, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }

    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    init(_ url: URL) throws {
        guard let real = Self.realPath(url.path) else { throw AgentFileError(kind: .missing, message: "プロジェクトのフォルダが見つかりません。") }
        var info = stat()
        guard lstat(real, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw AgentFileError(kind: .missing, message: "プロジェクトのフォルダが見つかりません。") }
        path = real
        device = info.st_dev
        inode = info.st_ino
    }

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    func url(_ relative: String) -> URL { relative.isEmpty ? url : url.appendingPathComponent(relative) }

    func open() throws -> Int32 {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw AgentFileError(kind: .moved, message: "プロジェクトのフォルダを開けません。移動か変更された可能性があります。") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == device, info.st_ino == inode else {
            close(fd)
            throw AgentFileError(kind: .moved, message: "プロジェクトのフォルダが別のフォルダに入れ替わっています。")
        }
        return fd
    }

    func resolve(_ input: String) throws -> String {
        let outside = AgentFileError(kind: .outside, message: "プロジェクトの外のパスは使えません。")
        guard !input.contains("\0") else { throw outside }
        var text = input
        if text.hasPrefix("/") {
            guard text == path || text.hasPrefix(path + "/") else { throw outside }
            text = String(text.dropFirst(path.count))
        }
        let parts = text.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.contains(".."), !parts.contains("~") else { throw outside }
        guard !parts.isEmpty else { return "" }
        var existing = parts
        var rest: [String] = []
        while true {
            let candidate = ([path] + existing).joined(separator: "/")
            var info = stat()
            if lstat(candidate, &info) == 0 {
                guard let real = Self.realPath(candidate) else { throw outside }
                guard real == path || real.hasPrefix(path + "/") else { throw outside }
                let head = String(real.dropFirst(path.count)).split(separator: "/").map(String.init)
                return (head + rest).joined(separator: "/")
            }
            guard let last = existing.popLast() else { throw outside }
            rest.insert(last, at: 0)
        }
    }

    private static func split(_ relative: String) -> (folder: String, name: String) {
        let text = relative as NSString
        return (text.deletingLastPathComponent, text.lastPathComponent)
    }

    private func parent(_ relative: String, create: Bool) throws -> (fd: Int32, name: String) {
        let (folder, name) = Self.split(relative)
        guard !name.isEmpty, name != ".", name != ".." else { throw AgentFileError(kind: .outside, message: "ファイル名が正しくありません。") }
        var current = try open()
        for part in folder.split(separator: "/").map(String.init) {
            var next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0, errno == ENOENT, create {
                if mkdirat(current, part, 0o755) != 0, errno != EEXIST {
                    let code = errno
                    close(current)
                    throw AgentFileError.system("フォルダの作成", code)
                }
                next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            let code = errno
            close(current)
            guard next >= 0 else {
                if code == ENOENT { throw AgentFileError(kind: .missing, message: "フォルダが見つかりません。") }
                if code == ELOOP || code == ENOTDIR { throw AgentFileError(kind: .outside, message: "フォルダがリンクに変わっています。") }
                throw AgentFileError.system("フォルダを開く操作", code)
            }
            current = next
        }
        return (current, name)
    }

    private func verifyParent(_ fd: Int32, _ relative: String) throws {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { throw AgentFileError.system("フォルダの確認") }
        let actual = String(cString: buffer)
        let expected = url(Self.split(relative).folder).path
        guard actual.precomposedStringWithCanonicalMapping.lowercased() == expected.precomposedStringWithCanonicalMapping.lowercased() else {
            throw AgentFileError(kind: .moved, message: "フォルダが移動されています。")
        }
        close(try open())
    }

    private static func contents(_ folder: Int32, _ name: String, limit: Int) throws -> (data: Data, fd: Int32) {
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            switch errno {
            case ENOENT: throw AgentFileError(kind: .missing, message: "ファイルが見つかりません。")
            case ELOOP: throw AgentFileError(kind: .outside, message: "ファイルがリンクに変わっています。")
            default: throw AgentFileError.system("ファイルを開く操作")
            }
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            throw AgentFileError(kind: .unreadable, message: "通常のファイルではありません。")
        }
        guard info.st_size <= off_t(limit) else {
            close(fd)
            throw AgentFileError(kind: .tooLarge, message: "ファイルが大きすぎます。")
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else {
                let failure = AgentFileError.system("読み取り")
                close(fd)
                throw failure
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
            if data.count > limit {
                close(fd)
                throw AgentFileError(kind: .tooLarge, message: "ファイルが大きすぎます。")
            }
        }
        return (data, fd)
    }

    func read(_ relative: String, limit: Int = AgentRoot.maxFileSize) throws -> Data {
        let (folder, name) = try parent(relative, create: false)
        defer { close(folder) }
        let (data, fd) = try Self.contents(folder, name, limit: limit)
        close(fd)
        return data
    }

    func exists(_ relative: String) -> Bool {
        var info = stat()
        return lstat(url(relative).path, &info) == 0
    }

    private static func rename(_ folder: Int32, _ from: String, _ to: String, _ flags: Int32) -> Int32 {
        renameatx_np(folder, from, folder, to, UInt32(flags)) == 0 ? 0 : errno
    }

    func apply(_ edit: AgentEdit) throws {
        let changed = AgentFileError(kind: .changed, message: "編集案を作った後に、ファイルが変更されています。")
        let unsupported = AgentFileError(kind: .unsupported, message: "この場所では安全な入れ替えができないため、反映しませんでした。")
        let (folder, name) = try parent(edit.relative, create: edit.isNew)
        defer { close(folder) }
        var source: Int32 = -1
        if let hash = edit.originalHash {
            let current: (data: Data, fd: Int32)
            do { current = try Self.contents(folder, name, limit: max(Self.maxFileSize, edit.original?.count ?? 0)) } catch let error as AgentFileError {
                throw error.kind == .missing || error.kind == .tooLarge ? changed : error
            }
            source = current.fd
            guard Self.hash(current.data) == hash else {
                close(source)
                throw changed
            }
        }
        defer { if source >= 0 { close(source) } }

        let temporary = ".flarestack-agent-\(UUID().uuidString)"
        let output = openat(folder, temporary, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw AgentFileError.system("一時ファイルの作成") }
        var cleanup = true
        defer { if cleanup { unlinkat(folder, temporary, 0) } }
        do {
            defer { close(output) }
            try Self.write(edit.proposedContent, to: output)
            if source >= 0 {
                guard fcopyfile(source, output, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else { throw AgentFileError.system("ファイルの権限の引き継ぎ") }
                var now = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_NOW)), timespec(tv_sec: 0, tv_nsec: Int(UTIME_NOW))]
                futimens(output, &now)
            } else {
                fchmod(output, 0o644)
            }
            guard fsync(output) == 0 else { throw AgentFileError.system("書き込み") }
        }
        beforeSwap?()
        try verifyParent(folder, edit.relative)

        guard let hash = edit.originalHash else {
            switch Self.rename(folder, temporary, name, Int32(RENAME_EXCL)) {
            case 0: cleanup = false
            case EEXIST: throw AgentFileError(kind: .exists, message: "同じ名前のファイルが既にあるため、作成しませんでした。")
            case ENOTSUP, EINVAL: throw unsupported
            case let code: throw AgentFileError.system("ファイルの作成", code)
            }
            return
        }
        switch Self.rename(folder, temporary, name, Int32(RENAME_SWAP)) {
        case 0: break
        case ENOENT: throw changed
        case ENOTSUP, EINVAL: throw unsupported
        case let code: throw AgentFileError.system("ファイルの入れ替え", code)
        }
        cleanup = false
        if Self.matches(folder, temporary, hash) {
            unlinkat(folder, temporary, 0)
            return
        }
        guard Self.rename(folder, temporary, name, Int32(RENAME_SWAP)) == 0 else {
            throw AgentFileError(kind: .conflict, message: "反映中にファイルが変わりました。元の内容は「\(temporary)」に残しています。")
        }
        guard Self.matches(folder, temporary, Self.hash(edit.proposedContent)) else {
            throw AgentFileError(kind: .conflict, message: "反映中にファイルが変わりました。もう一方の内容は「\(temporary)」に残しています。")
        }
        unlinkat(folder, temporary, 0)
        throw changed
    }

    private static func matches(_ folder: Int32, _ name: String, _ hash: String) -> Bool {
        guard let (data, fd) = try? contents(folder, name, limit: 50_000_000) else { return false }
        close(fd)
        return Self.hash(data) == hash
    }

    private static func write(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw AgentFileError.system("書き込み") }
                offset += count
            }
        }
    }

    func revert(_ edit: AgentEdit) throws {
        let current = Self.hash(edit.proposedContent)
        guard let original = edit.original else {
            guard (try? read(edit.relative, limit: 50_000_000)).map(Self.hash) == current else {
                throw AgentFileError(kind: .changed, message: "反映した後に、ファイルが変更されています。")
            }
            try FileManager.default.trashItem(at: edit.path, resultingItemURL: nil)
            return
        }
        try apply(AgentEdit(path: edit.path, relative: edit.relative, originalHash: current, original: edit.proposedContent,
                            proposedContent: original, format: edit.format))
    }
}
