import Foundation

enum ToolState: Equatable {
    case notInstalled
    case installing(Double?)
    case updating(Double?)
    case installed(String)
    case outdated(String)
    case uninstalling
    case failed(String)
}

final class ToolManager {
    static let changed = Notification.Name("LSPClient.toolchainChanged")

    let root: URL
    private(set) var registry: ToolRegistry
    private let installer: ToolInstaller
    private let queue = DispatchQueue(label: "FlareStackIDE.toolchain", qos: .userInitiated)
    private var busy: [String: ToolState] = [:]
    private var failures: [String: String] = [:]
    private var tokens: [String: ToolToken] = [:]
    var stopUsers: (URL, @escaping (Bool) -> Void) -> Void = { _, done in done(true) }

    var binFolder: URL { root.appendingPathComponent("bin") }

    init(root: URL, registry: ToolRegistry, resources: URL) {
        self.root = root
        self.registry = registry
        installer = ToolInstaller(root: root, resources: resources)
    }

    func reload(_ registry: ToolRegistry) { self.registry = registry }

    func records() -> [String: ToolRecord] {
        let fm = FileManager.default
        var result: [String: ToolRecord] = [:]
        for id in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where !id.hasPrefix(".") && id != "bin" && id != "logs" {
            let folder = root.appendingPathComponent(id)
            let versions = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            let found = versions.lazy.compactMap { version -> ToolRecord? in
                let file = folder.appendingPathComponent("\(version)/\(ToolRecord.file)")
                return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ToolRecord.self, from: $0) }
            }
            if let record = found.first(where: { $0.version == registry.tool(id)?.version }) ?? found.first { result[id] = record }
        }
        return result
    }

    func folder(_ record: ToolRecord) -> URL { installer.version(record.id, record.version) }

    func state(_ id: String) -> ToolState {
        if let state = busy[id] { return state }
        if let message = failures[id] { return .failed(message) }
        let installed = records()
        guard let record = installed[id] else { return .notInstalled }
        return isOutdated(record, installed: installed) ? .outdated(record.version) : .installed(record.version)
    }

    private func isOutdated(_ record: ToolRecord, installed: [String: ToolRecord]) -> Bool {
        guard let spec = registry.tool(record.id) else { return false }
        if spec.version != record.version { return true }
        if let built = record.goVersion, let go = installed["go"] { return built != go.version }
        return false
    }

    func isChanging(_ id: String) -> Bool {
        switch busy[id] {
        case .updating?, .uninstalling?: return true
        default: return false
        }
    }

    func dependents(_ id: String) -> [String] { ToolDependency.dependents(of: id, installed: records()) }

    func log(_ id: String) -> String? { try? String(contentsOf: installer.log(id), encoding: .utf8) }

    func command(server: String) -> [String]? {
        guard let spec = registry.tool(server: server), let launch = spec.launch else { return nil }
        let installed = records()
        guard let record = installed[spec.id], let relative = record.bin[launch.bin] else { return nil }
        var command = [folder(record).appendingPathComponent(relative).path]
        if let runner = launch.runner {
            guard let dependency = installed[runner], let path = dependency.bin[runner] else { return nil }
            command.insert(folder(dependency).appendingPathComponent(path).path, at: 0)
        }
        return command + launch.args
    }

    private func notify() { NotificationCenter.default.post(name: Self.changed, object: self) }

    private func set(_ id: String, _ state: ToolState?) {
        busy[id] = state
        notify()
    }

    func cancel(_ id: String) { tokens[id]?.cancel() }

    func install(_ id: String, completion: @escaping (Error?) -> Void = { _ in }) {
        let order: [ToolSpec]
        do { order = try ToolDependency.order(id, registry: registry) } catch { return completion(error) }
        let installed = records()
        let needed = order.filter { spec in
            guard let record = installed[spec.id] else { return true }
            if spec.id == id { return isOutdated(record, installed: installed) }
            guard let minimum = registry.tool(id)?.minimum?[spec.id] else { return false }
            return !ToolDependency.satisfies(record.version, minimum: minimum)
        }
        guard !needed.isEmpty else { return completion(nil) }
        guard !order.contains(where: { busy[$0.id] != nil }) else { return completion(ToolError("別の操作が進行中です")) }
        let token = ToolToken()
        for spec in needed {
            tokens[spec.id] = token
            failures[spec.id] = nil
            busy[spec.id] = installed[spec.id] == nil ? .installing(nil) : .updating(nil)
        }
        notify()
        process(needed, token: token, completion: completion)
    }

    private func process(_ specs: [ToolSpec], token: ToolToken, completion: @escaping (Error?) -> Void) {
        guard let spec = specs.first else { return completion(nil) }
        let updating = records()[spec.id] != nil
        let start = { [self] in
            let installed = records()
            queue.async { [self] in
                var failure: Error?
                do {
                    try installer.install(spec, installed: installed, token: token) { fraction in
                        DispatchQueue.main.async {
                            guard self.busy[spec.id] != nil else { return }
                            self.set(spec.id, updating ? .updating(fraction) : .installing(fraction))
                        }
                    }
                } catch { failure = error }
                DispatchQueue.main.async { [self] in
                    tokens[spec.id] = nil
                    if let failure {
                        if !token.isCancelled {
                            failures[spec.id] = failure.localizedDescription
                            try? failure.localizedDescription.write(to: installer.log(spec.id), atomically: true, encoding: .utf8)
                        }
                        for remaining in specs {
                            busy[remaining.id] = nil
                            tokens[remaining.id] = nil
                        }
                        notify()
                        return completion(failure)
                    }
                    link()
                    removeOldVersions(spec.id, keeping: spec.version)
                    set(spec.id, nil)
                    process(Array(specs.dropFirst()), token: token, completion: completion)
                }
            }
        }
        guard updating, let record = records()[spec.id] else { return start() }
        stopUsers(folder(record)) { [self] stopped in
            guard stopped else {
                for remaining in specs { busy[remaining.id] = nil; tokens[remaining.id] = nil }
                failures[spec.id] = "実行中のプロセスを終了できなかったため、更新しませんでした"
                notify()
                return completion(ToolError(failures[spec.id] ?? ""))
            }
            start()
        }
    }

    func updateAll(completion: @escaping (Error?) -> Void = { _ in }) {
        let installed = records()
        var pending = registry.tools.filter { spec in
            installed[spec.id].map { isOutdated($0, installed: installed) } ?? false
        }.map(\.id)
        var failure: Error?
        func next() {
            guard !pending.isEmpty else { return completion(failure) }
            install(pending.removeFirst()) { error in
                failure = failure ?? error
                next()
            }
        }
        next()
    }

    func uninstall(_ id: String, completion: @escaping (Error?) -> Void = { _ in }) {
        guard busy[id] == nil else { return completion(ToolError("別の操作が進行中です")) }
        let users = dependents(id) + busy.keys.filter { registry.tool($0)?.requires?.contains(id) == true }
        guard users.isEmpty else {
            return completion(ToolError("\(users.joined(separator: ", ")) が使っているため削除できません"))
        }
        let folder = root.appendingPathComponent(id)
        guard FileManager.default.fileExists(atPath: folder.path) else { return completion(nil) }
        failures[id] = nil
        set(id, .uninstalling)
        stopUsers(folder) { [self] stopped in
            guard stopped else {
                set(id, nil)
                return completion(ToolError("実行中のプロセスを終了できなかったため、削除しませんでした"))
            }
            let trash = root.appendingPathComponent(".trash/\(UUID().uuidString)")
            do {
                try FileManager.default.createDirectory(at: trash.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: folder, to: trash)
            } catch {
                set(id, nil)
                return completion(error)
            }
            link()
            queue.async {
                try? FileManager.default.removeItem(at: trash)
                DispatchQueue.main.async { [self] in
                    set(id, nil)
                    completion(nil)
                }
            }
        }
    }

    private func removeOldVersions(_ id: String, keeping version: String) {
        let folder = root.appendingPathComponent(id)
        for old in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where old != version {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(old))
        }
    }

    func link() {
        let fm = FileManager.default
        try? fm.createDirectory(at: binFolder, withIntermediateDirectories: true)
        var wanted: [String: String] = [:]
        for record in records().values.sorted(by: { $0.id < $1.id }) {
            for (name, relative) in record.bin { wanted[name] = folder(record).appendingPathComponent(relative).path }
        }
        for name in (try? fm.contentsOfDirectory(atPath: binFolder.path)) ?? [] {
            let file = binFolder.appendingPathComponent(name)
            if (try? fm.destinationOfSymbolicLink(atPath: file.path)) != wanted[name] { try? fm.removeItem(at: file) }
        }
        for (name, target) in wanted {
            let file = binFolder.appendingPathComponent(name)
            if (try? fm.destinationOfSymbolicLink(atPath: file.path)) == nil {
                try? fm.createSymbolicLink(atPath: file.path, withDestinationPath: target)
            }
        }
    }

    func repair() {
        guard busy.isEmpty, FileManager.default.fileExists(atPath: root.path) else { return }
        for name in [".staging", ".trash"] { try? FileManager.default.removeItem(at: root.appendingPathComponent(name)) }
        link()
    }
}
