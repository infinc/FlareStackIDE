import Darwin
import Foundation

extension Notification.Name {
    static let processesChanged = Notification.Name("FlareStackProcessesChanged")
}

enum ProcessKind { case user, background }

enum ProcessQuit { case stop, wait, critical, leave }

enum ProcessEnd: Equatable {
    case exit(Int32?)
    case signal(Int32)
    case stopped
    case timedOut
    case failed(String)
    case stuck

    var ok: Bool { self == .exit(0) }

    var status: Int32 {
        switch self {
        case .exit(let code): return code ?? 0
        case .signal(let number): return number
        case .stopped, .timedOut: return SIGTERM
        case .failed, .stuck: return -1
        }
    }

    var title: String {
        switch self {
        case .exit(nil): return L("終了")
        case .exit(let code?): return L("終了コード \(code)")
        case .signal(let number): return L("シグナル \(number)")
        case .stopped: return L("停止しました")
        case .timedOut: return L("時間切れ")
        case .failed(let reason): return L("起動できませんでした") + ": " + reason
        case .stuck: return L("停止できませんでした")
        }
    }
}

enum ProcessState: Equatable {
    case starting, running, stopping
    case ended(ProcessEnd)
}

struct ProcessSpec {
    enum Errors { case separate, merged, discarded }

    var title: String
    var path: String
    var arguments: [String]
    var directory: URL?
    var environment: [String: String]?
    var kind: ProcessKind = .background
    var errors: Errors = .separate
    var timeout: TimeInterval?
    var quit: ProcessQuit = .stop
    var logsOutput = true
    var captures = true
}

struct ProcessResult {
    var end: ProcessEnd
    var output = Data()
    var errors = Data()
}

struct ProcessSnapshot: Equatable {
    let id: Int
    let title: String
    let command: String
    let kind: ProcessKind
    let state: ProcessState
    let started: Date
    let ended: Date?
    let pid: pid_t?
}

struct ProcessIdentity: Hashable {
    let pid: pid_t
    let seconds: UInt64
    let micros: UInt64

    static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    init(_ info: proc_bsdinfo) {
        pid = pid_t(info.pbi_pid)
        seconds = info.pbi_start_tvsec
        micros = info.pbi_start_tvusec
    }

    init?(_ pid: pid_t) {
        guard let info = Self.info(pid) else { return nil }
        self.init(info)
    }

    var alive: Bool { Self.info(pid).map { ProcessIdentity($0) == self && $0.pbi_status != UInt32(SZOMB) } ?? false }

    static func family(of root: pid_t, known: Set<ProcessIdentity>) -> Set<ProcessIdentity> {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let all = pids.prefix(max(Int(count), 0)).compactMap(info).filter { $0.pbi_uid == getuid() }
        var children: [UInt32: [proc_bsdinfo]] = [:]
        all.forEach { children[$0.pbi_ppid, default: []].append($0) }
        var found = known.filter(\.alive), queue = found.map { UInt32($0.pid) } + [UInt32(bitPattern: root)]
        for item in all where item.pbi_pgid == UInt32(bitPattern: root) || item.pbi_pid == UInt32(bitPattern: root) {
            if found.insert(ProcessIdentity(item)).inserted { queue.append(item.pbi_pid) }
        }
        while let parent = queue.popLast() {
            for child in children[parent] ?? [] where found.insert(ProcessIdentity(child)).inserted { queue.append(child.pbi_pid) }
        }
        return found.filter { $0.pid > 1 && $0.pid != getpid() && $0.alive }
    }
}

