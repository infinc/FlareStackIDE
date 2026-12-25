import Foundation
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

final class DBSession {
    enum State: Equatable { case disconnected, connecting, authenticating, ready, running, cancelling, deciding }

    struct Limits {
        var connect = 10.0
        var login = 10.0
        var query = 60.0
        var decision = 60.0
        var cancel = 5.0
    }

    private struct Job {
        let number: Int
        let settle: (Result<Any, DBFailure>) -> Void
        var reason: DBFailure?
        var timer: DispatchWorkItem?
        var returned = false
        let interrupts = DispatchGroup()
    }

    let profile: DBProfile
    var limits = Limits()
    var secret: () -> String? = { nil }
    var onChange: (() -> Void)?
    var makeTransport: (DBProfile) -> DBTransport = { DBSocket(host: $0.host, port: $0.port, trust: DBTrust(authority: $0.authority, pin: $0.pin)) }
    var makeDriver: (DBProfile, DBTransport) -> DBDriver = { profile, transport in
        profile.kind == .mysql ? MySQLDriver(transport: transport) : PostgresDriver(transport: transport, tls: profile.tls)
    }
    private(set) var state = State.disconnected { didSet { if state != oldValue { onChange?() } } }
    private(set) var failure: DBFailure?
    private(set) var serial = 0
    private var number = 0
    private var job: Job?
    private var driver: DBDriver?
    private var decision: DispatchWorkItem?
    var onExpire: (() -> Void)?
    private let queue = DispatchQueue(label: "\(appName).database-client", qos: .userInitiated)

    init(_ profile: DBProfile) { self.profile = profile }

    deinit { driver?.fail(.closed) }

    var version: String { driver?.version ?? "" }

    func connect(password: String?, _ done: @escaping (DBFailure?) -> Void) {
        guard state == .disconnected else { return done(.local("すでに接続しています")) }
        if let problem = profile.problem { return done(.local(problem)) }
        serial += 1
        let serial = serial, limits = limits, profile = profile, transport = makeTransport(profile), driver = makeDriver(profile, transport)
        self.driver = driver
        failure = nil
        let connecting = watch(limits.connect) { driver.fail(.timeout("接続")) }
        var login: DispatchWorkItem?
        (transport as? DBSocket)?.onConnect = { [weak self] in
            connecting.cancel()
            login = self?.watch(limits.login) { driver.fail(.timeout("TLS と認証")) }
            DispatchQueue.main.async { if let self, self.serial == serial, self.state == .connecting { self.state = .authenticating } }
        }
        number += 1
        let number = number
        job = Job(number: number, settle: { result in
            if case .failure(let error) = result { done(error) } else { done(nil) }
        })
        state = .connecting
        queue.async { [weak self] in
            let result = Result { try driver.login(user: profile.user, database: profile.database, password: password) }.mapError { $0 as? DBFailure ?? .closed }
            connecting.cancel()
            login?.cancel()
            DispatchQueue.main.async {
                guard let self, self.serial == serial else { return driver.fail(.closed) }
                if case .failure(let error) = result { return self.drop(error) }
                let job = self.take(number)
                self.state = .ready
                job?.settle(.success(()))
            }
        }
    }

