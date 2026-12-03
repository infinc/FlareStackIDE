import Foundation

enum BlameCore {
    static func run(text: String, path: String) -> [Int: [String: Any]]? {
        let url = URL(fileURLWithPath: path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["blame", "--porcelain", "--contents", "-", "--", url.lastPathComponent]
        process.currentDirectoryURL = url.deletingLastPathComponent()
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global(qos: .utility).async {
            try? input.fileHandleForWriting.write(contentsOf: Data(text.utf8))
            try? input.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return parse(String(decoding: data, as: UTF8.self))
    }

    static func parse(_ output: String) -> [Int: [String: Any]] {
        var commits: [String: (author: String, time: Double, summary: String)] = [:]
        var result: [Int: [String: Any]] = [:]
        var hash = ""
        var line = 0
        for raw in output.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.hasPrefix("\t") {
                if let info = commits[hash] {
                    result[line] = ["hash": hash, "author": info.author, "time": info.time, "summary": info.summary]
                }
                continue
            }
            let parts = raw.split(separator: " ", maxSplits: 3)
            if parts.count >= 3, parts[0].count >= 40, parts[0].allSatisfy(\.isHexDigit), let final = Int(parts[2]) {
                hash = String(parts[0])
                line = final
                if commits[hash] == nil { commits[hash] = ("", 0, "") }
            } else if raw.hasPrefix("author ") {
                commits[hash]?.author = String(raw.dropFirst(7))
            } else if raw.hasPrefix("author-time ") {
                commits[hash]?.time = Double(raw.dropFirst(12)) ?? 0
            } else if raw.hasPrefix("summary ") {
                commits[hash]?.summary = String(raw.dropFirst(8))
            }
        }
        return result
    }

    static func encode(_ lines: [Int: [String: Any]]) -> [String: Any] {
        ["lines": Dictionary(uniqueKeysWithValues: lines.map { (String($0.key), $0.value) })]
    }

    static func decode(_ value: [String: Any]) -> [Int: [String: Any]] {
        let raw = value["lines"] as? [String: [String: Any]] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in Int(key).map { ($0, value) } })
    }
}