final class ManagedProcess {
    let id: Int
    let spec: ProcessSpec
    let command: String
    let started = Date()
    fileprivate(set) var pid: pid_t?
    fileprivate var state = ProcessState.starting
    fileprivate var ended: Date?
    fileprivate var status: Int32?
    fileprivate var asked: ProcessEnd?
    fileprivate var targets: Set<ProcessIdentity> = []
    fileprivate var streams: [Int32: DispatchSourceRead] = [:]
    fileprivate var exitSource: DispatchSourceProcess?
    fileprivate var result = ProcessResult(end: .exit(nil))
    fileprivate var onOutput: ((Bool, Data) -> Void)?
    fileprivate var onFinish: ((ProcessResult) -> Void)?
    fileprivate var custom: (() -> Void)?
    fileprivate var softSignal = SIGTERM
    fileprivate var identity: ProcessIdentity?
    fileprivate var tracked = false
    fileprivate var log = [ProcessLog(), ProcessLog()]
    fileprivate var raw = [Data(), Data()]
    fileprivate var logging = false

    private weak var center: ProcessCenter?

    fileprivate init(id: Int, spec: ProcessSpec, center: ProcessCenter) {
        self.id = id
        self.center = center
        self.spec = spec
        command = LogRedactor.redact(([spec.path] + spec.arguments).joined(separator: " ")).replacingOccurrences(of: "\n", with: " ")
    }

    func stop() { center?.stop(id) }

    fileprivate var live: Bool { if case .ended = state { return false } else { return true } }
}

final class ProcessCenter {
    static let shared = ProcessCenter()
    static let endedLimit = 50
    static let logLimit = 4_194_304
    static var grace: TimeInterval = 2

    private let queue = DispatchQueue(label: "FlareStackIDE.processes", qos: .userInitiated)
    private let logQueue = DispatchQueue(label: "FlareStackIDE.processes.log", qos: .utility)
    private let marker = DispatchSpecificKey<Bool>()
    private var table: [Int: ManagedProcess] = [:]
    private var nextID = 1
    private var announcing = false

    init() { queue.setSpecific(key: marker, value: true) }

    private func sync<T>(_ body: () -> T) -> T { DispatchQueue.getSpecific(key: marker) == true ? body() : queue.sync(execute: body) }

    var snapshots: [ProcessSnapshot] {
        sync {
            table.values.sorted { $0.id > $1.id }.map {
                ProcessSnapshot(id: $0.id, title: $0.spec.title, command: $0.command, kind: $0.spec.kind, state: $0.state,
                                started: $0.started, ended: $0.ended, pid: $0.pid)
            }
        }
    }

