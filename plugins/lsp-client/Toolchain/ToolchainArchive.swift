import Foundation

enum ToolArchive {
    struct Limits {
        var files = 120_000
        var bytes = 4_000_000_000
    }

    static func isSafeName(_ name: String) -> Bool {
        !name.hasPrefix("/") && !name.split(separator: "/").contains("..")
    }

    static func extract(_ archive: URL, format: String, into destination: URL, strip: Int, gzName: String = "",
                        token: ToolToken, limits: Limits = Limits()) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let unpacked = destination.deletingLastPathComponent().appendingPathComponent("unpacked")
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: unpacked) }
        switch format {
        case "tar.gz":
            try check(names: lines("/usr/bin/tar", ["-tzf", archive.path], token),
                      types: lines("/usr/bin/tar", ["-tvzf", archive.path], token))
            try ToolProcess.run("/usr/bin/tar", ["-xzf", archive.path, "-C", unpacked.path, "--no-same-owner"], token: token)
        case "zip":
            try check(names: lines("/usr/bin/unzip", ["-Z1", archive.path], token),
                      types: lines("/usr/bin/unzip", ["-Zs", archive.path], token).filter { $0.first.map { "-dlbcps?".contains($0) } ?? false })
            try ToolProcess.run("/usr/bin/unzip", ["-q", archive.path, "-d", unpacked.path], token: token)
        case "gz":
            guard !gzName.isEmpty, isSafeName(gzName), !gzName.contains("/") else { throw ToolError("展開先の名前が不正です") }
            try ToolProcess.run("/usr/bin/gunzip", ["-c", archive.path], output: unpacked.appendingPathComponent(gzName), token: token)
        default:
            throw ToolError("対応していない形式です（\(format)）")
        }
        try verify(unpacked, limits: limits)
        var source = unpacked
        for _ in 0..<strip {
            let entries = try fm.contentsOfDirectory(atPath: source.path)
            guard entries.count == 1 else { throw ToolError("アーカイブの構成が想定と違います") }
            source.appendPathComponent(entries[0])
        }
        for entry in try fm.contentsOfDirectory(atPath: source.path) {
            try fm.moveItem(at: source.appendingPathComponent(entry), to: destination.appendingPathComponent(entry))
        }
        try verify(destination, limits: limits)
    }

    private static func lines(_ tool: String, _ arguments: [String], _ token: ToolToken) throws -> [String] {
        try ToolProcess.run(tool, arguments, token: token).split(separator: "\n").map(String.init)
    }

    static func check(names: [String], types: [String]) throws {
        if let bad = names.first(where: { !isSafeName($0) }) { throw ToolError("展開先の外を指すファイルが含まれています（\(bad)）") }
        if types.contains(where: { !($0.first.map { "-dlh?".contains($0) } ?? true) }) {
            throw ToolError("アーカイブに想定外の種類のファイルが含まれています")
        }
    }

    static func verify(_ folder: URL, limits: Limits = Limits()) throws {
        let fm = FileManager.default
        let root = folder.resolvingSymlinksInPath().path
        var count = 0
        var bytes = 0
        var pending = [root]
        while let directory = pending.popLast() {
            for name in try fm.contentsOfDirectory(atPath: directory) {
                let path = (directory as NSString).appendingPathComponent(name)
                let attributes = try fm.attributesOfItem(atPath: path)
                count += 1
                switch attributes[.type] as? FileAttributeType {
                case .typeDirectory?:
                    pending.append(path)
                case .typeRegular?:
                    bytes += (attributes[.size] as? Int) ?? 0
                case .typeSymbolicLink?:
                    try checkLink(path, root: root)
                default:
                    throw ToolError("アーカイブに想定外の種類のファイルが含まれています")
                }
                guard count <= limits.files, bytes <= limits.bytes else { throw ToolError("展開後のファイルが多すぎるか大きすぎます") }
            }
        }
    }

    private static func checkLink(_ path: String, root: String) throws {
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: path)
        let base = (path as NSString).deletingLastPathComponent
        let lexical = ((target.hasPrefix("/") ? target : (base as NSString).appendingPathComponent(target)) as NSString).standardizingPath
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let allowed = (root as NSString).standardizingPath + "/"
        guard !target.hasPrefix("/"), lexical.hasPrefix(allowed), real.hasPrefix(root + "/") || real.hasPrefix(allowed) else {
            throw ToolError("展開先の外を指すリンクが含まれています（\((path as NSString).lastPathComponent)）")
        }
    }
}
