import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

enum AgentTree {
    static func files(_ root: AgentRoot, limit: Int = 20_000) -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return [] }
        var result: [String] = []
        while let path = walker.nextObject() as? String {
            if ProjectSearch.skipped.contains((path as NSString).lastPathComponent) {
                walker.skipDescendants()
                continue
            }
            if walker.fileAttributes?[.type] as? FileAttributeType == .typeRegular { result.append(path) }
            if result.count >= limit { break }
        }
        return result.sorted()
    }
}

struct AgentSnapshot {
    struct Item {
        let size: off_t
        let modified: timespec
        let inode: ino_t
        let data: Data?
    }

    let items: [String: Item]
    static let maxTotal = 100_000_000

    static func take(_ root: AgentRoot, previous: AgentSnapshot? = nil) -> AgentSnapshot {
        var items: [String: Item] = [:]
        var total = 0
        for path in AgentTree.files(root) {
            autoreleasepool {
                var info = stat()
                guard lstat(root.url(path).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return }
                if let old = previous?.items[path], old.size == info.st_size, old.inode == info.st_ino,
                   old.modified.tv_sec == info.st_mtimespec.tv_sec, old.modified.tv_nsec == info.st_mtimespec.tv_nsec {
                    items[path] = old
                    return
                }
                var data: Data?
                if info.st_size <= off_t(AgentRoot.maxFileSize), total + Int(info.st_size) <= maxTotal,
                   !ProjectSearch.binaryExtensions.contains((path as NSString).pathExtension.lowercased()),
                   let read = try? root.read(path), !read.prefix(4096).contains(0) {
                    data = read
                    total += read.count
                }
                items[path] = Item(size: info.st_size, modified: info.st_mtimespec, inode: info.st_ino, data: data)
            }
        }
        return AgentSnapshot(items: items)
    }
}

struct AgentCommandChange {
    enum Kind: String { case created = "作成", modified = "変更", deleted = "削除" }
    let kind: Kind
    let relative: String
    let before: Data?
    let after: Data?

    var undoable: Bool {
        switch kind {
        case .created: return after != nil
        case .modified: return before != nil && after != nil
        case .deleted: return before != nil
        }
    }

    static func between(_ before: AgentSnapshot, _ after: AgentSnapshot) -> [AgentCommandChange] {
        Set(before.items.keys).union(after.items.keys).sorted().compactMap { path in
            switch (before.items[path], after.items[path]) {
            case let (old?, new?):
                if let a = old.data, let b = new.data, a == b { return nil }
                if old.size == new.size, old.inode == new.inode, old.modified.tv_sec == new.modified.tv_sec, old.modified.tv_nsec == new.modified.tv_nsec { return nil }
                return AgentCommandChange(kind: .modified, relative: path, before: old.data, after: new.data)
            case let (old?, nil): return AgentCommandChange(kind: .deleted, relative: path, before: old.data, after: nil)
            case let (nil, new?): return AgentCommandChange(kind: .created, relative: path, before: nil, after: new.data)
            case (nil, nil): return nil
            }
        }
    }

    func undo(_ root: AgentRoot) throws {
        guard undoable else { throw AgentFileError(kind: .unsupported, message: "この変更は取り消せません。") }
        let path = root.url(relative)
        switch kind {
        case .created, .modified:
            try root.revert(AgentEdit(path: path, relative: relative, originalHash: before.map(AgentRoot.hash), original: before,
                                      proposedContent: after ?? Data(), format: TextFormat()))
        case .deleted:
            try root.apply(AgentEdit(path: path, relative: relative, originalHash: nil, original: nil, proposedContent: before ?? Data(), format: TextFormat()))
        }
    }
}

final class AgentCommand {
    struct Result {
        var status: Int32 = -1
        var output = ""
        var timedOut = false
        var stopped = false
    }

    private let lock = NSLock()
    private var cancelled = false
    static let timeout: TimeInterval = 600
    static let outputLimit = 30_000

    func cancel() { lock.withLock { cancelled = true } }
    private var isCancelled: Bool { lock.withLock { cancelled } }