    func log(_ id: Int) -> String {
        guard let item = sync({ table[id] }) else { return "" }
        return logQueue.sync { item.log.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") }
    }

    var logSize: Int {
        let items = sync { Array(table.values) }
        return logQueue.sync { items.reduce(0) { $0 + $1.log[0].size + $1.log[1].size } }
    }

    private func changed() {
        guard !announcing else { return }
        announcing = true
        queue.asyncAfter(deadline: .now() + 0.2) { [self] in
            announcing = false
            DispatchQueue.main.async { NotificationCenter.default.post(name: .processesChanged, object: nil) }
        }
    }

    private func add(_ spec: ProcessSpec) -> ManagedProcess {
        let item = ManagedProcess(id: nextID, spec: spec, center: self)
        nextID += 1
        table[item.id] = item
        changed()
        return item
    }

    @discardableResult
    func start(_ spec: ProcessSpec, on delivery: DispatchQueue = .main, onOutput: ((_ isError: Bool, _ data: Data) -> Void)? = nil,
               onFinish: @escaping (ProcessResult) -> Void) -> ManagedProcess {
        launch(spec, output: onOutput.map { body in { isError, data in delivery.async { body(isError, data) } } },
               finish: { result in delivery.async { onFinish(result) } })
    }

    func run(_ spec: ProcessSpec, started: ((ManagedProcess) -> Void)? = nil) -> ProcessResult {
        let done = DispatchSemaphore(value: 0)
        var result = ProcessResult(end: .stuck)
        let item = launch(spec, output: nil) {
            result = $0
            done.signal()
        }
        started?(item)
        done.wait()
        return result
    }

    private func launch(_ spec: ProcessSpec, output: ((Bool, Data) -> Void)?, finish: @escaping (ProcessResult) -> Void) -> ManagedProcess {
        sync {
            let item = add(spec)
            item.onOutput = output
            item.onFinish = finish
            switch Self.spawn(spec) {
            case .failure(let error): end(item, .failed(error.localizedDescription))
            case .success(let child):
                item.pid = child.pid
                item.state = .running
                read(item, child.output, isError: false)
                if let errors = child.errors { read(item, errors, isError: true) }
                watch(item, child.pid)
                if let timeout = spec.timeout {
                    queue.asyncAfter(deadline: .now() + timeout) { [weak self, weak item] in if let item { self?.requestStop(item, .timedOut) } }
                }
            }
            return item
        }
    }

    func track(_ title: String, pid: pid_t? = nil, command: String, kind: ProcessKind = .background, quit: ProcessQuit = .leave,
               signal: Int32 = SIGTERM, stop: (() -> Void)? = nil) -> Int {
        sync {
            let item = add(ProcessSpec(title: title, path: command, arguments: [], kind: kind, quit: quit))
            item.tracked = true
            item.pid = pid
            item.identity = pid.flatMap { ProcessIdentity($0) }
            item.custom = stop
            item.softSignal = signal
            item.state = .running
            if let pid { watch(item, pid) }
            return item.id
        }
    }

    func finish(_ id: Int, status: Int32? = nil) {
        queue.async { [self] in if let item = table[id], item.live { end(item, item.asked ?? .exit(status)) } }
    }

    func stop(_ id: Int) { queue.async { [self] in if let item = table[id] { requestStop(item, .stopped) } } }

    private func watch(_ item: ManagedProcess, _ pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        source.setEventHandler { [weak self, weak item] in if let item { self?.exited(item) } }
        item.exitSource = source
        source.resume()
        if item.tracked ? ProcessIdentity.info(pid) == nil : reaped(item) { exited(item) }
    }

    private func reaped(_ item: ManagedProcess) -> Bool {
        guard item.status == nil, let pid = item.pid else { return item.status != nil }
        var status: Int32 = 0
        guard waitpid(pid, &status, WNOHANG) == pid else { return false }
        item.status = status
        return true
    }

    private func exited(_ item: ManagedProcess) {
        guard item.live, item.exitSource != nil else {
            if !item.tracked { _ = reaped(item) }
            return
        }
        if item.tracked {
            item.exitSource?.cancel()
            item.exitSource = nil
            if item.asked == nil { end(item, .exit(nil)) }
            return
        }
        guard reaped(item) else {
            queue.asyncAfter(deadline: .now() + 0.01) { [weak self, weak item] in if let item { self?.exited(item) } }
            return
        }
        item.exitSource?.cancel()
        item.exitSource = nil
        guard item.asked == nil else { return }
        if item.streams.isEmpty { return end(item, natural(item)) }
        queue.asyncAfter(deadline: .now() + 1) { [weak self, weak item] in
            if let self, let item, item.live, item.asked == nil { self.end(item, self.natural(item)) }
        }
    }

    private func natural(_ item: ManagedProcess) -> ProcessEnd {
        let status = item.status ?? 0, signal = status & 0x7f
        return signal == 0 ? .exit((status >> 8) & 0xff) : .signal(signal)
    }

    private func requestStop(_ item: ManagedProcess, _ reason: ProcessEnd, grace: TimeInterval = ProcessCenter.grace, kills: Bool = true) {
        guard item.live, item.asked == nil, item.status == nil else { return }
        if item.tracked, let identity = item.identity, !identity.alive { return end(item, .exit(nil)) }
        item.asked = reason
        item.state = .stopping
        changed()
        if let custom = item.custom { DispatchQueue.main.async(execute: custom) }
        guard let pid = item.pid else { return }
        if item.custom == nil {
            item.targets = ProcessIdentity.family(of: pid, known: [])
            send(item, item.softSignal)
        }
        poll(item, soft: Date().addingTimeInterval(item.custom == nil ? grace : grace + 6), hard: nil, kills: kills)
    }

    private func send(_ item: ManagedProcess, _ signal: Int32) {
        for target in item.targets where target.alive { kill(target.pid, signal) }
    }

    private func poll(_ item: ManagedProcess, soft: Date, hard: Date?, kills: Bool) {
        guard item.live, let pid = item.pid, let reason = item.asked else { return }
        if !item.tracked { _ = reaped(item) }
        item.targets = item.status == nil ? ProcessIdentity.family(of: pid, known: item.targets) : ProcessIdentity.family(of: -1, known: item.targets)
        if item.targets.isEmpty { return end(item, reason) }
        var hard = hard
        if let limit = hard {
            if Date() > limit { return end(item, .stuck) }
        } else if Date() > soft, kills {
            send(item, SIGKILL)
            hard = Date().addingTimeInterval(Self.grace)
        }
        queue.asyncAfter(deadline: .now() + 0.05) { [weak self, weak item] in if let item { self?.poll(item, soft: soft, hard: hard, kills: kills) } }
    }

    private func end(_ item: ManagedProcess, _ reason: ProcessEnd) {
        guard item.live else { return }
        for fd in Array(item.streams.keys) { drain(item, fd) }
        item.streams.values.forEach { $0.cancel() }
        item.streams = [:]
        item.state = .ended(reason)
        item.ended = Date()
        item.result.end = reason
        flushLog(item, final: true)
        let finish = item.onFinish
        item.onFinish = nil
        item.onOutput = nil
        item.custom = nil
        finish?(item.result)
        item.result = ProcessResult(end: reason)
        prune()
        changed()
    }

    private func prune() {
        var ended = table.values.filter { !$0.live }.sorted { ($0.spec.kind == .background ? 0 : 1, $0.id) < ($1.spec.kind == .background ? 0 : 1, $1.id) }
        while ended.count > Self.endedLimit { table[ended.removeFirst().id] = nil }
        let items = ended + table.values.filter(\.live).sorted { $0.id < $1.id }
        logQueue.async {
            var total = items.reduce(0) { $0 + $1.log[0].size + $1.log[1].size }
            for item in items where total > Self.logLimit {
                total -= item.log[0].size + item.log[1].size
                item.log[0].trim(to: 0)
                item.log[1].trim(to: 0)
            }
        }
    }

    private func read(_ item: ManagedProcess, _ fd: Int32, isError: Bool) {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self, weak item] in
            guard let self, let item, item.streams[fd] != nil, self.take(item, fd, isError: isError) == .end else { return }
            item.streams.removeValue(forKey: fd)?.cancel()
            if item.streams.isEmpty, item.status != nil, item.asked == nil { self.end(item, self.natural(item)) }
        }
        source.setCancelHandler { close(fd) }
        item.streams[fd] = source
        errorStreams[fd] = isError
        source.resume()
    }

    private var errorStreams: [Int32: Bool] = [:]

    private func drain(_ item: ManagedProcess, _ fd: Int32) {
        for _ in 0..<64 where take(item, fd, isError: errorStreams[fd] == true) != .data { return }
    }

    private enum Taken { case data, wait, end }

    private func take(_ item: ManagedProcess, _ fd: Int32, isError: Bool) -> Taken {
        let count = scratch.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count < 0 { return errno == EAGAIN || errno == EINTR ? .wait : .end }
        guard count > 0 else { return .end }
        let data = Data(scratch[0..<count])
        if item.spec.captures { if isError { item.result.errors.append(data) } else { item.result.output.append(data) } }
        item.onOutput?(isError, data)
        if isError || item.spec.logsOutput {
            logQueue.async { item.raw[isError ? 1 : 0].append(data) }
            if !item.logging {
                item.logging = true
                queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    item.logging = false
                    self?.flushLog(item, final: false)
                }
            }
        }
        return .data
    }

    private var scratch = [UInt8](repeating: 0, count: 65_536)

    private func flushLog(_ item: ManagedProcess, final: Bool) {
        logQueue.async {
            for index in 0..<2 {
                if !item.raw[index].isEmpty { item.log[index].append(item.raw[index]) }
                item.raw[index] = Data()
                if final { item.log[index].finish() }
            }
        }
    }

    private struct Child { let pid: pid_t; let output: Int32; let errors: Int32? }

    private static func failure(_ code: Int32, _ path: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: "\(path): \(String(cString: strerror(code)))"])
    }

    private static func channel() -> (read: Int32, write: Int32)? {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return nil }
        ends.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(ends[0], F_SETFL, O_NONBLOCK)
        return (ends[0], ends[1])
    }

    private static func spawn(_ spec: ProcessSpec) -> Result<Child, Error> {
        guard let output = channel() else { return .failure(failure(errno, spec.path)) }
        var errors: (read: Int32, write: Int32)?
        if spec.errors == .separate {
            errors = channel()
            if errors == nil {
                let code = errno
                close(output.read)
                close(output.write)
                return .failure(failure(code, spec.path))
            }
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, output.write, 1)
        switch spec.errors {
        case .merged: posix_spawn_file_actions_adddup2(&actions, output.write, 2)
        case .discarded: posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        case .separate: posix_spawn_file_actions_adddup2(&actions, errors!.write, 2)
        }
        if let directory = spec.directory { posix_spawn_file_actions_addchdir_np(&actions, directory.path) }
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
        var argv: [UnsafeMutablePointer<CChar>?] = ([spec.path] + spec.arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = (spec.environment ?? ProcessInfo.processInfo.environment).map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, spec.path, &actions, &attributes, &argv, &envp)
        close(output.write)
        if let errors { close(errors.write) }
        guard code == 0 else {
            close(output.read)
            if let errors { close(errors.read) }
            return .failure(failure(code, spec.path))
        }
        return .success(Child(pid: pid, output: output.read, errors: errors?.read))
    }

    var criticalTitles: [String] { sync { table.values.filter { $0.live && $0.spec.quit == .critical }.map(\.spec.title) } }

    private func remaining(_ quits: [ProcessQuit]) -> [ManagedProcess] { table.values.filter { $0.live && quits.contains($0.spec.quit) } }

    var needsQuitWait: Bool { sync { !remaining([.stop, .wait]).isEmpty } }

    private static func onMain(_ body: @escaping () -> Void) {
        RunLoop.main.perform(inModes: [.common, .default, .modalPanel], block: body)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    func whenIdle(_ quits: [ProcessQuit], _ done: @escaping () -> Void) {
        queue.async { [self] in
            if remaining(quits).isEmpty { return Self.onMain(done) }
            queue.asyncAfter(deadline: .now() + 0.1) { [self] in whenIdle(quits, done) }
        }
    }

    func quit(limit: TimeInterval = 3, _ done: @escaping () -> Void) {
        queue.async { [self] in
            remaining([.stop]).forEach { requestStop($0, .stopped, grace: limit * 0.4) }
            queue.asyncAfter(deadline: .now() + limit * 0.5) { [self] in remaining([.wait]).forEach { requestStop($0, .stopped, grace: limit, kills: false) } }
            waitForQuit(until: Date().addingTimeInterval(limit), done)
        }
    }

    private func waitForQuit(until limit: Date, _ done: @escaping () -> Void) {
        if remaining([.stop, .wait]).isEmpty || Date() >= limit { return Self.onMain(done) }
        queue.asyncAfter(deadline: .now() + 0.05) { [self] in waitForQuit(until: limit, done) }
    }
}