    private func watch(_ seconds: Double, _ body: @escaping () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: body)
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }

    private func take(_ number: Int) -> Job? {
        guard let job, job.number == number else { return nil }
        job.timer?.cancel()
        self.job = nil
        return job
    }

    private func drop(_ reason: DBFailure) {
        serial += 1
        decision?.cancel()
        driver?.fail(reason)
        driver = nil
        failure = reason
        let job = job.flatMap { take($0.number) }
        state = .disconnected
        job?.settle(.failure(reason))
    }

    func disconnect() {
        guard state != .disconnected else { return }
        if state == .ready, let driver {
            serial += 1
            self.driver = nil
            queue.async {
                driver.goodbye()
                driver.fail(.closed)
            }
            failure = nil
            state = .disconnected
        } else {
            drop(.cancelled)
        }
    }

    @discardableResult
    func perform<T>(from allowed: Set<State> = [.ready], committing: Bool = false, _ work: @escaping (DBDriver) throws -> T, _ done: @escaping (Result<T, DBFailure>) -> Void) -> Bool {
        guard allowed.contains(state), let driver else {
            done(.failure(state == .disconnected ? .closed : .local("ほかの処理が終わるまで待ってください")))
            return false
        }
        decision?.cancel()
        decision = nil
        number += 1
        let number = number, serial = serial
        var job = Job(number: number, settle: { result in done(result.map { $0 as! T }) })
        job.timer = watch(limits.query) { [weak self] in DispatchQueue.main.async { self?.interrupt(number, .timeout("クエリ")) } }
        self.job = job
        let group = job.interrupts
        state = .running
        queue.async { [weak self] in
            let result = Result { try work(driver) }.mapError { $0 as? DBFailure ?? .closed }
            DispatchQueue.main.async {
                guard let self, self.serial == serial, self.job?.number == number else { return }
                self.job?.returned = true
                if self.state == .running { self.job?.timer?.cancel() }
                group.notify(queue: .main) {
                    guard self.serial == serial, let job = self.take(number) else { return }
                    self.finish(job, result.map { $0 as Any }, committing: committing)
                }
            }
        }
        return true
    }

    private func finish(_ job: Job, _ result: Result<Any, DBFailure>, committing: Bool) {
        guard case .failure(var error) = result else {
            state = .ready
            return job.settle(result)
        }
        if error.fatal {
            if committing { error = .uncertain }
            self.job = job
            return drop(job.reason.map { committing || error == .uncertain ? error : $0 } ?? error)
        }
        if case .server(let code, _) = error, ["57014", "1317", "3024"].contains(code), let reason = job.reason { error = reason }
        state = .ready
        job.settle(.failure(error))
    }

    func cancel() {
        switch state {
        case .connecting, .authenticating: drop(.cancelled)
        case .running: if let job { interrupt(job.number, .cancelled) }
        default: break
        }
    }

    private func interrupt(_ number: Int, _ reason: DBFailure) {
        guard state == .running, job?.number == number, let driver else { return }
        job?.reason = reason
        job?.timer?.cancel()
        let serial = serial, profile = profile, secret = secret, send = driver.interrupter(), transport = makeTransport(profile), group = job!.interrupts
        state = .cancelling
        let late = watch(limits.cancel) { [weak self] in
            transport.fail(.timeout("取り消し"))
            DispatchQueue.main.async {
                guard let self, self.serial == serial, self.job?.number == number, self.job?.returned == false else { return }
                self.drop(reason)
            }
        }
        job?.timer = late
        group.enter()
        DispatchQueue.global().async {
            try? send(transport, profile.user, profile.kind == .mysql ? secret() : nil)
            transport.fail(.closed)
            group.leave()
        }
    }

    func write(_ sql: String, limit: Int, _ done: @escaping (Result<DBWritten, DBFailure>) -> Void) {
        perform({ try $0.write(sql, limit: limit) }) { [weak self] result in
            if let self, case .success(let written) = result, written.held {
                self.state = .deciding
                let serial = self.serial, number = self.number
                let item = DispatchWorkItem { [weak self] in
                    guard let self, self.serial == serial, self.number == number, self.state == .deciding else { return }
                    self.decide(commit: false) { _ in self.onExpire?() }
                }
                self.decision = item
                DispatchQueue.main.asyncAfter(deadline: .now() + self.limits.decision, execute: item)
            }
            done(result)
        }
    }

    func decide(commit: Bool, _ done: @escaping (Result<Void, DBFailure>) -> Void) {
        perform(from: [.deciding], committing: commit, { driver in
            if commit { try driver.commit() } else { driver.rollback() }
        }, done)
    }
}
