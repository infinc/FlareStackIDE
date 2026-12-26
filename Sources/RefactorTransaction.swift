import Foundation

struct RefactorFailure: LocalizedError {
    var message: String
    var files: [String] = []
    var backup: URL?

    var errorDescription: String? {
        ([message] + files.prefix(8) + (files.count > 8 ? ["ほか \(files.count - 8) 件"] : [])).joined(separator: "\n") + (backup.map { "\n元の内容: " + $0.path } ?? "")
    }
}

final class RefactorTransaction {
    struct Move: Codable, Equatable { var from: String; var to: String }

    struct Write {
        var path: String
        var original: Data
        var data: Data
        var modified: Date?
        var stamp: Date?
    }

    struct Journal: Codable {
        struct Item: Codable { var path: String; var before: String; var after: String; var backup: String; var modified: Date? }
        var title: String
        var date: Date
        var committed = false
        var staging: [String]?
        var moves: [Move]
        var items: [Item]
    }

    static var directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(appName).appendingPathComponent("Refactoring")
    static var beforeStep: ((String) throws -> Void)?

    let title: String
    private(set) var moves: [Move]
    private(set) var writes: [Write]
    private(set) var folder: URL?

    init(title: String, moves: [Move] = [], writes: [Write] = []) {
        self.title = title
        self.moves = moves
        self.writes = writes
    }

    static func relocate(_ path: String, _ moves: [Move]) -> String {
        moves.reduce(path) { path, move in
            path == move.from ? move.to : path.hasPrefix(move.from + "/") ? move.to + path.dropFirst(move.from.count) : path
        }
    }