    static func environment(path: String, base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let allowed: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG"]
        var result = base.filter { allowed.contains($0.key) || $0.key.hasPrefix("LC_") }
        if result["LANG"] == nil, result["LC_ALL"] == nil { result["LC_CTYPE"] = "UTF-8" }
        result["PATH"] = path
        result["TERM"] = "dumb"
        result["NO_COLOR"] = "1"
        return result
    }

    func run(_ command: String, root: AgentRoot, environment: [String: String], timeout: TimeInterval = AgentCommand.timeout) throws -> Result {
        let folder = try root.open()
        defer { close(folder) }
        var pipes: [Int32] = [-1, -1]
        guard pipe(&pipes) == 0 else { throw AgentFileError.system("コマンドの起動") }
        let reader = pipes[0]
        defer { close(reader) }
        _ = fcntl(reader, F_SETFD, FD_CLOEXEC)
        _ = fcntl(pipes[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(reader, F_SETFL, O_NONBLOCK)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, pipes[1], 1)
        posix_spawn_file_actions_adddup2(&actions, pipes[1], 2)
        posix_spawn_file_actions_addfchdir_np(&actions, folder)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var signals = sigset_t(), none = sigset_t()
        sigfillset(&signals)
        sigdelset(&signals, SIGKILL)
        sigdelset(&signals, SIGSTOP)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &signals)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        var argv: [UnsafeMutablePointer<CChar>?] = ["/bin/zsh", "-f", "-c", command].map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, "/bin/zsh", &actions, &attributes, &argv, &envp)
        close(pipes[1])
        guard code == 0 else { throw AgentFileError.system("コマンドの起動", code) }
        let entry = ProcessCenter.shared.track("AI Agent", pid: pid, command: command)
        defer { ProcessCenter.shared.finish(entry) }

        var result = Result()
        var head = Data(), tail = Data(), total = 0
        let half = Self.outputLimit
        let deadline = Date().addingTimeInterval(timeout)
        var terminated: Date?
        var killed: Date?
        var exited = false
        var ended = false
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            if !ended {
                var poller = pollfd(fd: reader, events: Int16(POLLIN), revents: 0)
                poll(&poller, 1, 50)
                while true {
                    let count = Darwin.read(reader, &buffer, buffer.count)
                    if count == 0 { ended = true }
                    guard count > 0 else { break }
                    total += count
                    let room = max(0, half - head.count)
                    head.append(contentsOf: buffer[0..<min(room, count)])
                    if count > room { tail.append(contentsOf: buffer[room..<count]) }
                    if tail.count > half * 4 { tail = Data(tail.suffix(half)) }
                    if Date() > deadline || isCancelled { break }
                }
            } else { usleep(20_000) }
            if !exited {
                var info = siginfo_t()
                if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid { exited = true }
            }
            let now = Date()
            if terminated == nil {
                if isCancelled { result.stopped = true } else if now > deadline { result.timedOut = true }
                if exited || result.stopped || result.timedOut {
                    killpg(pid, SIGTERM)
                    terminated = now
                }
            }
            if let terminated, killed == nil, now.timeIntervalSince(terminated) > 3 || (exited && ended) {
                killpg(pid, SIGKILL)
                killed = now
            }
            if exited, ended { break }
            if exited, let killed, now.timeIntervalSince(killed) > 1 { break }
        }
        killpg(pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        let signal = status & 0x7f
        result.status = signal == 0 ? (status >> 8) & 0xff : 128 + signal
        result.output = Self.trim(head, tail, total: total)
        return result
    }

    private static func trim(_ head: Data, _ tail: Data, total: Int) -> String {
        if total <= outputLimit { return String(decoding: head + tail, as: UTF8.self) }
        let half = outputLimit / 2
        let end = tail.count >= half ? Data(tail.suffix(half)) : Data((head + tail).suffix(half))
        return String(decoding: head.prefix(half), as: UTF8.self) + "\n… (\(total - 2 * half) of \(total) bytes omitted here) …\n" + String(decoding: end, as: UTF8.self)
    }
}
