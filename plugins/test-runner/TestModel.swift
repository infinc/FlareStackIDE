import Foundation

struct TestFailure: Equatable {
    let file: String
    let line: Int
    let column: Int?
    let message: String
}

enum TestFramework: String, CaseIterable {
    case pytest, go, swift, cargo, npm

    var name: String {
        switch self {
        case .pytest: return "pytest"
        case .go: return "go test"
        case .swift: return "swift test"
        case .cargo: return "cargo test"
        case .npm: return "npm test"
        }
    }

    static func detect(in root: URL) -> TestFramework? {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(name).path) }
        if has("Package.swift") { return .swift }
        if has("go.mod") { return .go }
        if has("Cargo.toml") { return .cargo }
        if ["pytest.ini", "conftest.py", "pyproject.toml", "setup.cfg", "tox.ini"].contains(where: has) { return .pytest }
        if let data = try? Data(contentsOf: root.appendingPathComponent("package.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (json["scripts"] as? [String: Any])?["test"] != nil { return .npm }
        return nil
    }

    func command(file: String? = nil) -> String {
        func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        switch self {
        case .pytest:
            return "python3 -m pytest -q" + (file.map { " " + quote($0) } ?? "")
        case .go:
            guard let file else { return "go test ./..." }
            let dir = (file as NSString).deletingLastPathComponent
            return "go test " + quote(dir.isEmpty ? "." : "./" + dir)
        case .swift:
            guard let file else { return "swift test" }
            return "swift test --filter " + quote(((file as NSString).lastPathComponent as NSString).deletingPathExtension)
        case .cargo:
            return "cargo test"
        case .npm:
            return "npm test" + (file.map { " -- " + quote($0) } ?? "")
        }
    }
}

enum TestOutput {
    private static let patterns: [NSRegularExpression] = [
        #"^(?<file>[^\s:]+\.py):(?<line>\d+): (?<msg>.+)$"#,
        #"^\s+(?<file>[^\s:]+_test\.go):(?<line>\d+): (?<msg>.+)$"#,
        #"^(?<file>/[^:]+\.swift):(?<line>\d+):(?:(?<col>\d+):)? error: (?<msg>.+)$"#,
        #"recorded an issue at (?<file>[^\s:]+\.swift):(?<line>\d+):(?<col>\d+): (?<msg>.+)$"#,
        #"panicked at (?<file>[^\s:]+\.rs):(?<line>\d+):(?<col>\d+):?(?<msg>.*)$"#,
        #"\((?<file>[^\s():]+\.(?:[jt]sx?|mjs|cjs)):(?<line>\d+):(?<col>\d+)\)(?<msg>)$"#,
    ].map { try! NSRegularExpression(pattern: $0, options: .anchorsMatchLines) }

    static func failures(in output: String, root: URL) -> [TestFailure] {
        var seen: Set<String> = []
        var result: [TestFailure] = []
        let text = output.replacingOccurrences(of: #"\u001B\[[0-9;]*m"#, with: "", options: .regularExpression)
        for line in text.components(separatedBy: .newlines) {
            let range = NSRange(line.startIndex..., in: line)
            for pattern in patterns {
                guard let match = pattern.firstMatch(in: line, range: range) else { continue }
                func group(_ name: String) -> String? {
                    Range(match.range(withName: name), in: line).map { String(line[$0]) }
                }
                guard let file = group("file"), let number = group("line").flatMap(Int.init) else { continue }
                let path = file.hasPrefix("/") ? file : root.appendingPathComponent(file).standardizedFileURL.path
                if file.contains("node_modules") || file.contains("/.build/checkouts/") { break }
                guard seen.insert("\(path):\(number)").inserted else { break }
                let message = (group("msg") ?? "").trimmingCharacters(in: .whitespaces)
                result.append(TestFailure(file: path, line: number, column: group("col").flatMap(Int.init),
                                          message: message.isEmpty ? line.trimmingCharacters(in: .whitespaces) : message))
                break
            }
        }
        return result
    }
}