    private static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        var first = stat(), second = stat()
        return lstat(a, &first) == 0 && lstat(b, &second) == 0 && first.st_ino == second.st_ino && first.st_dev == second.st_dev
    }

    private static func shift(_ from: String, _ to: String) throws {
        guard same(from, to) else { return try FileManager.default.moveItem(atPath: from, toPath: to) }
        guard rename(from, to) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func digest(_ path: String) -> String? { (try? Data(contentsOf: URL(fileURLWithPath: path))).map(PluginTrust.sha256) }

    private func check(_ sources: [String]) throws {
        var missing: [String] = [], taken: [String] = [], locked: [String] = [], changed: [String] = []
        for move in moves {
            if !Self.exists(move.from) { missing.append(move.from) }
            if Self.exists(move.to), !Self.same(move.from, move.to) { taken.append(move.to) }
            for path in [move.from, move.to] {
                let parent = (path as NSString).deletingLastPathComponent
                if access(parent, W_OK) != 0 { locked.append(parent) }
            }
        }
        for (write, source) in zip(writes, sources) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: source)) else { missing.append(source); continue }
            if data != write.original { changed.append(source) }
            let real = URL(fileURLWithPath: source).resolvingSymlinksInPath()
            var info = stat()
            if lstat(real.path, &info) != 0 || info.st_mode & S_IFMT != S_IFREG { missing.append(source); continue }
            if access(real.path, W_OK) != 0 || access(real.deletingLastPathComponent().path, W_OK) != 0 { locked.append(source) }
        }
        if !missing.isEmpty { throw RefactorFailure(message: "見つからないファイルがあるため、何も変更していません", files: missing) }
        if !taken.isEmpty || Set(moves.map(\.to)).count != moves.count { throw RefactorFailure(message: "同じ名前のファイルがあるため、何も変更していません", files: taken) }
        if !changed.isEmpty { throw RefactorFailure(message: "ほかで変更されたファイルがあるため、何も変更していません", files: changed) }
        if !locked.isEmpty { throw RefactorFailure(message: "書き込めないファイルがあるため、何も変更していません", files: locked) }
    }

    private func stash() throws -> (journal: Journal, folder: URL) {
        let folder = Self.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var items: [Journal.Item] = []
        for (k, write) in writes.enumerated() {
            let name = "\(k).original"
            try write.original.write(to: folder.appendingPathComponent(name))
            try Self.flush(folder.appendingPathComponent(name).path)
            items.append(Journal.Item(path: write.path, before: PluginTrust.sha256(write.original), after: PluginTrust.sha256(write.data), backup: name, modified: write.modified))
        }
        let journal = Journal(title: title, date: Date(), moves: moves, items: items)
        try Self.save(journal, folder)
        return (journal, folder)
    }

    private static func save(_ journal: Journal, _ folder: URL) throws {
        let file = folder.appendingPathComponent("journal.json")
        try JSONEncoder().encode(journal).write(to: file, options: .atomic)
        try flush(file.path)
        try? flush(folder.path)
    }

    private static func failure() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private static func flush(_ path: String) throws {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { throw failure() }
        defer { close(fd) }
        guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else { throw failure() }
    }

    private static func real(_ path: String) -> URL { URL(fileURLWithPath: path).resolvingSymlinksInPath() }

    private static func stage(_ data: Data, for path: String, in folder: URL, name: String, modified: Date?) throws -> String {
        let target = real(path).path, file = folder.appendingPathComponent(name).path
        try data.write(to: URL(fileURLWithPath: file))
        if copyfile(target, file, nil, copyfile_flags_t(COPYFILE_METADATA)) != 0, errno != ENOTSUP { throw failure() }
        if let modified {
            try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file)
        } else {
            utimes(file, nil)
        }
        try flush(file)
        return file
    }

    private static func stagingFolder(for path: String) throws -> URL {
        let folder = real(path).deletingLastPathComponent()
        do { return try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true) } catch {
            let made = folder.appendingPathComponent(".\(appName)-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            return made
        }
    }

    static var swaps = true
    static var atPhase: ((String) throws -> Void)?

    private static func swap(_ staged: String, into path: String, expecting before: String) throws {
        let target = real(path).path
        guard digest(target) == before else { throw RefactorFailure(message: "途中でほかのアプリがファイルを変更しました", files: [path]) }
        if swaps, renamex_np(staged, target, UInt32(RENAME_SWAP)) == 0 {
            try? atPhase?("swapped:" + path)
            guard digest(staged) != before else { return }
            guard renamex_np(staged, target, UInt32(RENAME_SWAP)) == 0 else {
                let error = failure()
                try? FileManager.default.moveItem(atPath: staged, toPath: target + ".conflict-" + UUID().uuidString)
                throw error
            }
            throw RefactorFailure(message: "途中でほかのアプリがファイルを変更しました", files: [path])
        }
        guard !swaps || errno == ENOTSUP || errno == EXDEV || errno == EINVAL else { throw failure() }
        guard digest(target) == before else { throw RefactorFailure(message: "途中でほかのアプリがファイルを変更しました", files: [path]) }
        guard rename(staged, target) == 0 else { throw failure() }
    }

    private static func put(_ data: Data, _ path: String, _ modified: Date?) throws {
        guard let now = digest(path) else { throw CocoaError(.fileReadNoSuchFile) }
        let folder = try stagingFolder(for: path)
        defer { try? FileManager.default.removeItem(at: folder) }
        try swap(stage(data, for: path, in: folder, name: "0", modified: modified), into: path, expecting: now)
    }

    func run() throws {
        let back = moves.reversed().map { Move(from: $0.to, to: $0.from) }
        let sources = writes.map { Self.relocate($0.path, back) }
        try check(sources)
        var stashed: (journal: Journal, folder: URL)
        do { stashed = try stash() } catch { throw RefactorFailure(message: "元の内容を保存できないため、何も変更していません\n" + error.localizedDescription) }
        folder = stashed.folder
        var written = 0
        var staged: [String] = [], staging: [String: URL] = [:]
        defer { staging.values.forEach { try? FileManager.default.removeItem(at: $0) } }
        do {
            let parents = sources.map { Self.real($0).deletingLastPathComponent().path }
            for (source, parent) in zip(sources, parents) where staging[parent] == nil { staging[parent] = try Self.stagingFolder(for: source) }
            stashed.journal.staging = staging.values.map(\.path)
            try Self.save(stashed.journal, stashed.folder)
            for (k, write) in writes.enumerated() {
                try Self.atPhase?("stage:" + write.path)
                staged.append(try Self.stage(write.data, for: sources[k], in: staging[parents[k]]!, name: "\(k)", modified: write.stamp))
            }
            for move in moves {
                try Self.beforeStep?(move.to)
                try Self.shift(move.from, move.to)
            }
            for (k, write) in writes.enumerated() {
                try Self.beforeStep?(write.path)
                try Self.swap(staged[k], into: write.path, expecting: stashed.journal.items[k].before)
                written = k + 1
            }
            try Self.atPhase?("commit")
            stashed.journal.committed = true
            try Self.save(stashed.journal, stashed.folder)
        } catch {
            stashed.journal.committed = false
            let left = Self.revert(stashed.journal, stashed.folder, written: written)
            guard left.isEmpty else {
                throw RefactorFailure(message: "失敗し、一部を元に戻せませんでした\n" + error.localizedDescription, files: left, backup: stashed.folder)
            }
            try? FileManager.default.removeItem(at: stashed.folder)
            folder = nil
            throw RefactorFailure(message: "失敗したため、すべて元に戻しました\n" + error.localizedDescription)
        }
        for write in writes { LocalHistory.record(URL(fileURLWithPath: write.path), data: write.data, merge: false, previous: write.original) }
    }

    func inverse() -> RefactorTransaction {
        let back = moves.reversed().map { Move(from: $0.to, to: $0.from) }
        return RefactorTransaction(title: title, moves: back, writes: writes.map {
            Write(path: Self.relocate($0.path, back), original: $0.data, data: $0.original, stamp: $0.modified)
        })
    }

    func discard() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    enum ItemState { case original, pending, changed, missing }

    static func place(_ item: Journal.Item, _ journal: Journal) -> String? {
        [item.path, relocate(item.path, journal.moves.reversed().map { Move(from: $0.to, to: $0.from) })].first(where: exists)
    }

    static func state(_ item: Journal.Item, _ journal: Journal) -> ItemState {
        guard let path = place(item, journal), let now = digest(path) else { return .missing }
        return now == item.before ? .original : now == item.after ? .pending : .changed
    }

    static func export(_ item: Journal.Item, _ journal: Journal, _ folder: URL) throws -> URL {
        let target = URL(fileURLWithPath: place(item, journal) ?? item.path)
        let stem = target.deletingPathExtension().lastPathComponent, ext = target.pathExtension
        let data = try Data(contentsOf: folder.appendingPathComponent(item.backup))
        for number in 1... {
            let name = "\(stem).original" + (number > 1 ? "-\(number)" : "") + (ext.isEmpty ? "" : ".\(ext)")
            let url = target.deletingLastPathComponent().appendingPathComponent(name)
            if exists(url.path) { continue }
            try data.write(to: url, options: .withoutOverwriting)
            return url
        }
        throw CocoaError(.fileWriteUnknown)
    }

    static func revert(_ journal: Journal, _ folder: URL, written: Int = .max) -> [String] {
        journal.staging?.forEach { try? FileManager.default.removeItem(atPath: $0) }
        var left: [String] = []
        for item in journal.items.prefix(written).reversed() {
            let back = relocate(item.path, journal.moves.reversed().map { Move(from: $0.to, to: $0.from) })
            guard let path = [item.path, back].first(where: exists) else { left.append(item.path); continue }
            let now = digest(path)
            if now == item.before { continue }
            guard now == item.after else { left.append(path); continue }
            do {
                try beforeStep?(path)
                try put(Data(contentsOf: folder.appendingPathComponent(item.backup)), path, item.modified)
            } catch { left.append(path) }
        }
        for move in journal.moves.reversed() {
            let old = exists(move.from), new = exists(move.to)
            if old, !new { continue }
            guard new, !old || same(move.from, move.to) else { left.append(new ? move.to : move.from); continue }
            do {
                try beforeStep?(move.from)
                try shift(move.to, move.from)
            } catch { left.append(move.to) }
        }
        return left
    }

    static func interrupted() -> [(journal: Journal, folder: URL)] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            let file = folder.appendingPathComponent("journal.json")
            guard exists(file.path) else {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
            guard let data = try? Data(contentsOf: file), let journal = try? JSONDecoder().decode(Journal.self, from: data) else { return nil }
            guard !journal.committed else {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
            return (journal, folder)
        }.sorted { $0.journal.date > $1.journal.date }
    }
}

final class RefactorHistory {
    private static var stacks: [String: [RefactorTransaction]] = [:]
    static let limit = 20

    private static var running: Set<String> = []

    static func reserve(_ project: String) throws {
        guard running.insert(project).inserted else { throw RefactorFailure(message: "ほかの変更を実行しているため、何も変更していません") }
    }

    static func cancel(_ project: String) { running.remove(project) }

    static func add(_ transaction: RefactorTransaction, project: String) {
        running.remove(project)
        stacks[project, default: []].append(transaction)
        if stacks[project]!.count > limit { stacks[project]!.removeFirst().discard() }
    }

    static func last(_ project: String) -> RefactorTransaction? { stacks[project]?.last }

    static func undo(_ transaction: RefactorTransaction, project: String) throws -> RefactorTransaction {
        try reserve(project)
        defer { cancel(project) }
        let inverse = transaction.inverse()
        try inverse.run()
        inverse.discard()
        transaction.discard()
        stacks[project]?.removeAll { $0 === transaction }
        return inverse
    }
}
